"""Regression tests for the features Jails already had before the roadmap."""

from run import test


# --- initialize ----------------------------------------------------------------

@test("basic")
def initialize_advertises_existing_capabilities(s):
    caps = s.capabilities
    for key in ("definitionProvider", "completionProvider", "signatureHelpProvider",
                "documentSymbolProvider", "workspaceSymbolProvider", "textDocumentSync"):
        assert key in caps, "missing capability %s: %s" % (key, caps)


# --- definition ----------------------------------------------------------------

def single_definition(s, marker, rel="main.jai"):
    defs = s.definitions(s.at(rel, marker))
    assert len(defs) == 1, "expected one definition for %s, got %s" % (marker, defs)
    return defs[0]


@test("basic")
def definition_of_procedure_in_loaded_file(s):
    rel, rng = single_definition(s, "use_area")
    assert rel == "shapes.jai", rel
    assert s.text_at(rel, rng).startswith("area ::"), s.text_at(rel, rng)


@test("basic")
def definition_of_local_variable(s):
    rel, rng = single_definition(s, "local")
    assert rel == "main.jai"
    assert s.text_at(rel, rng).startswith("player := make_player"), s.text_at(rel, rng)


@test("basic")
def definition_of_local_used_as_argument(s):
    rel, rng = single_definition(s, "use_rect")
    assert s.text_at(rel, rng).startswith("rect := Rect."), s.text_at(rel, rng)


@test("basic")
def definition_of_struct_member(s):
    rel, rng = single_definition(s, "member")
    assert s.text_at(rel, rng).startswith("health: int"), s.text_at(rel, rng)


@test("basic")
def definition_of_inferred_enum_value_in_assignment(s):
    rel, rng = single_definition(s, "enum_assign")
    assert s.text_at(rel, rng) == "GREEN", s.text_at(rel, rng)


@test("basic")
def definition_of_inferred_enum_value_in_typed_declaration(s):
    rel, rng = single_definition(s, "enum_decl")
    assert s.text_at(rel, rng) == "BLUE", s.text_at(rel, rng)


@test("basic")
def definition_of_inferred_enum_value_in_switch_case(s):
    rel, rng = single_definition(s, "enum_case")
    assert s.text_at(rel, rng) == "RED", s.text_at(rel, rng)


@test("basic")
def definition_of_module_alias(s):
    rel, rng = single_definition(s, "module_alias")
    assert s.text_at(rel, rng).startswith('Math :: #import "Math"'), s.text_at(rel, rng)


@test("basic")
def definition_of_named_argument(s):
    rel, rng = single_definition(s, "named_arg")
    assert s.text_at(rel, rng).startswith("health := 100"), s.text_at(rel, rng)


@test("basic")
def definition_of_struct_literal_member(s):
    rel, rng = single_definition(s, "lit_member")
    assert rel == "shapes.jai", rel
    assert s.text_at(rel, rng).startswith("w: float"), s.text_at(rel, rng)


@test("basic")
def definition_in_unknown_file_returns_null(s):
    r = s.request("textDocument/definition", {
        "textDocument": {"uri": "file:///does/not/exist.jai"},
        "position": {"line": 0, "character": 0},
    })
    assert r is None, r


# --- completion ----------------------------------------------------------------

def labels(items):
    assert isinstance(items, list), items
    return [c["label"] for c in items]


@test("basic")
def completion_of_struct_members(s):
    got = labels(s.request("textDocument/completion", s.at("main.jai", "member")))
    assert got == ["name", "health", "color", "position"], got


@test("basic")
def completion_of_aliased_module_members(s):
    got = labels(s.request("textDocument/completion", s.at("main.jai", "module_alias")))
    for want in ("Matrix4", "make_matrix4", "PI"):
        assert want in got, "%s not in module completions" % want


@test("basic")
def completion_of_locals_and_globals(s):
    got = labels(s.request("textDocument/completion", s.at("main.jai", "local")))
    for want in ("player", "total", "rect", "make_player", "area", "Player", "print"):
        assert want in got, "%s not in completions" % want


