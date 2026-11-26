"""textDocument/selectionRange (roadmap 2.2)."""

from run import test


def chain(s, markers, rel="main.jai"):
    d = s.open(rel)
    result = s.request("textDocument/selectionRange", {
        "textDocument": {"uri": d.uri}, "positions": [d.pos(m) for m in markers]})
    out = []
    for item in result:
        texts = []
        while item:
            texts.append(s.text_at(rel, item["range"]))
            assert "parent" not in item or item["parent"] is not None, "parent must be omitted, not null"
            item = item.get("parent")
        out.append(texts)
    return out


@test("basic")
def selection_range_capability_is_advertised(s):
    assert s.capabilities.get("selectionRangeProvider") is True


@test("basic")
def selection_range_expands_outward(s):
    (texts,) = chain(s, ["member"])
    assert texts[0] == "health"
    assert texts[1] == "player.health"
    assert texts[2].startswith('print("% % %\\n", player.health')
    assert any(t.startswith("main :: ()") for t in texts), texts
    assert texts[-1] == s.doc("main.jai").text
    for inner, outer in zip(texts, texts[1:]):
        assert inner in outer and inner != outer, (inner, outer)


@test("basic")
def selection_range_handles_multiple_positions(s):
    results = chain(s, ["member", "use_area"])
    assert len(results) == 2
    assert results[1][0] == "area"
