"""JSON-RPC / LSP lifecycle behavior (roadmap 0.2)."""

import json

import lsp
from run import test

METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
INVALID_REQUEST = -32600
PARSE_ERROR = -32700
SERVER_NOT_INITIALIZED = -32002


def error_code(resp):
    assert "error" in resp, "expected an error response, got %s" % resp
    return resp["error"]["code"]


def still_alive(s):
    # Any cheap request proves the server is still processing messages.
    assert s.request("workspace/symbol", {"query": "main"}) is not None


@test("basic")
def unknown_request_gets_method_not_found(s):
    resp = s.client.request_raw("textDocument/definitelyNotAMethod", {})
    assert error_code(resp) == METHOD_NOT_FOUND
    still_alive(s)


@test("basic")
def unknown_notifications_are_ignored(s):
    errors_before = len(s.client.errors_logged())
    s.client.notify("custom/somethingNew", {"x": 1})
    s.client.notify("$/cancelRequest", {"id": 12345})
    s.client.notify("$/setTrace", {"value": "off"})
    still_alive(s)
    new_errors = s.client.errors_logged()[errors_before:]
    assert not new_errors, new_errors


@test("basic")
def invalid_params_get_an_error(s):
    resp = s.client.request_raw("textDocument/definition", "not an object")
    assert error_code(resp) == INVALID_PARAMS
    still_alive(s)


@test("basic", fresh=True)
def malformed_json_gets_parse_error(s):
    s.client.send_body(b"{ this is not json")
    resp = s.client.wait_for_response(None)
    assert error_code(resp) == PARSE_ERROR
    still_alive(s)


@test("basic", fresh=True)
def shutdown_then_exit(s):
    assert s.request("shutdown") is None
    resp = s.client.request_raw("workspace/symbol", {"query": "main"})
    assert error_code(resp) == INVALID_REQUEST
    s.client.notify("exit")
    assert s.client.wait_exit() == 0


@test("basic", fresh=True)
def exit_without_shutdown_exits_with_1(s):
    s.client.notify("exit")
    assert s.client.wait_exit() == 1


@test("basic")
def requests_before_initialize_are_rejected(s):
    c = lsp.Client(s.fixture.root)
    try:
        resp = c.request_raw("workspace/symbol", {"query": "main"})
        assert error_code(resp) == SERVER_NOT_INITIALIZED
        c.notify("exit")
        assert c.wait_exit() == 1
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
