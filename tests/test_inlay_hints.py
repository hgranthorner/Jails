"""textDocument/inlayHint (roadmap 4.1)."""

from lsp import decode_column
from run import test


def hints(s, rel="main.jai", first=0, last=10_000):
    d = s.open(rel)
    result = s.request("textDocument/inlayHint", {
        "textDocument": {"uri": d.uri},
        "range": {"start": {"line": first, "character": 0}, "end": {"line": last, "character": 0}}})
    out = []
    for h in result:
        p = h["position"]
        line = d.line(p["line"])
        i = decode_column(line, p["character"], d.encoding)
        out.append((line[:i].strip(), h["label"], h["kind"]))
    return out


@test("basic")
def inlay_hint_capability_is_advertised(s):
    assert s.capabilities.get("inlayHintProvider") is True


@test("basic")
def inlay_hints_show_inferred_types_after_names(s):
    got = hints(s)
    assert ("player", ": Player", 1) in got, got
    assert ("other", ": Player", 1) in got, got
    assert ("total", ": int", 1) in got, got
    assert ("a", ": float", 1) in got, got


@test("basic")
def inlay_hints_skip_spelled_out_types(s):
    names = [before.split()[-1] for before, _, _ in hints(s)]
    for skipped in ("rect", "ratio", "favorite", "pointer", "roster"):
        assert skipped not in names, (skipped, names)


@test("basic")
def inlay_hints_respect_the_requested_range(s):
    d = s.doc("main.jai")
    line = next(i for i, l in enumerate(d.text.split("\n")) if "player := make_player" in l)
    got = hints(s, first=line, last=line)
    assert got == [("player", ": Player", 1)], got


@test("unicode")
def inlay_hint_positions_after_non_ascii(s):
    got = hints(s)
    assert ('s := "日本😀"; t', ": string", 1) in got, got


def enable_parameter_hints(s):
    import json, os
    path = os.path.join(s.fixture.root, "jails.json")
    with open(path) as f:
        config = json.load(f)
    config["inlay_hints_parameter_names"] = True
    with open(path, "w") as f:
        json.dump(config, f)
    s.client.notify("workspace/didChangeConfiguration", {"settings": {}})


@test("basic")
def parameter_name_hints_are_off_by_default(s):
    assert all(kind == 1 for _, _, kind in hints(s)), hints(s)


@test("basic", fresh=True)
def parameter_name_hints_for_literal_arguments(s):
    enable_parameter_hints(s)
    got = [(before, label) for before, label, kind in hints(s) if kind == 2]
    # make_player("bob", 50): both literal.
    assert ('player := make_player(', "name:") in got, got
    assert ('player := make_player("bob",', "health:") in got, got
    # Named arguments and non-literal arguments get no hint; ambiguous overloads are skipped.
    assert not any("other := make_player(" in before for before, _ in got), got
    assert not any(before.endswith("area(") for before, _ in got), got
    # describe(1) resolves to one overload -> hinted; describe(rect.w) is ambiguous.
    assert any(before.endswith("descr" "ibe(") and label == "x:" for before, label in got), got
