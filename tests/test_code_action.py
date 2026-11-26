"""textDocument/codeAction: add missing #import (roadmap 4.4)."""

import subprocess

from run import test


def undeclared(name, line=5, start=4):
    return {"range": {"start": {"line": line, "character": start}, "end": {"line": line, "character": start + len(name)}},
            "severity": 1, "source": "jai", "message": "Undeclared identifier '%s'." % name}


def actions(s, diagnostics, rel="main.jai"):
    d = s.open(rel)
    return s.request("textDocument/codeAction", {
        "textDocument": {"uri": d.uri}, "range": diagnostics[0]["range"],
        "context": {"diagnostics": diagnostics}}, timeout=30)


@test("missing_import")
def code_action_capability_is_advertised(s):
    assert s.capabilities.get("codeActionProvider") == {"codeActionKinds": ["quickfix"]}


@test("missing_import")
def code_action_suggests_import_for_undeclared_identifier(s):
    got = actions(s, [undeclared("quick_sort")])
    titles = [a["title"] for a in got]
    assert 'Add #import "Sort";' in titles, titles
    sort = next(a for a in got if a["title"] == 'Add #import "Sort";')
    assert sort["kind"] == "quickfix"
    assert sort["diagnostics"][0]["message"] == "Undeclared identifier 'quick_sort'."
    texts = s.apply_workspace_edit(sort["edit"])
    assert texts["main.jai"].startswith('#import "Basic";\n#import "Sort";\n'), texts["main.jai"][:60]


@test("missing_import")
def code_action_skips_already_imported_modules(s):
    titles = [a["title"] for a in actions(s, [undeclared("print")])]
    assert 'Add #import "Basic";' not in titles, titles


@test("missing_import")
def code_action_none_for_unknown_or_other_diagnostics(s):
    assert actions(s, [undeclared("definitely_not_declared_anywhere_xyz")]) == []
    other = undeclared("x")
    other["message"] = "Type mismatch."
    assert actions(s, [other]) == []


@test("missing_import", slow=True, fresh=True)
def applying_the_import_fixes_the_build(s):
    note = s.client.wait_for_notification(lambda n: n["method"] == "textDocument/publishDiagnostics", timeout=60)
    diags = note["params"]["diagnostics"]
    assert any("quick_sort" in d["message"] for d in diags), diags
    fix = next(a for a in actions(s, diags) if a["title"] == 'Add #import "Sort";')
    s.apply_workspace_edit(fix["edit"], write=True)
    r = subprocess.run(["jai", "main.jai"], cwd=s.fixture.root, capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr
