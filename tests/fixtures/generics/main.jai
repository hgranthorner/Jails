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

// Polymorphic procedures over struct parameters.
get_item :: (pool: *Pool($T), index: int) -> *T { return *pool.slots[index].item; }
first_of :: (pair: Pair($A, $B)) -> A { return pair.first; }
second_of :: (pair: Pair($A, $B)) -> B { return pair.second; }
make_pool :: ($T: Type) -> Pool(T) { result: Pool(T); return result; }
singleton :: (x: $T) -> [1] T { result: [1] T; result[0] = x; return result; }

// Overloads: each nested call resolves its arguments to pick one.
pick :: (x: int) -> int { return x; }
pick :: (x: float) -> float { return x; }
pick :: (x: string) -> string { return x; }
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

    item_pointer := get_item(*pool, 0);
    first := first_of(pair);
    second := second_of(pair);
    made := make_pool(Entity);
    made_item := made.slots[0].item;
    single := singleton(pair_second);
    single_item := single[0];
    print("% % % % % %\n", item_pointer, first, second, made_item, single_item, get_item(*pool, 0).h/*|call_member*/p);

    entities: [..] Entity;
    added := array_add(*entities);
    last := peek(entities);
    last_pointer := peek_pointer(entities);
    copied := array_copy(entities);
    copied_item := copied[0];
    print("%\n", peek(entities).na/*|peek_member*/me);
    popped := pop(*entities);
    print("% % % % %\n", added, last, last_pointer, copied_item, popped);

    deep := pick(pick(pick(pick(pick(pick(pick(pick(pick(pick(pick(pick(pick(pick(pick(pick(1))))))))))))))));
    print("%\n", deep);

    // Display of instances.
    pool_copy := pool;
    aliased_copy := aliased;
    slot := pool.slots[0];
    print("% % % %\n", pool_copy.count, aliased_copy.count, slot.used, made.count);
}
