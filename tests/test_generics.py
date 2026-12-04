"""Polymorphic structs: members typed with a struct parameter (`value: V` in `Table(K, V)`)
resolve to the instantiation's argument."""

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


def inferred_types(s):
    d = s.open("main.jai")
    result = s.request("textDocument/inlayHint", {"textDocument": {"uri": d.uri},
        "range": {"start": {"line": 0, "character": 0}, "end": {"line": 10_000, "character": 0}}})
    return {d.line(h["position"]["line"]).strip().split(" :=")[0]: h["label"] for h in result}


@test("generics", slow=True)
def generics_fixture_compiles(s):
    r = subprocess.run(["jai", "main.jai"], cwd=s.fixture.root, capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr


@test("generics")
def members_typed_with_struct_parameters(s):
    got = inferred_types(s)
    assert got.get("pair_first") == ": string", got
    assert got.get("pair_second") == ": Entity", got
    assert got.get("other_first") == ": int", got


@test("generics")
def nested_struct_sees_outer_parameters(s):
    # Pool(T).Slot.item: T
    got = inferred_types(s)
    assert got.get("slot_item") == ": Entity", got
    assert definition_text(s, "nested_member") == ("main.jai", "hp: int;")


@test("generics")
def aliases_and_named_arguments(s):
    got = inferred_types(s)
    assert got.get("aliased_item") == ": Entity", got
    assert got.get("named_first") == ": string", got
    assert got.get("named_second") == ": Entity", got


@test("generics")
def member_of_parameter_typed_member(s):
    assert definition_text(s, "pair_member") == ("main.jai", "name: string;")
    labels = [c["label"] for c in s.request("textDocument/completion", s.at("main.jai", "pair_member"))]
    assert labels[:2] == ["name", "hp"], labels


@test("generics")
def for_over_hash_table(s):
    # Hash_Table's for_expansion binds `it := entry.value` and `it_index := entry.key`.
    got = hover_code(s, "table_value")
    assert got == "it: Entity", got
    got = hover_code(s, "table_key")
    assert got == "it_index: string", got
    assert definition_text(s, "table_member") == ("main.jai", "name: string;")


@test("generics")
def for_pointer_over_hash_table(s):
    got = hover_code(s, "table_pointer")
    assert got == "it: *Entity", got


@test("generics")
def return_type_through_parameter_member(s):
    # table_find_pointer :: (table: *Table, key: table.Key_Type) -> *table.Value_Type
    got = inferred_types(s)
    assert got.get("found") == ": *Entity", got
    assert definition_text(s, "found_member") == ("main.jai", "hp: int;")


# --- polymorphic procedures ----------------------------------------------------

@test("generics")
def procedure_parameter_matches_struct_instance(s):
    # get_item :: (pool: *Pool($T), index: int) -> *T
    got = inferred_types(s)
    assert got.get("item_pointer") == ": *Entity", got
    assert got.get("first") == ": string", got
    assert got.get("second") == ": Entity", got
    assert definition_text(s, "call_member") == ("main.jai", "hp: int;")


@test("generics")
def return_type_instantiates_struct(s):
    # make_pool :: ($T: Type) -> Pool(T)
    got = inferred_types(s)
    assert got.get("made_item") == ": Entity", got


@test("generics")
def return_type_array_of_parameter(s):
    # singleton :: (x: $T) -> [1] T
    got = inferred_types(s)
    assert got.get("single_item") == ": Entity", got


@test("generics")
def basic_array_procedures(s):
    got = inferred_types(s)
    assert got.get("added") == ": *Entity", got          # array_add :: (array: *[..] $T) -> *T
    assert got.get("last") == ": Entity", got            # peek :: (array: [] $T) -> T
    assert got.get("last_pointer") == ": *Entity", got   # peek_pointer :: (array: [] $T) -> *T
    assert got.get("copied_item") == ": Entity", got     # array_copy :: (array: [] $T) -> [] T
    assert got.get("popped") == ": Entity", got          # pop :: (array: *[] $T) -> T, given a [..]
    assert definition_text(s, "peek_member") == ("main.jai", "name: string;")


# --- display -------------------------------------------------------------------

@test("generics")
def instances_display_their_arguments(s):
    got = inferred_types(s)
    assert got.get("pool_copy") == ": Pool(Entity)", got
    assert got.get("made") == ": Pool(Entity)", got
    assert got.get("aliased_copy") == ": Entity_Pool", got
    assert got.get("slot") == ": Slot", got


@test("generics")
def nested_overloaded_calls_stay_fast(s):
    # Overload selection resolves every argument; without caching call types per message this
    # was exponential in nesting depth (16 levels of a 3-way overload took over a minute).
    import time
    start = time.time()
    got = inferred_types(s)
    assert got.get("deep") == ": int", got
    assert time.time() - start < 2, time.time() - start