def completion_after_bare_dot(s, marker):
    """Delete the identifier after the '.' before `marker`, complete right after the dot."""
    d = s.open("main.jai")
    p = d.pos(marker)
    line = d.line(p["line"])
    dot = line.rfind(".", 0, p["character"])
    end = dot + 1
    while end < len(line) and (line[end].isalnum() or line[end] == "_"):
        end += 1
    at = {"line": p["line"], "character": dot + 1}
    s.edit("main.jai", at, {"line": p["line"], "character": end}, "")
    return labels(s.request("textDocument/completion", {"textDocument": {"uri": d.uri}, "position": at}))


@test("basic", fresh=True)
def completion_of_inferred_enum_in_assignment(s):
    assert completion_after_bare_dot(s, "enum_assign") == ["RED", "GREEN", "BLUE"]


@test("basic", fresh=True)
def completion_of_inferred_enum_in_typed_declaration(s):
    assert completion_after_bare_dot(s, "enum_decl") == ["RED", "GREEN", "BLUE"]


@test("basic", fresh=True)
def completion_of_inferred_enum_in_switch_case(s):
    assert completion_after_bare_dot(s, "enum_case") == ["RED", "GREEN", "BLUE"]


@test("basic")
def completion_of_partially_typed_inferred_enum(s):
    for marker in ("enum_assign", "enum_decl", "enum_case"):
        got = labels(s.request("textDocument/completion", s.at("main.jai", marker)))
        assert got == ["RED", "GREEN", "BLUE"], (marker, got[:8])


@test("basic")
def completion_offers_unnamed_parameters_as_named_arguments(s):
    items = s.request("textDocument/completion", s.at("main.jai", "named_arg"))
    named = [i for i in items if i["labelDetails"]["description"] == "named argument"]
    # `make_player(name = "x", hea|lth = 5)`: `name` is already passed by name.
    assert [i["label"] for i in named] == ["health ="], named
    assert named[0]["insertText"] == "health = "
    assert labels(items)[0] == "health =", "named arguments should come first"
    assert "player" in labels(items), "regular completions are still offered"


@test("basic")
def completion_resolve_for_named_argument(s):
    items = s.request("textDocument/completion", s.at("main.jai", "named_arg"))
    item = next(i for i in items if i["label"] == "health =")
    r = s.request("completionItem/resolve", item)
    assert r["detail"] == "health: int", r


# --- signature help ------------------------------------------------------------

@test("basic")
def signature_help_reports_active_parameter(s):
    first = s.request("textDocument/signatureHelp", s.at("main.jai", "sig_first"))
    second = s.request("textDocument/signatureHelp", s.at("main.jai", "sig_second"))
    sig = first["signatures"][0]
    assert sig["label"].startswith("make_player :: (name: string"), sig["label"]
    assert [p["label"] for p in sig["parameters"]] == ["name: string", "health = 100"]
    assert first["signatures"][0]["activeParameter"] == 0
    assert second["signatures"][0]["activeParameter"] == 1


# --- symbols -------------------------------------------------------------------

@test("basic")
def document_symbols_are_hierarchical(s):
    d = s.open("main.jai")
    syms = s.request("textDocument/documentSymbol", {"textDocument": {"uri": d.uri}})
    by_name = {x["name"]: x for x in syms}
    for want in ("Math", "Color", "Player", "make_player", "main"):
        assert want in by_name, "%s not in document symbols: %s" % (want, list(by_name))
    assert [c["name"] for c in by_name["Color"]["children"]] == ["RED", "GREEN", "BLUE"]
    assert [c["name"] for c in by_name["Player"]["children"]] == ["name", "health", "color", "position"]


@test("basic")
def workspace_symbols_match_substring(s):
    syms = s.request("workspace/symbol", {"query": "are"})
    names = [x["name"] for x in syms]
    assert "area" in names, names
    area = next(x for x in syms if x["name"] == "area")
    assert s.fixture.rel(area["location"]["uri"]) == "shapes.jai"


