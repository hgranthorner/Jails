#import "Basic";
using M :: #import "Math";

Entity :: struct {
    name: string;
    hp: int;
    next: *Entity;
}

identity :: (x: $T) -> T { return x; }

count :: 10;

make_entity :: () -> Entity { return .{na/*|lit_return*/me = "r", hp = 1}; }
takes :: (e: Entity) { print("%\n", e); }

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
