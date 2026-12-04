// Polymorphic structs: members typed with a struct parameter resolve to the instantiation's argument.
#import "Basic";
#import "Hash_Table";

Entity :: struct {
    name: string;
    hp: int;
}

Pair :: struct (First: Type, Second: Type) {
    first: First;
    second: Second;
}

Pool :: struct (T: Type, CAPACITY := 4) {
    Slot :: struct {
        used: bool;
        item: T;
    }

    slots: [CAPACITY] Slot;
    count: int;
}

Entity_Pool :: Pool(Entity);
Named_Pair :: Pair(Second = Entity, First = string);

main :: () {
    pair: Pair(string, Entity);
    pair_first := pair.first;
    pair_second := pair.second;
    print("% %\n", pair_first, pair_second.na/*|pair_member*/me);

    pool: Pool(Entity);
    slot_item := pool.slots[0].item;
    print("%\n", pool.slots[0].item.h/*|nested_member*/p);

    aliased: Entity_Pool;
    aliased_item := aliased.slots[0].item;

    named: Named_Pair;
    named_first := named.first;
    named_second := named.second;

    other: Pair(int, float);
    other_first := other.first;

    print("% % % % % %\n", slot_item, aliased_item, named_first, named_second, other_first, pair_second);

    table: Table(string, Entity);
    table_add(*table, "a", .{name = "a", hp = 1});
    for table {
        print("% %\n", it_in/*|table_key*/dex, i/*|table_value*/t.na/*|table_member*/me);
    }
    for * table {
        i/*|table_pointer*/t.hp += 1;
    }

    found := table_find_pointer(*table, "a");
    print("%\n", found.h/*|found_member*/p);
}