# --- diagnostics (runs the real compiler) ---------------------------------------

@test("broken", slow=True)
def diagnostics_report_compiler_errors(s):
    note = s.client.wait_for_notification(
        lambda n: n["method"] == "textDocument/publishDiagnostics", timeout=60)
    d = s.doc("main.jai")
    assert s.fixture.rel(note["params"]["uri"]) == "main.jai"
    diags = note["params"]["diagnostics"]
    assert len(diags) == 1, diags
    assert diags[0]["range"] == {"start": d.pos("err_start"), "end": d.pos("err_end")}, diags[0]
    assert "undeclared_thing" in diags[0]["message"]
    assert diags[0]["severity"] == 1


def wait_diagnostics(s, rel="main.jai", predicate=lambda diags: True, timeout=60):
    uri = s.doc(rel).uri
    note = s.client.wait_for_notification(
        lambda n: n["method"] == "textDocument/publishDiagnostics" and n["params"]["uri"] == uri
        and predicate(n["params"]["diagnostics"]), timeout=timeout)
    return note["params"]["diagnostics"]


@test("redeclared", slow=True)
def diagnostics_include_related_information(s):
    diags = wait_diagnostics(s)
    d = s.doc("main.jai")
    assert len(diags) == 1, "duplicate compiler errors should be merged: %s" % diags
    diag = diags[0]
    assert diag["message"] == "Redeclaration of 'x'.", diag
    assert diag["source"] == "jai"
    assert diag["range"]["start"] == d.pos("second"), diag
    assert s.text_at("main.jai", diag["range"]) == "x"
    (related,) = diag["relatedInformation"]
    assert related["location"]["uri"] == d.uri
    assert related["location"]["range"]["start"] == d.pos("first"), related
    assert "first declaration" in related["message"], related


@test("broken", slow=True, fresh=True)
def diagnostics_are_cleared_after_fix(s):
    assert wait_diagnostics(s, predicate=lambda diags: len(diags) == 1)
    d = s.open("main.jai")
    fixed = d.text.replace("undeclared_thing", "x")
    with open(d.path, "w", encoding="utf-8") as f:
        f.write(fixed)
    s.client.notify("textDocument/didChange", {"textDocument": {"uri": d.uri, "version": 2}, "contentChanges": [{"text": fixed}]})
    s.client.notify("textDocument/didSave", {"textDocument": {"uri": d.uri}})
    assert wait_diagnostics(s, predicate=lambda diags: diags == []) == []


@test("broken", slow=True, window_capabilities={"workDoneProgress": True}, auto_respond=True)
def diagnostics_report_progress(s):
    wait_diagnostics(s, predicate=lambda diags: len(diags) == 1)
    # `end` is sent after the diagnostics are published.
    end = s.client.wait_for_notification(
        lambda n: n.get("method") == "$/progress" and n["params"]["value"]["kind"] == "end", timeout=10)
    s.client.notifications.append(end)
    creates = [r for r in s.client.server_requests if r["method"] == "window/workDoneProgress/create"]
    assert len(creates) == 1, creates
    token = creates[0]["params"]["token"]
    progress = [n["params"]["value"] for n in s.client.notifications
                if n.get("method") == "$/progress" and n["params"]["token"] == token]
    kinds = [v["kind"] for v in progress]
    assert kinds == ["begin", "end"], progress
    assert progress[0]["title"] == "Jails" and "main.jai" in progress[0]["message"], progress[0]


@test("broken", slow=True, window_capabilities={"workDoneProgress": True})
def diagnostics_run_even_if_progress_is_never_acknowledged(s):
    wait_diagnostics(s, predicate=lambda diags: len(diags) == 1)
    assert not any(n.get("method") == "$/progress" for n in s.client.notifications)


@test("basic")
def definition_picks_the_matching_overload(s):
    for marker, signature in [("overload_int", "(x: int)"), ("overload_string", "(x: string)")]:
        defs = s.definitions(s.at("main.jai", marker))
        assert len(defs) == 1, (marker, defs)
        assert signature in s.text_at(*defs[0]), (marker, s.text_at(*defs[0]))


