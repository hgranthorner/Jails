"""Language understanding: polymorphic returns, pointers, shadowing, loops, using modules."""

import subprocess

import lsp
from run import test


def hover_code(s, marker):
    r = s.request("textDocument/hover", s.at("main.jai", marker))
    assert r, "no hover at %s" % marker
    return r["contents"]["value"].split("```jai\n", 1)[1].split("\n```", 1)[0]


def definition_text(s, marker):
    defs = s.definitions(s.at("main.jai", marker))
    assert len(defs) == 1, (marker, defs)
    rel, rng = defs[0]
    return rel, s.text_at(rel, rng) if not rel.startswith("..") else None


@test("language", slow=True)
def language_fixture_compiles(s):
    r = subprocess.run(["jai", "main.jai"], cwd=s.fixture.root, capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr


@test("language")
def member_of_pointer_returned_by_polymorphic_new(s):
    # e := New(Entity) has type *Entity; New :: ($T: Type) -> *T.
    assert definition_text(s, "ptr_member") == ("main.jai", "hp: int;")


@test("language")
def member_of_value_returned_by_generic_procedure(s):
    # same := identity(e) with identity :: (x: $T) -> T.
    assert definition_text(s, "generic_member") == ("main.jai", "name: string;")


@test("language")
def inferred_types_keep_pointers(s):
    d = s.open("main.jai")
    result = s.request("textDocument/inlayHint", {"textDocument": {"uri": d.uri},
        "range": {"start": {"line": 0, "character": 0}, "end": {"line": 10_000, "character": 0}}})
    got = {d.line(h["position"]["line"]).strip().split(" :=")[0]: h["label"] for h in result}
    assert got.get("e") == ": *Entity", got
    assert got.get("same") == ": *Entity", got
    assert got.get("z") == ": string", got
    assert got.get("y") == ": int", got


@test("language")
def locals_shadow_globals(s):
    assert definition_text(s, "shadowed") == ("main.jai", "count := 3;")


@test("language")
def compound_declaration_members_resolve(s):
    assert definition_text(s, "compound_use")[0] == "main.jai"
    assert hover_code(s, "compound_use") == "a: int"


@test("language")
def using_imported_module_resolves_members(s):
    rel, _ = definition_text(s, "using_module")
    assert rel.endswith("modules/Math/module.jai"), rel
    assert hover_code(s, "using_module").startswith("make_vector2 :: (")


@test("language")
def hover_loop_variables_shows_element_type(s):
    assert hover_code(s, "loop_var") == "name: string"
    assert hover_code(s, "loop_it") == "it: string"
    assert hover_code(s, "loop_ptr") == "it: *Entity"


@test("language")
def resolution_is_deterministic_across_runs(s):
    # Name lookups used to depend on hash-table order of files (which varies with the temp path).
    for _ in range(3):
        other = lsp.Session("language")
        try:
            assert definition_text(other, "generic_member") == ("main.jai", "name: string;")
        finally:
            other.close()


@test("language")
def untyped_struct_literal_members_resolve_from_context(s):
    # p: Entity = .{...}, x = .{...}, takes(.{...}), return .{...}
    for marker, expected in [("lit_decl", "name: string;"), ("lit_assign", "hp: int;"),
                             ("lit_arg", "hp: int;"), ("lit_return", "name: string;")]:
        assert definition_text(s, marker) == ("main.jai", expected), marker


@test("language")
def untyped_struct_literal_members_complete(s):
    for marker in ("lit_decl", "lit_assign", "lit_arg", "lit_return"):
        labels = [c["label"] for c in s.request("textDocument/completion", s.at("main.jai", marker))]
        assert labels == ["name", "hp", "next"], (marker, labels)


@test("language")
def context_members_complete_and_resolve(s):
    labels = [c["label"] for c in s.request("textDocument/completion", s.at("main.jai", "ctx_member"))]
    for member in ("allocator", "logger", "temporary_storage", "print_style"):
        assert member in labels, (member, labels)
    rel, _ = definition_text(s, "ctx_member")
    assert rel.endswith("modules/Runtime_Support.jai"), rel
    assert hover_code(s, "ctx_member") == "allocator: Allocator"


@test("language")
def context_includes_add_context_members(s):
    # #add_context print_style: Print_Style;  (Basic/Print.jai)
    rel, _ = definition_text(s, "ctx_added")
    assert rel.endswith("modules/Basic/Print.jai"), rel
    assert hover_code(s, "ctx_added") == "print_style: Print_Style"


@test("language")
def dereference_is_offered_after_pointer_dot(s):
    for marker in ("ptr_member", "ptr_nested", "generic_member"):
        items = s.request("textDocument/completion", s.at("main.jai", marker))
        assert items[0]["label"] == "*" and items[0]["labelDetails"]["description"] == "dereference", (marker, items[:2])
        members = [i["label"] for i in items[1:] if i["labelDetails"]["description"] != "method-style call"]
        assert members == ["name", "hp", "next"], (marker, members)


@test("language")
def using_only_and_except_filter_members(s):
    only = [c["label"] for c in s.request("textDocument/completion", s.at("main.jai", "only_member"))]
    assert only == ["position", "px", "py", "label"], only
    except_ = [c["label"] for c in s.request("textDocument/completion", s.at("main.jai", "except_member"))]
    assert except_ == ["position", "px", "py"], except_
    assert definition_text(s, "only_member") == ("main.jai", "px: float;")


@test("language")
def local_using_respects_filters(s):
    r = s.request("textDocument/completion", s.at("main.jai", "local_using"))
    items = r["items"] if isinstance(r, dict) else r  # Large lists come back filtered by the "p" prefix.
    labels = [c["label"] for c in items]
    assert "py" in labels and "px" in labels and "pz" not in labels, labels


def accept_completion(s, marker, label):
    """Apply a completion item like an editor: replace the word at the cursor with insertText
    (snippet placeholders removed) and apply additionalTextEdits. Returns the new line."""
    import re as _re
    d = s.open("main.jai")
    pos = d.pos(marker)
    item = next(i for i in s.request("textDocument/completion", s.at("main.jai", marker)) if i["label"] == label)
    line = d.line(pos["line"])
    start = end = lsp.decode_column(line, pos["character"])
    while start > 0 and (line[start - 1].isalnum() or line[start - 1] == "_"):
        start -= 1
    while end < len(line) and (line[end].isalnum() or line[end] == "_"):
        end += 1
    text = _re.sub(r"\$\d+", "", item["insertText"])
    edits = [(start, end, text)] + [(lsp.decode_column(line, e["range"]["start"]["character"]),
                                     lsp.decode_column(line, e["range"]["end"]["character"]), e["newText"])
                                    for e in item["additionalTextEdits"]]
    for a, b, new in sorted(edits, reverse=True):
        line = line[:a] + new + line[b:]
    return item, line


@test("language")
def method_style_completion_rewrites_receiver_into_first_argument(s):
    item, line = accept_completion(s, "ptr_member", "takes")      # e: *Entity, takes(e: Entity)
    assert item["labelDetails"]["description"] == "method-style call"
    assert line.strip() == "y := takes(e.*);", line
    _, line = accept_completion(s, "method_value", "heal")         # typed: Entity, heal(e: *Entity, ...)
    assert line.strip() == "heal(*typed, ) = 7;", line


@test("language")
def method_style_completion_only_for_matching_first_parameter(s):
    labels = [c["label"] for c in s.request("textDocument/completion", s.at("main.jai", "only_member"))]
    assert "takes" not in labels and "heal" not in labels, labels  # a: Only_Xy


@test("language", fresh=True)
def unresolvable_using_member_does_not_recurse(s):
    # `using specific: Platform_Specific;` where the type isn't visible (e.g. declared in an #if
    # branch for another platform, like Simp's Texture). Looking up a sibling member searched the
    # struct's own members again through that using, until the depth limit logged an error.
    d = s.open("main.jai")
    end = len(d.text.split("\n")) - 1
    s.edit("main.jai", {"line": end, "character": 0}, {"line": end, "character": 0},
           "Platform_Texture :: struct {\n    width: s32;\n    count: u16 = 1;\n    using specific: Missing_Platform_Specific;\n}\n")
    s.semantic_tokens("main.jai")
    line = len(d.text.split("\n")) - 4  # `    count: u16 = 1;`
    assert d.line(line).strip().startswith("count"), d.line(line)
    s.request("textDocument/typeDefinition", {"textDocument": {"uri": d.uri}, "position": {"line": line, "character": 5}})
    s.request("textDocument/hover", {"textDocument": {"uri": d.uri}, "position": {"line": line, "character": 5}})
    assert s.client.errors_logged() == [], s.client.errors_logged()
