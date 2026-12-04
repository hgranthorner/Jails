#import "Basic";
Math :: #import "Math";
#load "shapes.jai";

Color :: enum {
    RED;
    GRE/*|enum_member_decl*/EN;
    BLUE;
}

Player :: struct {
    name: string;
    health: int; // Hit points.
    color: Color;
    position: Math.Vector2;
}

// Creates a player with the given name.
make_/*|hover_decl_name*/player :: (name: string, health := 100) -> Player {
    p: Pla/*|hover_struct*/yer;
    p.name = name;
    p.health = health;
    return p;
}

main :: () {
    player := make_player(/*|sig_first*/"bob", /*|sig_second*/50);
    pointer: *Player = *player;
    roster: [..]Player;
    print("% % %\n", poin/*|td_pointer*/ter, ros/*|td_array*/ter, player.co/*|td_member*/lor);
    player.color = .GR/*|enum_assign*/EEN;
    favorite: Col/*|hover_enum*/or = .BL/*|enum_decl*/UE;
    if favorite == {
        case .RE/*|enum_case*/D; print("red\n");
    }

    other := make_player(name = "x", hea/*|named_arg*/lth = 5);
    total := other.health;
    for i: 0..10 {
        to/*|compound*/tal += i;
    }

    ratio := cast(float) total;
    rect := Rect.{w/*|lit_member*/ = 2, h = 3};
    a := area(re/*|use_rect*/ct);

    print("% % %\n", player.hea/*|member*/lth, total, a);
    print("%\n", Ma/*|module_alias*/th.PI);
    print("%\n", Math.ab/*|module_abs*/s(-3));
    pri/*|hover_print*/nt("%\n", pla/*|local*/yer);
    print("%\n", /*|use_area*/area(rect));
}

// Same local name as in main; must not show up in main's `player` references.
helper :: () {
    player: Player;
    player.health = 1;
}

describe :: (x: int) -> string { return "int"; }
describe :: (x: string) -> string { return x; }
describe :: (x: float) -> string { return "float"; }

overloads :: () {
    rect := Rect.{1, 2};
    print("%\n", descr/*|overload_int*/ibe(1));
    print("%\n", descr/*|overload_string*/ibe("s"));
    print("%\n", descr/*|overload_unknown*/ibe(rect.w)); // Can't infer float here, so all overloads are candidates.
}