@test("basic")
def definition_returns_all_overloads_when_ambiguous(s):
    defs = s.definitions(s.at("main.jai", "overload_unknown"))
    texts = [s.text_at(*d).split("\n")[0] for d in defs]
    assert len(texts) == 3 and all(t.startswith("describe :: (x: ") for t in texts), texts


# --- completion resolve (roadmap 4.3) ------------------------------------------

def resolve_item(s, marker, label):
    items = s.request("textDocument/completion", s.at("main.jai", marker))
    item = next(i for i in items if i["label"] == label)
    return s.request("completionItem/resolve", item)


@test("basic")
def completion_resolve_is_advertised(s):
    assert s.capabilities["completionProvider"].get("resolveProvider") is True


@test("basic")
def completion_resolve_adds_signature_and_docs(s):
    r = resolve_item(s, "local", "area")
    assert r["detail"] == "area :: (r: Rect) -> float", r
    assert r["documentation"] == "Area of a rectangle.\nWidth times height.", r
    assert r["label"] == "area" and r["insertText"].startswith("area"), r


@test("basic")
def completion_resolve_for_members(s):
    r = resolve_item(s, "member", "health")
    assert r["detail"] == "health: int" and r["documentation"] == "Hit points.", r


@test("basic")
def completion_resolve_for_keywords_is_unchanged(s):
    r = resolve_item(s, "local", "struct")
    assert r["label"] == "struct" and r["detail"] == "", r


@test("basic", fresh=True)
def did_open_uses_editor_text_over_disk(s):
    # shapes.jai is already parsed from disk (loaded by main.jai). Open it with unsaved text.
    d = s.doc("shapes.jai")
    d.text = d.text + "\nunsaved_procedure :: () {}\n"
    s.open("shapes.jai")
    names = [x["name"] for x in s.request("workspace/symbol", {"query": "unsaved_procedure"})]
    assert names == ["unsaved_procedure"], names


@test("basic")
def completion_includes_builtin_procedures_and_keywords(s):
    items = {i["label"]: i for i in s.request("textDocument/completion", s.at("main.jai", "local"))}
    for name in ("size_of", "type_of", "type_info", "cast"):
        assert name in items, name
        assert items[name]["insertText"] == name + "($0)" and items[name]["insertTextFormat"] == 2
    for kw in ("while", "defer", "xx", "ifx", "null", "true"):
        assert kw in items, kw


@test("basic")
def completion_inside_typed_struct_literal(s):
    assert labels(s.request("textDocument/completion", s.at("main.jai", "lit_member"))) == ["w", "h"]


@test("basic", fresh=True)
def emptied_document_uses_editor_text_not_disk(s):
    d = s.open("shapes.jai")
    lines = d.text.split("\n")
    s.edit("shapes.jai", {"line": 0, "character": 0}, {"line": len(lines) - 1, "character": len(lines[-1])}, "")
    assert s.doc("shapes.jai").text == ""
    names = [x["name"] for x in s.request("workspace/symbol", {"query": "area"})]
    assert "area" not in names, names  # The disk copy still defines it; the editor's doesn't.


# --- completion through a named module import (Math :: #import "Math") --------

@test("basic")
def completion_of_aliased_module_procedure(s):
    got = labels(s.request("textDocument/completion", s.at("main.jai", "module_abs")))
    assert "abs" in got, got[:50]


def complete_typed_text(s, text):
    """Type `text` on a fresh line at the top of main's body and complete at its end."""
    d = s.open("main.jai")
    line = next(i for i, l in enumerate(d.text.split("\n")) if l.startswith("main :: ()")) + 1
    s.edit("main.jai", {"line": line, "character": 0}, {"line": line, "character": 0}, "    " + text + "\n")
    return labels(s.request("textDocument/completion",
        {"textDocument": {"uri": d.uri}, "position": {"line": line, "character": 4 + len(text)}}))


