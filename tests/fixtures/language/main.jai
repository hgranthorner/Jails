#import "Basic";
using M :: #import "Math";

Entity :: struct {
    name: string;
    hp: int;
    next: *Entity;
}

identity :: (x: $T) -> T { return x; }

count :: 10;

Position :: struct { px: float; py: float; pz: float; }

Only_Xy :: struct {
    using,only(px, py) position: Position;
    label: string;
}

Not_Z :: struct {
    using,except(pz) position: Position;
}

filters :: () {
    a: Only_Xy;
    b: Not_Z;
    print("% % % %\n", a.p/*|only_member*/x, b.p/*|except_member*/y, a.label, b.position.pz);
    using a;
    print("%\n", p/*|local_using*/y);
}

make_entity :: () -> Entity { return .{na/*|lit_return*/me = "r", hp = 1}; }
takes :: (e: Entity) { print("%\n", e); }
heal :: (e: *Entity, amount: int) { e.hp += amount; }

shadow :: () {
    count := 3;
    print("%\n", cou/*|shadowed*/nt);
}

main :: () {
    a, b := 1, 2;
    print("% %\n", a/*|compound_use*/, b);

    e := New(Entity);
    e.hp = 3;
    y := e.h/*|ptr_member*/p;
    nested := e.next.n/*|ptr_nested*/ame;
    print("%\n", nested);
    same := identity(e);
    z := same.na/*|generic_member*/me;

    v := make_vec/*|using_module*/tor2(1.0);

    typed: Entity = .{na/*|lit_decl*/me = "a", hp = 1};
    takes(.{h/*|lit_arg*/p = 2});
    typed = .{h/*|lit_assign*/p = 5};
    typed.h/*|method_value*/p = 7;
    print("% %\n", typed, make_entity());

    allocator := context.allo/*|ctx_member*/cator;
    style := context.print_st/*|ctx_added*/yle;
    print("% %\n", allocator, style);

    names := string.["a", "b"];
    for name: names { print("%\n", na/*|loop_var*/me); }
    entities: [..]Entity;
    for * entities { print("%\n", it/*|loop_ptr*/.hp); }
    for names { print("%\n", it/*|loop_it*/); }
    print("% % % % %\n", y, z, v, a, same);
}
