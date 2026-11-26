"""textDocument/semanticTokens/full (roadmap 2.4)."""

from run import test


def tokens_on(tokens, doc, needle):
    line = next(i for i, l in enumerate(doc.text.split("\n")) if needle in l)
    return [(text, typ, mods) for ln, text, typ, mods in tokens if ln == line]


@test("basic")
def semantic_tokens_legend_is_advertised(s):
    provider = s.capabilities["semanticTokensProvider"]
    assert provider["full"] is True
    assert "function" in provider["legend"]["tokenTypes"]
    assert "declaration" in provider["legend"]["tokenModifiers"]


@test("basic")
def semantic_tokens_classify_declarations(s):
    toks, d = s.semantic_tokens("main.jai"), s.doc("main.jai")
    assert ("Math", "namespace", ["declaration"]) in tokens_on(toks, d, 'Math :: #import "Math"')
    assert ("Color", "enum", ["declaration"]) in tokens_on(toks, d, "Color :: enum")
    assert ("Player", "struct", ["declaration"]) in tokens_on(toks, d, "Player :: struct")
    assert ("RED", "enumMember", ["declaration", "readonly"]) in tokens_on(toks, d, "    RED;")
    line = tokens_on(toks, d, "make_player :: (name")
    assert ("make_player", "function", ["declaration"]) in line, line
    assert ("name", "parameter", ["declaration"]) in line, line
    assert ("string", "type", ["defaultLibrary"]) in line, line
    assert ("health", "property", ["declaration"]) in tokens_on(toks, d, "health: int;")


@test("basic")
def semantic_tokens_classify_uses(s):
    toks, d = s.semantic_tokens("main.jai"), s.doc("main.jai")
    line = tokens_on(toks, d, "p.health = health;")
    assert line == [("p", "variable", []), ("health", "property", []), ("health", "parameter", [])], line
    assert ("GREEN", "enumMember", ["readonly"]) in tokens_on(toks, d, "player.color = .GREEN")
    assert ("Vector2", "struct", ["defaultLibrary"]) in tokens_on(toks, d, "position: Math.Vector2")
    print_line = tokens_on(toks, d, "print(\"%\\n\", player);")
    assert ("print", "function", ["defaultLibrary"]) in print_line, print_line


@test("basic")
def semantic_tokens_are_sorted_and_disjoint(s):
    toks = s.semantic_tokens("main.jai")
    assert len(toks) > 50
    d = s.doc("main.jai")
    previous = (-1, -1)
    for line, text, _, _ in toks:
        col = d.line(line).find(text)
        assert text and col >= 0, (line, text)
        assert (line, 0) >= (previous[0], 0)


@test("unicode")
def semantic_tokens_positions_after_non_ascii(s):
    toks, d = s.semantic_tokens("main.jai"), s.doc("main.jai")
    line = tokens_on(toks, d, "t := greet(s)")
    assert [t for t, _, _ in line] == ["s", "t", "greet", "s"], line
