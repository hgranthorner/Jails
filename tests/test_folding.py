"""textDocument/foldingRange (roadmap 2.1)."""

from run import test


def folds(s, rel="folding.jai"):
    d = s.open(rel)
    result = s.request("textDocument/foldingRange", {"textDocument": {"uri": d.uri}})
    return {(r["startLine"], r["endLine"], r.get("kind")) for r in result}, d


def line_of(d, needle):
    return next(i for i, l in enumerate(d.text.split("\n")) if needle in l)


@test("basic")
def folding_capability_is_advertised(s):
    assert s.capabilities.get("foldingRangeProvider") is True


@test("basic")
def folding_blocks_keep_closing_brace_visible(s):
    got, d = folds(s)
    struct = line_of(d, "Thing :: struct")
    proc = line_of(d, "do_thing :: ()")
    inner_if = line_of(d, "if true {")
    assert (struct, struct + 2, None) in got, got
    assert (proc, proc + 3, None) in got, got
    assert (inner_if, inner_if + 1, None) in got, got


@test("basic")
def folding_comments(s):
    got, d = folds(s)
    assert (line_of(d, "/*"), line_of(d, "*/"), "comment") in got, got
    assert (line_of(d, "// Two line"), line_of(d, "// form one"), "comment") in got, got
    # A trailing comment never starts a fold.
    assert not any(start == line_of(d, "// trailing") and kind == "comment" for start, _, kind in got), got


@test("basic")
def folding_imports(s):
    got, d = folds(s)
    assert (0, line_of(d, '#load "shapes.jai"'), "imports") in got, got


@test("basic")
def folding_kind_is_omitted_for_code(s):
    d = s.open("folding.jai")
    result = s.request("textDocument/foldingRange", {"textDocument": {"uri": d.uri}})
    for r in result:
        assert r.get("kind", "set") != None, r  # never "kind": null
