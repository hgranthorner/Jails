"""textDocument/typeDefinition (roadmap 1.6)."""

from run import test


def type_def(s, marker, rel="main.jai"):
    r = s.request("textDocument/typeDefinition", s.at(rel, marker))
    if not r:
        return None
    assert len(r) == 1, r
    target = s.fixture.rel(r[0]["uri"])
    return target, s.text_at(target, r[0]["range"]).split("\n")[0]


@test("basic")
def type_definition_capability_is_advertised(s):
    assert s.capabilities.get("typeDefinitionProvider") is True


@test("basic")
def type_definition_of_inferred_local(s):
    assert type_def(s, "local") == ("main.jai", "Player :: struct {")
    assert type_def(s, "use_rect") == ("shapes.jai", "Rect :: struct {")


@test("basic")
def type_definition_unwraps_pointers_and_arrays(s):
    assert type_def(s, "td_pointer") == ("main.jai", "Player :: struct {")
    assert type_def(s, "td_array") == ("main.jai", "Player :: struct {")


@test("basic")
def type_definition_of_member(s):
    assert type_def(s, "td_member") == ("main.jai", "Color :: enum {")


@test("basic")
def type_definition_of_type_name_is_itself(s):
    assert type_def(s, "hover_struct") == ("main.jai", "Player :: struct {")


@test("basic")
def type_definition_of_builtin_or_procedure_is_null(s):
    assert type_def(s, "member") is None  # health: int
    assert type_def(s, "use_area") is None
