"""workspace/didChangeWatchedFiles and config reload (roadmap 3.2)."""

import json
import os
import time

from run import test

CREATED, CHANGED, DELETED = 1, 2, 3
WATCH = {"didChangeWatchedFiles": {"dynamicRegistration": True}}


def symbols(s, query):
    return [x["name"] for x in s.request("workspace/symbol", {"query": query}) or []]


def notify_changes(s, *changes):
    s.client.notify("workspace/didChangeWatchedFiles", {
        "changes": [{"uri": "file://" + os.path.join(s.fixture.root, rel), "type": typ} for rel, typ in changes]})


def wait_for_server_request(s, method, timeout=5.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        for r in s.client.server_requests:
            if r["method"] == method:
                return r
        time.sleep(0.05)
    raise AssertionError("server never sent %s" % method)


@test("basic", workspace_capabilities=WATCH)
def registers_file_watchers_when_supported(s):
    errors_before = len(s.client.errors_logged())
    req = wait_for_server_request(s, "client/registerCapability")
    (registration,) = req["params"]["registrations"]
    assert registration["method"] == "workspace/didChangeWatchedFiles"
    patterns = [w["globPattern"] for w in registration["registerOptions"]["watchers"]]
    assert "**/*.jai" in patterns and "**/jails.json" in patterns, patterns

    # Answer like a real client; the server must accept the response silently.
    s.client._send({"jsonrpc": "2.0", "id": req["id"], "result": None})
    assert symbols(s, "make_player") == ["make_player"]
    assert s.client.errors_logged()[errors_before:] == []
    assert not any(n.get("method") is None and "error" in n for n in s.client.notifications)


@test("basic", fresh=True)
def no_registration_without_client_support(s):
    assert symbols(s, "make_player") == ["make_player"]  # round trip
    assert not any(r["method"] == "client/registerCapability" for r in s.client.server_requests)


@test("basic", fresh=True)
def disk_change_to_unopened_file_is_picked_up(s):
    path = os.path.join(s.fixture.root, "shapes.jai")
    with open(path, "a", encoding="utf-8") as f:
        f.write("\nperimeter :: (r: Rect) -> float {\n    return 2 * (r.w + r.h);\n}\n")
    assert symbols(s, "perimeter") == []
    notify_changes(s, ("shapes.jai", CHANGED))
    assert symbols(s, "perimeter") == ["perimeter"]


@test("basic", fresh=True)
def deleted_file_is_dropped(s):
    assert "area" in symbols(s, "area")
    os.remove(os.path.join(s.fixture.root, "shapes.jai"))
    notify_changes(s, ("shapes.jai", DELETED))
    assert "area" not in symbols(s, "area")


@test("basic", fresh=True)
def open_documents_ignore_disk_changes(s):
    d = s.open("shapes.jai")
    with open(d.path, "w", encoding="utf-8") as f:
        f.write("totally_different :: 1;\n")
    notify_changes(s, ("shapes.jai", CHANGED))
    names = symbols(s, "a")
    assert "area" in names and "totally_different" not in names, names


@test("basic", fresh=True)
def config_change_reloads_roots(s):
    assert symbols(s, "do_thing") == []  # folding.jai isn't a root and isn't loaded
    config_path = os.path.join(s.fixture.root, "jails.json")
    with open(config_path, encoding="utf-8") as f:
        config = json.load(f)
    config["roots"] = ["main.jai", "folding.jai"]
    with open(config_path, "w", encoding="utf-8") as f:
        json.dump(config, f)
    notify_changes(s, ("jails.json", CHANGED))
    assert symbols(s, "do_thing") == ["do_thing"]


@test("basic", fresh=True)
def config_reload_survives_later_requests(s):
    # The reloaded config used to live in temp storage, which is reset after each message.
    config_change_reloads_roots(s)
    for _ in range(20):
        s.request("textDocument/completion", s.at("main.jai", "local"))
    assert symbols(s, "do_thing") == ["do_thing"]
    d = s.open("main.jai")
    s.client.notify("textDocument/didSave", {"textDocument": {"uri": d.uri}})  # diagnostics read the config
    assert symbols(s, "make_player") == ["make_player"]
