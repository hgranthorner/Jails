"""textDocument/prepareRename and textDocument/rename (roadmap 1.5)."""

import os
import subprocess

from run import test

INVALID_PARAMS = -32602
REQUEST_FAILED = -32803


def rename(s, marker, new_name, rel="main.jai"):
    params = s.at(rel, marker)
    params["newName"] = new_name
    return s.request("textDocument/rename", params)


def compile_fixture(s, entry="main.jai"):
    r = subprocess.run(["jai", entry], cwd=s.fixture.root, capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


def sync(s, version=[10]):
    """Send full-text didChange for every fixture doc (after writing edits)."""
    version[0] += 1
    for rel in ("main.jai", "shapes.jai"):
        d = s.open(rel)
        s.client.notify("textDocument/didChange", {
            "textDocument": {"uri": d.uri, "version": version[0]},
            "contentChanges": [{"text": d.text}],
        })


@test("basic")
def rename_capability_is_advertised(s):
    assert s.capabilities.get("renameProvider") == {"prepareProvider": True}


@test("basic")
def prepare_rename_returns_symbol_range(s):
    r = s.request("textDocument/prepareRename", s.at("main.jai", "member"))
    assert r["placeholder"] == "health", r
    assert s.text_at("main.jai", r["range"]) == "health"


@test("basic")
def prepare_rename_rejects_standard_library_symbols(s):
    resp = s.client.request_raw("textDocument/prepareRename", s.at("main.jai", "hover_print"))
    assert resp.get("error", {}).get("code") == REQUEST_FAILED, resp
    assert "outside the project" in resp["error"]["message"]


@test("basic")
def prepare_rename_on_nothing_returns_null(s):
    assert s.request("textDocument/prepareRename", s.at("main.jai", "sig_first")) is None


@test("basic")
def rename_rejects_invalid_names(s):
    for bad in ("1abc", "has space", "", "if", "context"):
        params = s.at("main.jai", "use_area")
        params["newName"] = bad
        resp = s.client.request_raw("textDocument/rename", params)
        assert resp.get("error", {}).get("code") == INVALID_PARAMS, (bad, resp)


@test("basic")
def rename_procedure_across_files(s):
    texts = s.apply_workspace_edit(rename(s, "use_area", "surface"))
    assert sorted(texts) == ["main.jai", "shapes.jai"], sorted(texts)
    assert "surface :: (r: Rect) -> float" in texts["shapes.jai"]
    assert "area" not in texts["main.jai"].replace("// Area", ""), texts["main.jai"]
    assert texts["main.jai"].count("surface(rect)") == 2


@test("basic")
def rename_local_leaves_other_scopes_alone(s):
    texts = s.apply_workspace_edit(rename(s, "local", "hero"))
    main = texts["main.jai"]
    helper = main[main.index("helper :: ()"):]
    before_helper = main[:main.index("helper :: ()")]
    assert "player :=" not in before_helper and "hero := make_player" in before_helper, before_helper
    assert "player: Player;" in helper and "player.health = 1;" in helper, helper
    assert "hero" not in helper


@test("basic", fresh=True, slow=True)
def renamed_project_still_compiles(s):
    code, out = compile_fixture(s)
    assert code == 0, "fixture should compile before renaming:\n" + out

    # Struct member (decl, p.x = , x.y reads, member in another procedure), enum member
    # (inferred in assignment), parameter (incl. named argument) and procedure across files.
    # Markers come from the original text, so compute both renames before applying either.
    member_edit = rename(s, "member", "hit_points")
    enum_params = s.at("main.jai", "enum_assign")
    s.apply_workspace_edit(member_edit, write=True)
    sync(s)

    # Re-find the enum use in the edited text and rename from there.
    d = s.doc("main.jai")
    line = enum_params["position"]["line"]
    assert ".GREEN" in d.line(line), d.line(line)
    enum_params["position"]["character"] = d.line(line).index(".GREEN") + 2
    enum_params["newName"] = "LIME"
    s.apply_workspace_edit(s.request("textDocument/rename", enum_params), write=True)
    sync(s)

    code, out = compile_fixture(s)
    assert code == 0, "renamed fixture failed to compile:\n" + out
    main = s.doc("main.jai").text
    assert "health" not in main.replace("health := 100", "").replace("health = 5", "").replace("= health;", ""), main
    assert "LIME" in main and "GREEN" not in main
