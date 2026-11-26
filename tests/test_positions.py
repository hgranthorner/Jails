"""Position encoding (roadmap 0.3): columns on lines with non-ASCII text.

The lexer and compiler count bytes; LSP defaults to UTF-16 code units. On these lines the
byte, UTF-16 and code point columns all differ, so any missing conversion shows up."""

from run import test


@test("unicode")
def default_encoding_is_utf16(s):
    assert s.capabilities["positionEncoding"] == "utf-16"


@test("unicode", position_encodings=["utf-8", "utf-16"])
def utf8_is_negotiated_when_offered(s):
    assert s.capabilities["positionEncoding"] == "utf-8"


def check_definitions(s):
    defs = s.definitions(s.at("main.jai", "call"))
    assert len(defs) == 1, defs
    assert s.text_at(*defs[0]).startswith("greet ::"), s.text_at(*defs[0])

    defs = s.definitions(s.at("main.jai", "use_t"))
    assert len(defs) == 1, defs
    rel, rng = defs[0]
    assert rng["start"] == s.doc("main.jai").pos("decl_start"), (rng, s.doc("main.jai").pos("decl_start"))
    assert s.text_at(rel, rng) == "t := greet(s);", s.text_at(rel, rng)


@test("unicode")
def utf16_positions_after_non_ascii(s):
    check_definitions(s)


@test("unicode", position_encodings=["utf-8"])
def utf8_positions_after_non_ascii(s):
    check_definitions(s)


@test("unicode", fresh=True)
def incremental_edit_after_non_ascii(s):
    d = s.open("main.jai")
    # Rename the use of `t` to `s` by editing right after the emoji on that line.
    p = d.pos("use_t")
    s.edit("main.jai", p, {"line": p["line"], "character": p["character"] + 1}, "s")
    assert d.line(p["line"]).endswith("u, s);"), d.line(p["line"])
    defs = s.definitions({"textDocument": {"uri": d.uri}, "position": p})
    assert len(defs) == 1, defs
    assert s.text_at(*defs[0]).startswith('s := "日本😀"'), s.text_at(*defs[0])


@test("unicode")
def document_symbol_ranges_are_converted(s):
    d = s.open("main.jai")
    syms = s.request("textDocument/documentSymbol", {"textDocument": {"uri": d.uri}})
    main = next(x for x in syms if x["name"] == "main")
    t = next((c for c in main.get("children", []) if c["name"] == "t"), None)
    if t is not None:  # Locals may or may not be reported; if they are, ranges must be right.
        assert s.text_at("main.jai", t["range"]).startswith("t := greet"), s.text_at("main.jai", t["range"])
