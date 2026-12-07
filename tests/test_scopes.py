"""First-class scopes (Jai beta 0.3.001): #scope_* directives, #scope_bind, defer,scope(...),
and for_expansions that bind their iterators into a Scope."""

import subprocess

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


@test("scopes", slow=True)
def scopes_fixture_compiles(s):
    r = subprocess.run(["jai", "main.jai"], cwd=s.fixture.root, capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "Warning" not in r.stdout + r.stderr, r.stdout + r.stderr


@test("scopes")
def scope_syntax_parses_without_errors(s):
    # The fixture and the modules it imports (Basic, Hash_Table) use the new scope directives.
    s.open("main.jai")
    assert s.client.errors_logged() == [], s.client.errors_logged()


# --- navigation inside the new syntax ------------------------------------------

@test("scopes")
def definition_inside_scope_ident(s):
    assert definition_text(s, "ident_arg") == ("main.jai", "x := 3;")


@test("scopes")
def definition_inside_scope_make(s):
    rel, text = definition_text(s, "make_arg")
    assert text.startswith("iterator :: #scope_make("), text


@test("scopes")
def definition_inside_scope_bind_names(s):
    assert definition_text(s, "bind_name") == ("main.jai", "value := index*index + 1;")


@test("scopes")
def definition_inside_insert_scope(s):
    rel, text = definition_text(s, "insert_scope")
    assert text.startswith("user :: #scope_make("), text


@test("scopes")
def definition_inside_defer_scope(s):
    rel, text = definition_text(s, "defer_scope")
    assert text.startswith("caller := #scope_caller"), text


@test("scopes")
def references_include_scope_bind_names(s):
    refs = s.request("textDocument/references", {**s.at("main.jai", "bind_name"),
                                                 "context": {"includeDeclaration": True}})
    lines = sorted({r["range"]["start"]["line"] for r in refs})
    assert len(lines) == 2, refs


# --- the Scope type ------------------------------------------------------------

@test("scopes")
def hover_shows_scope_directive_defaults(s):
    code = hover_code(s, "defer_scope")
    assert code == "caller := #scope_caller", code


@test("scopes")
def hover_procedure_with_scope_parameters(s):
    d = s.open("main.jai")
    line = next(i for i, l in enumerate(d.text.split("\n")) if l.startswith("    Sum(c1);"))
    r = s.request("textDocument/hover", {"textDocument": {"uri": d.uri}, "position": {"line": line, "character": 5}})
    code = r["contents"]["value"]
    assert "Sum :: (c1: Scope, c2 := #scope_caller)" in code, code


@test("scopes")
def scope_is_a_builtin_type(s):
    toks, d = s.semantic_tokens("main.jai"), s.doc("main.jai")
    line = next(i for i, l in enumerate(d.text.split("\n")) if l.startswith("Sum :: ("))
    got = [(text, typ) for ln, text, typ, mods in toks if ln == line]
    assert ("Scope", "type") in got, got
    labels = [c["label"] for c in s.request("textDocument/completion", s.at("main.jai", "scope_type"))]
    assert "Scope" in labels, labels[:60]


# --- for_expansion iterators ---------------------------------------------------

@test("scopes")
def for_expansion_scope_bind_gives_it_its_type(s):
    got = hover_code(s, "bound_it")
    assert got == "it: Entity", got
    assert definition_text(s, "bound_member") == ("main.jai", "name: string;")
    got = hover_code(s, "bound_index")
    assert got == "it_index: s64", got


@test("scopes")
def for_expansion_scope_bind_with_named_iterators(s):
    got = hover_code(s, "bound_named")
    assert got == "e: Entity", got


@test("scopes")
def for_expansion_backticked_iterators(s):
    got = hover_code(s, "backtick_it")
    assert got == "it: string", got


@test("scopes")
def for_expansion_member_completion(s):
    labels = [c["label"] for c in s.request("textDocument/completion", s.at("main.jai", "bound_member"))]
    assert labels[:2] == ["name", "hp"], labels



# --- 0.3.002: using a Scope returned by a macro ----------------------------------

@test("scopes")
def using_macro_scope_resolves_bound_names(s):
    assert definition_text(s, "using_scope_name") == ("main.jai", "total := 10;")
    got = hover_code(s, "using_scope_name")
    assert got == "total: int", got


@test("scopes")
def using_macro_scope_completes_only_bound_names(s):
    labels = [c["label"] for c in s.request("textDocument/completion", s.at("main.jai", "using_scope_complete"))]
    assert "total" in labels and "label" in labels, labels[:60]
    assert "hidden" not in labels, "unbound macro local leaked into the caller"
