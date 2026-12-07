// First-class scopes (Jai beta 0.3.001).
#import "Basic";
#import "Hash_Table";

Entity :: struct {
    name: string;
    hp: int;
}

// New-style for_expansion: iterators are bound into the `iterators` scope.
Entity_List :: struct {
    items: [..] Entity;
}

for_expansion :: (list: *Entity_List, body: Code, flags: For_Flags, iterators: Scope, body_scope: Scope) #expand {
    for i: 0..list.items.count-1 {
        it := list.items[i];
        it_index := i;
        #scope_bind(iterators)(it, it_index);
        #insert,scope(body_scope) body;
    }
}

// Old-style for_expansion with backticks; still accepted by the compiler.
Name_List :: struct {
    names: [..] string;
}

for_expansion :: (list: *Name_List, body: Code, flags: For_Flags) #expand {
    for i: 0..list.names.count-1 {
        `it := list.names[i];
        `it_index := i;
        #insert body;
    }
}

Add_Values :: (c1 := #scope_caller) #expand {
    value := 19;
    Sum(c1);
}

Sum :: (c1: Sc/*|scope_type*/ope, c2 := #scope_caller) #expand {
    result := c1.value + c2.value;
    print("Result is %\n", result);
}

Iterate :: (count: int, body: Code) #expand {
    iterator :: #scope_make(#scope_parent(body));
    user :: #scope_make(iter/*|make_arg*/ator);

    for index: 0..count-1 {
        value := index*index + 1;
        #scope_bind(iterator)(index, val/*|bind_name*/ue);
        #insert,scope(us/*|insert_scope*/er) body;
    }
}

Leave :: (caller := #scope_caller) #expand {
    defer,scope(cal/*|defer_scope*/ler) print("Done with caller's scope.\n");
}

// Jai beta 0.3.002: a macro returns a Scope as a constant, and the caller `using`s it.
Make_Counter :: () -> Scope #expand {
    scope :: #scope_make(null);
    total := 10;
    label := "count";
    hidden := 1; // Not bound: invisible to the caller.
    #scope_bind(scope)(total, label);
    return,macro_constant scope;
}

Five :: () -> int #expand {
    return,macro_constant 5;
}

uses_macro_scope :: () {
    using Make_Counter();
    five :: Five();
    print("% % %\n", tot/*|using_scope_name*/al, label, five);
    /*|using_scope_complete*/
}

main :: () {
    value := 23;
    uses_macro_scope();
    Add_Values();
    Leave();

    x := 3;
    here :: #scope_ident(/*|ident_arg*/x);
    if x > 5 {
        defer,scope(#scope_ident(x)) print("Done!\n");
    }

    Iterate(3, #code { print("[%] %\n", index, value); });

    entities: Entity_List;
    array_add(*entities.items, .{name = "a", hp = 1});
    for entities {
        print("% %\n", i/*|bound_it*/t.na/*|bound_member*/me, it_in/*|bound_index*/dex);
    }
    for e, n: entities {
        print("% %\n", e/*|bound_named*/.hp, n);
    }

    names: Name_List;
    array_add(*names.names, "x");
    for names {
        print("%\n", i/*|backtick_it*/t);
    }

    table: Table(string, int);
    table_add(*table, "one", 1);
    for table {
        print("% %\n", it_index, it); // Typed in tests/test_generics.py.
    }
}
