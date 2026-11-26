"""textDocument/documentHighlight (roadmap 1.4)."""

from run import test

READ, WRITE = 2, 3


def highlights(s, marker, rel="main.jai"):
    result = s.request("textDocument/documentHighlight", s.at(rel, marker))
    assert result is not None, "expected highlights for %s" % marker
    d = s.doc(rel)
    return [(d.line(h["range"]["start"]["line"]).strip(), s.text_at(rel, h["range"]), h["kind"]) for h in result]


@test("basic")
def highlight_capability_is_advertised(s):
    assert s.capabilities.get("documentHighlightProvider") is True


@test("basic")
def highlight_marks_declaration_and_assignments_as_write(s):
    got = highlights(s, "member")
    assert all(text == "health" for _, text, _ in got), got
    kinds = {line: kind for line, _, kind in got}
    assert kinds["health: int; // Hit points."] == WRITE
    assert kinds["p.health = health;"] == WRITE
    assert kinds["player.health = 1;"] == WRITE
    assert kinds["total := other.health;"] == READ
    assert len(got) == 5, got


@test("basic")
def highlight_compound_assignment_is_write(s):
    kinds = {line: kind for line, _, kind in highlights(s, "compound")}
    assert kinds["total := other.health;"] == WRITE  # declaration
    assert kinds["total += i;"] == WRITE
    assert any(k == READ for k in kinds.values()), kinds  # used in print(...)


@test("basic")
def highlight_only_includes_current_file(s):
    # `area` is declared in shapes.jai; highlights in main.jai only cover main.jai uses.
    got = highlights(s, "use_area")
    assert [text for _, text, _ in got] == ["area", "area"], got
    assert all(kind == READ for _, _, kind in got), got


@test("basic")
def highlight_on_nothing_returns_null(s):
    assert s.request("textDocument/documentHighlight", s.at("main.jai", "sig_first")) is None