@test("basic", fresh=True)
def completion_of_aliased_module_after_bare_dot(s):
    got = complete_typed_text(s, "Math.")
    for want in ("abs", "PI", "Vector2"):
        assert want in got, "%s not in %s" % (want, got[:50])


@test("basic", fresh=True)
def completion_of_aliased_module_with_partial_name(s):
    got = complete_typed_text(s, "Math.ab")
    assert "abs" in got, got[:50]


@test("basic", fresh=True)
def completion_of_aliased_module_in_expression(s):
    got = complete_typed_text(s, "x := Math.ab")
    assert "abs" in got, got[:50]


@test("basic", fresh=True)
def import_completion_labels_survive_many_modules(s):
    # The #import completion visitor kept File_Visit_Info strings without copying them; visit_files
    # reuses those buffers, so with enough local modules labels turned into garbage bytes (invalid
    # UTF-8 that broke the client).
    import os
    for n in range(40):
        os.makedirs(os.path.join(s.fixture.root, "modules", "Mod%d" % n), exist_ok=True)
        with open(os.path.join(s.fixture.root, "modules", "Mod%d" % n, "module.jai"), "w") as f:
            f.write("value :: %d;\n" % n)
    d = s.open("main.jai")
    line = next(i for i, l in enumerate(d.text.split("\n")) if l.startswith('Math :: #import "Math"'))
    got = labels(s.request("textDocument/completion", {"textDocument": {"uri": d.uri}, "position": {"line": line, "character": 18}}))
    bad = [l for l in got if not l or not all(32 < ord(ch) < 127 for ch in l)]
    assert not bad, bad[:5]
    for n in range(40):
        assert "Mod%d" % n in got, ("Mod%d" % n, got[:20])


@test("basic", fresh=True)
def editing_a_dependency_reanalyzes_its_dependents(s):
    # main.jai imports Helpers (whose module.jai #loads part.jai) and #loads shapes.jai. When an
    # edit to part.jai or shapes.jai adds a #load, main.jai has to be re-analyzed (its linked
    # files change), or the newly loaded file's declarations stay invisible there.
    import os
    helpers = os.path.join(s.fixture.root, "modules", "Helpers")
    os.makedirs(helpers, exist_ok=True)
    files = {
        os.path.join(helpers, "module.jai"): '#load "part.jai";\n',
        os.path.join(helpers, "part.jai"): "helper_one :: () -> int { return 1; }\n",
        os.path.join(helpers, "extra.jai"): "helper_three :: () -> int { return 3; }\n",
        os.path.join(s.fixture.root, "more_shapes.jai"): "shape_count :: () -> int { return 4; }\n",
    }
    for path, text in files.items():
        with open(path, "w") as f:
            f.write(text)

    d = s.open("main.jai")
    s.edit("main.jai", {"line": 0, "character": 0}, {"line": 0, "character": 0}, '#import "Helpers";\n')

    def global_completions():
        end = len(d.text.split("\n")) - 1
        return labels(s.request("textDocument/completion", {"textDocument": {"uri": d.uri}, "position": {"line": end, "character": 0}}))

    got = global_completions()
    assert "helper_one" in got and "helper_three" not in got, got[:80]

    # Through the import: part.jai now loads extra.jai.
    part_uri = "file://" + os.path.realpath(os.path.join(helpers, "part.jai"))
    s.client.notify("textDocument/didOpen", {"textDocument": {"uri": part_uri, "languageId": "jai", "version": 1,
                    "text": files[os.path.join(helpers, "part.jai")]}})
    s.client.notify("textDocument/didChange", {"textDocument": {"uri": part_uri, "version": 2},
                    "contentChanges": [{"text": '#load "extra.jai";\n' + files[os.path.join(helpers, "part.jai")]}]})
    assert "helper_three" in global_completions()

    # Through a load: shapes.jai now loads more_shapes.jai.
    s.open("shapes.jai")
    s.edit("shapes.jai", {"line": 0, "character": 0}, {"line": 0, "character": 0}, '#load "more_shapes.jai";\n')
    assert "shape_count" in global_completions()
