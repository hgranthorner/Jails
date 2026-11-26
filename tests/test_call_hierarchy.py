"""Call hierarchy (roadmap 4.5)."""

import re

from run import test


def prepare(s, marker=None, line_prefix=None, rel="main.jai"):
    if marker:
        params = s.at(rel, marker)
    else:
        d = s.open(rel)
        line = next(i for i, l in enumerate(d.text.split("\n")) if l.startswith(line_prefix))
        params = {"textDocument": {"uri": d.uri}, "position": {"line": line, "character": 1}}
    return s.request("textDocument/prepareCallHierarchy", params)


def count_calls(text, name, start, end):
    return len(re.findall(r"\b%s\(" % name, text[start:end]))


@test("basic")
def call_hierarchy_capability_is_advertised(s):
    assert s.capabilities.get("callHierarchyProvider") is True


@test("basic")
def prepare_call_hierarchy_on_procedure(s):
    (item,) = prepare(s, "use_area")
    assert item["name"] == "area" and item["kind"] == 12
    assert item["detail"] == "area :: (r: Rect) -> float"
    assert s.fixture.rel(item["uri"]) == "shapes.jai"
    assert s.text_at("shapes.jai", item["selectionRange"]) == "area"


@test("basic")
def prepare_call_hierarchy_on_non_procedure_is_null(s):
    assert prepare(s, "local") is None


@test("basic")
def incoming_calls_are_grouped_by_caller(s):
    (item,) = prepare(s, "hover_decl_name")
    calls = s.request("callHierarchy/incomingCalls", {"item": item})
    assert [c["from"]["name"] for c in calls] == ["main"], calls
    for r in calls[0]["fromRanges"]:
        assert s.text_at("main.jai", r) == "make_player"
    assert len(calls[0]["fromRanges"]) == 2


@test("basic")
def outgoing_calls_from_procedure(s):
    (item,) = prepare(s, line_prefix="main :: ()")
    calls = {c["to"]["name"]: c for c in s.request("callHierarchy/outgoingCalls", {"item": item})}
    assert {"make_player", "area", "print"} <= set(calls), calls.keys()
    text = s.doc("main.jai").text
    start, end = text.index("main :: ()"), text.index("// Same local name")
    assert len(calls["area"]["fromRanges"]) == count_calls(text, "area", start, end)
    assert len(calls["make_player"]["fromRanges"]) == count_calls(text, "make_player", start, end)
    assert s.fixture.rel(calls["area"]["to"]["uri"]) == "shapes.jai"


@test("basic")
def outgoing_calls_of_leaf_procedure_are_empty(s):
    (item,) = prepare(s, "use_area")
    assert s.request("callHierarchy/outgoingCalls", {"item": item}) == []
