"""Project setup without jails.json."""

import subprocess

from run import test


def symbols(s, query):
    return sorted({(x["name"], s.fixture.rel(x["location"]["uri"])) for x in s.request("workspace/symbol", {"query": query}) or []})


@test("noconfig")
def roots_are_detected_without_config(s):
    # Nothing is opened: the entry file (source/game.jai, nested) and the build program must
    # both be parsed as roots, along with what they load.
    assert symbols(s, "util_value") == [("util_value", "source/util.jai")]
    assert symbols(s, "build_helper") == [("build_helper", "build.jai")]


@test("noconfig")
def no_errors_logged_for_missing_config(s):
    assert s.client.errors_logged() == [], s.client.errors_logged()


@test("noconfig", slow=True, fresh=True)
def diagnostics_go_through_the_build_program(s):
    # Break the game; the error must be reported (via build.jai -> source/game.jai).
    d = s.open("source/game.jai")
    broken = d.text.replace("util_value()", "util_valu()")
    with open(d.path, "w", encoding="utf-8") as f:
        f.write(broken)
    s.client.notify("textDocument/didSave", {"textDocument": {"uri": d.uri}})
    note = s.client.wait_for_notification(
        lambda n: n["method"] == "textDocument/publishDiagnostics" and n["params"]["diagnostics"], timeout=60)
    assert s.fixture.rel(note["params"]["uri"]) == "source/game.jai", note
    assert "util_valu" in note["params"]["diagnostics"][0]["message"], note
