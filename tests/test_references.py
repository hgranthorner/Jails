"""textDocument/references (roadmap 1.3)."""

from run import test


def refs(s, marker, include_declaration=True, rel="main.jai"):
    params = s.at(rel, marker)
    params["context"] = {"includeDeclaration": include_declaration}
    result = s.request("textDocument/references", params)
    assert result is not None, "expected references for %s" % marker
    out = []
    for loc in result:
        r = s.fixture.rel(loc["uri"])
        text = s.text_at(r, loc["range"]) if not r.startswith("..") else None
        out.append((r, loc["range"]["start"]["line"], text))
    return out


def lines_in(found, rel):
    return sorted(line for r, line, _ in found if r == rel)


def line_of(s, rel, needle):
    for i, line in enumerate(s.doc(rel).text.split("\n")):
        if needle in line:
            return i
    raise AssertionError("%r not in %s" % (needle, rel))


@test("basic")
def references_capability_is_advertised(s):
    assert s.capabilities.get("referencesProvider") is True


@test("basic")
def references_cover_the_symbol_text(s):
    for marker, name in [("use_area", "area"), ("local", "player"), ("member", "health"), ("hover_struct", "Player")]:
        for rel, line, text in refs(s, marker):
            assert text == name, (marker, rel, line, text)


@test("basic")
def references_to_procedure_across_files(s):
    found = refs(s, "use_area")
    assert lines_in(found, "shapes.jai") == [line_of(s, "shapes.jai", "area :: (r: Rect)")]
    assert len(lines_in(found, "main.jai")) == 2, found


@test("basic")
def references_exclude_declaration_when_asked(s):
    found = refs(s, "use_area", include_declaration=False)
    assert lines_in(found, "shapes.jai") == [], found
    assert len(found) == 2, found


@test("basic")
def references_to_local_stay_in_scope(s):
    found = refs(s, "local")
    helper_line = line_of(s, "main.jai", "helper :: ()")
    assert all(line < helper_line for _, line, _ in found), "leaked into helper(): %s" % found
    assert lines_in(found, "main.jai")[0] == line_of(s, "main.jai", "player := make_player")
    # Every `player` word in main() (before helper), and nothing else.
    import re
    text = s.doc("main.jai").text
    main_start = text.index("main :: ()")
    expected = sorted(text[:m.start()].count("\n") for m in re.finditer(r"\bplayer\b", text)
                      if main_start < m.start() < text.index("// Same local name"))
    assert sorted(line for _, line, _ in found) == expected, (found, expected)


@test("basic")
def references_to_struct_member_include_all_access_forms(s):
    found = refs(s, "member")
    lines = lines_in(found, "main.jai")
    for needle in ("health: int;", "p.health = health", "total := other.health", "player.health, total", "player.health = 1"):
        assert line_of(s, "main.jai", needle) in lines, (needle, found)
    assert len(found) == 5, found


@test("basic")
def references_to_parameter_include_named_argument(s):
    found = refs(s, "named_arg")
    lines = lines_in(found, "main.jai")
    assert lines == sorted([line_of(s, "main.jai", "make_player :: (name"),
                            line_of(s, "main.jai", "p.health = health"),
                            line_of(s, "main.jai", "other := make_player")]), found


@test("basic")
def references_to_struct_literal_member(s):
    found = refs(s, "lit_member")
    assert lines_in(found, "shapes.jai") == [line_of(s, "shapes.jai", "w: float"), line_of(s, "shapes.jai", "r.w * r.h")]
    assert lines_in(found, "main.jai") == [line_of(s, "main.jai", "rect := Rect.{w"), line_of(s, "main.jai", "ibe(rect.w)")]


@test("basic")
def references_to_enum_member_from_use_and_declaration(s):
    from_use = refs(s, "enum_assign")
    from_decl = refs(s, "enum_member_decl")
    assert sorted(from_use) == sorted(from_decl), (from_use, from_decl)
    assert lines_in(from_use, "main.jai") == [line_of(s, "main.jai", "GREEN;"), line_of(s, "main.jai", "player.color = .GREEN")]


@test("basic")
def references_from_declaration_name(s):
    found = refs(s, "hover_decl_name")
    assert len(found) == 3, found  # declaration + two calls


@test("basic")
def references_on_nothing_returns_null(s):
    params = s.at("main.jai", "sig_first")
    params["context"] = {"includeDeclaration": True}
    assert s.request("textDocument/references", params) is None


@test("basic")
def references_to_enum_member_include_typed_declaration_and_case(s):
    blue = refs(s, "enum_decl")
    assert lines_in(blue, "main.jai") == [line_of(s, "main.jai", "BLUE;"), line_of(s, "main.jai", "favorite: Color = .BLUE")], blue
    red = refs(s, "enum_case")
    assert lines_in(red, "main.jai") == [line_of(s, "main.jai", "RED;"), line_of(s, "main.jai", "case .RED;")], red
