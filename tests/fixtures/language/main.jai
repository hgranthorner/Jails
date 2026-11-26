#import "Basic";
using M :: #import "Math";

Entity :: struct {
    name: string;
    hp: int;
}

identity :: (x: $T) -> T { return x; }

count :: 10;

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
    same := identity(e);
    z := same.na/*|generic_member*/me;

    v := make_vec/*|using_module*/tor2(1.0);

    names := string.["a", "b"];
    for name: names { print("%\n", na/*|loop_var*/me); }
    entities: [..]Entity;
    for * entities { print("%\n", it/*|loop_ptr*/.hp); }
    for names { print("%\n", it/*|loop_it*/); }
    print("% % % % %\n", y, z, v, a, same);
}
