// "What does the identifier under the cursor refer to?"
//
// Shared by go to definition, hover and (later) references, rename and highlight. Each
// resolver returns `handled` when it recognizes the syntactic situation, even if it couldn't
// find a target (then the answer is "nothing", and no fallback is tried).

Cursor_Target :: struct {
    cursor_node: *Node;   // Node under the cursor (null if none).
    ident: *Identifier;   // Set when cursor_node is an identifier.
    targets: []*Node;     // Declarations (or procedures' declarations) the identifier refers to.
}

// Find the node under an LSP position and resolve it. Allocates in the current allocator.
resolve_at_position :: (file: *Program_File, position: LSP_Position) -> Cursor_Target {
    result: Cursor_Target;

    cursor_location := lsp_location_to_node_location(position, file.path);
    result.cursor_node = get_node_by_location(file, cursor_location);
    if !result.cursor_node || result.cursor_node.kind != .IDENTIFIER return result;

    result.ident = cast(*Identifier) result.cursor_node;
    result.targets = resolve_identifier(result.ident);
    return result;
}

// The declaration the cursor is on: the target of an identifier, or a declaration whose name
// is under the cursor. Also returns the location of the name/identifier under the cursor.
resolve_symbol_at :: (file: *Program_File, position: LSP_Position) -> target: *Node, name_location: Node.Location {
    cursor := resolve_at_position(file, position);

    if cursor.ident && cursor.targets.count > 0 {
        return cursor.targets[0], cursor.ident.location;
    }

    // A member name inside an enum body, e.g. `GREEN;` in `Color :: enum { GREEN; }`.
    if cursor.ident && cursor.ident.parent && cursor.ident.parent.kind == .BLOCK {
        block := cast(*Block) cursor.ident.parent;
        if block.parent && block.parent.kind == .ENUM {
            member := get_block_member(block, cursor.ident);
            if member return member, cursor.ident.location;
        }
    }

    if cursor.cursor_node && cursor.cursor_node.kind == .DECLARATION {
        decl := cast(*Declaration) cursor.cursor_node;
        name_location := declaration_name_location(decl);
        if contains(name_location, lsp_location_to_node_location(position, file.path)) {
            return decl, name_location;
        }
    }

    return null, .{};
}

// The declaration starting at (line, byte column) in `path` named `name`. Used to find a
// declaration again from data the client echoes back (completion resolve, call hierarchy).
find_declaration_at :: (path: string, line: int, column: int, name: string) -> *Node {
    if !path return null;
    file := get_file(path);
    if !file return null;

    for node: file.nodes {
        if node.location.l0 != line || node.location.c0 != column continue;

        if node.kind == .DECLARATION && (cast(*Declaration) node).name == name return node;

        // Enum members without a value are plain identifiers in the enum's block.
        if node.kind == .IDENTIFIER && (cast(*Identifier) node).name == name {
            ident := cast(*Identifier) node;
            if ident.parent && ident.parent.kind == .BLOCK {
                member := get_block_member(cast(*Block) ident.parent, ident);
                if member return member;
            }
        }
    }

    return null;
}

// Location of just the name in `name :: ...` / `name: T` / `name := ...`.
declaration_name_location :: (decl: *Declaration) -> Node.Location {
    location := decl.location;
    location.l1 = location.l0;
    location.c1 = location.c0 + decl.name.count;
    return location;
}

resolve_identifier :: (ident: *Identifier) -> []*Node {
    single :: (node: *Node) -> []*Node {
        if !node return .[];
        nodes := NewArray(1, *Node);
        nodes[0] = node;
        return nodes;
    }

    handled, target := resolve_procedure_named_argument(ident);
    if handled return single(target);

    handled, target = resolve_struct_literal_member(ident);
    if handled return single(target);

    handled, target = resolve_inferred_enum_value(ident);
    if handled return single(target);

    handled, target = resolve_dot_member(ident);
    if handled return single(target);

    handled_call, overloads := resolve_procedure_call(ident);
    if handled_call return overloads;

    decls := get_identifier_decls(ident);

    // Enclosing scopes come first; a local (or loop variable, which has no parent) shadows
    // every global of the same name.
    if decls.count > 1 && (!decls[0].parent || is_local_declaration(decls[0])) return single(decls[0]);

    nodes := NewArray(decls.count, *Node);
    for decls nodes[it_index] = it;
    return nodes;
}

// The type an untyped literal (`.{...}`, `.[...]`) takes from where it's used.
inferred_literal_type :: (literal: *Node) -> *Node {
    parent := literal.parent;
    if !parent return null;

    if parent.kind == {
        case .DECLARATION;
            decl := cast(*Declaration) parent;
            if decl.type_inst && decl.expression == literal return get_node_type(decl.type_inst);

        case .BINARY_OPERATION;
            op := cast(*Binary_Operation) parent;
            if op.operation == .ASSIGN && op.right == literal && op.left {
                if op.left.kind == .BINARY_OPERATION return get_path_type(get_dot_path(cast(*Binary_Operation) op.left, null));
                return get_node_type(op.left);
            }

            // Named argument: `foo(config = .{...})`.
            if op.operation == .ASSIGN && op.right == literal && op.left && op.left.kind == .IDENTIFIER && op.parent && op.parent.kind == .PROCEDURE_CALL {
                parameter := call_parameter(cast(*Procedure_Call) op.parent, -1, (cast(*Identifier) op.left).name);
                if parameter return get_node_type(parameter);
            }

        case .PROCEDURE_CALL;
            call := cast(*Procedure_Call) parent;
            for call.arguments {
                if it != literal continue;
                parameter := call_parameter(call, it_index, "");
                if parameter return get_node_type(parameter);
            }

        case .RETURN;
            _return := cast(*Return) parent;
            procedure := cast(*Procedure) get_node_nearest_parent(parent, kind => kind == .PROCEDURE, limit = 64);
            if !procedure return null;
            for _return.returns {
                if it != literal continue;
                if it_index < procedure.returns.count return get_node_type(procedure.returns[it_index].expression);
            }
    }

    return null;
}

// The declaration of a call's parameter, by position (index >= 0) or by name.
call_parameter :: (call: *Procedure_Call, index: int, name: string) -> *Declaration {
    if !call.procedure || call.procedure.kind != .IDENTIFIER return null;

    for decl: get_identifier_decls(cast(*Identifier) call.procedure) {
        if !decl.expression || decl.expression.kind != .PROCEDURE continue;
        procedure := cast(*Procedure) decl.expression;

        for arg, arg_index: procedure.arguments {
            parameter := unwrap_polymorphic_constant(arg);
            if !parameter || parameter.kind != .DECLARATION continue;
            parameter_decl := cast(*Declaration) parameter;
            if (index >= 0 && arg_index == index) || (name.count > 0 && parameter_decl.name == name) return parameter_decl;
        }
        return null; // @TODO: overloads
    }
    return null;
}

#scope_file

// `foo(name = 1)`: the left side of a named argument.
resolve_procedure_named_argument :: (ident: *Identifier) -> handled: bool, target: *Node {
    if !ident.parent || ident.parent.kind != .BINARY_OPERATION return false, null;

    binary_op := cast(*Binary_Operation) ident.parent;
    if binary_op.right == ident return false, null; // Only the left side.

    if !binary_op.parent || binary_op.parent.kind != .PROCEDURE_CALL return false, null;
    procedure_call := cast(*Procedure_Call) binary_op.parent;

    if !procedure_call.procedure || procedure_call.procedure.kind != .IDENTIFIER return false, null;

    decls := get_identifier_decls(cast(*Identifier) procedure_call.procedure);
    if decls.count == 0 return false, null;

    procedure_decl := decls[0]; // @TODO: procedure overloading.
    if !procedure_decl.expression || procedure_decl.expression.kind != .PROCEDURE return false, null;

    procedure := cast(*Procedure) procedure_decl.expression;
    for arg: procedure.arguments {
        unwrapped_arg := unwrap_polymorphic_constant(arg);
        if !unwrapped_arg || unwrapped_arg.kind != .DECLARATION continue;

        arg_decl := cast(*Declaration) unwrapped_arg;
        if arg_decl.name == ident.name return true, arg_decl;
    }

    return false, null;
}

// `Foo.{name = 1}` or `.{name = 1}`: a member name in a struct literal. For untyped literals
// the type comes from context (typed declaration, assignment, call argument or return).
resolve_struct_literal_member :: (ident: *Identifier) -> handled: bool, target: *Node {
    if !ident.parent || ident.parent.kind != .BINARY_OPERATION return false, null;

    binary_op := cast(*Binary_Operation) ident.parent;
    if binary_op.right == ident return false, null; // Only the left side.

    if !binary_op.parent || binary_op.parent.kind != .LITERAL return false, null;
    literal := cast(*Literal) binary_op.parent;
    if literal.value_type != .STRUCT return false, null;

    struct_type: *Node;
    if literal.struct_literal_info.type {
        struct_type = get_node_type(literal.struct_literal_info.type);
    } else {
        struct_type = inferred_literal_type(literal);
    }
    if !struct_type return false, null;

    decl := get_member_in(struct_type, ident);
    if !decl return false, null;
    return true, decl;
}

// `.VALUE` where the enum type is inferred from context:
//   `x = .VALUE` / `x == .VALUE`, `x: Enum = .VALUE`, and `if x == { case .VALUE; }`.
resolve_inferred_enum_value :: (ident: *Identifier) -> handled: bool, target: *Node {
    if !ident.parent || ident.parent.kind != .UNARY_OPERATION return false, null;

    unary_op := cast(*Unary_Operation, ident.parent);
    if unary_op.operation != .DOT || !unary_op.parent return false, null;

    context_type: *Node;
    parent := unary_op.parent;

    if parent.kind == {
        case .BINARY_OPERATION;
            context_type = get_node_type(parent, true);

        case .DECLARATION;
            context_type = get_node_type(parent);

        case .CASE;
            // `if x == { case .VALUE; }`: the type of the switch condition.
            if parent.parent && parent.parent.kind == .BLOCK && parent.parent.parent && parent.parent.parent.kind == .IF {
                if_node := cast(*If) parent.parent.parent;
                context_type = get_node_type(if_node.condition, true);
            }

        case;
            return false, null;
    }

    if !context_type return false, null;

    decl := get_member_in(context_type, ident);
    if !decl return false, null;
    return true, decl;
}

// `a.b.c`: a member access.
resolve_dot_member :: (ident: *Identifier) -> handled: bool, target: *Node {
    if !ident.parent return false, null;

    leaf_node: *Node;
    op: *Binary_Operation;

    if ident.parent.kind == {
        case .BINARY_OPERATION;
            op = cast(*Binary_Operation) ident.parent;
            leaf_node = ident;

        case .ARRAY_SUBSCRIPT;
            array_subscript := cast(*Array_Subscript) ident.parent;
            if array_subscript.parent && array_subscript.parent.kind == .BINARY_OPERATION {
                op = cast(*Binary_Operation) array_subscript.parent;
                leaf_node = array_subscript;
            }

        case .PROCEDURE_CALL;
            proc_call := cast(*Procedure_Call) ident.parent;
            if proc_call.parent && proc_call.parent.kind == .BINARY_OPERATION {
                op = cast(*Binary_Operation) proc_call.parent;
                leaf_node = proc_call;
            }

        // @TODO: anything else?
    }

    if !op return false, null;

    path := get_dot_path(op, leaf_node);
    if path.count < 2 return false, null;

    path = array_view(path, 0, path.count-1);

    type := get_path_type(path);
    if !type return true, null;

    return true, get_member_in(type, ident);
}

// `foo(...)`: the overloads that fit the call. One if a single overload matches every argument
// type, otherwise every overload tied for the most leading matching arguments.
resolve_procedure_call :: (ident: *Identifier) -> handled: bool, targets: []*Node {
    if !ident.parent || ident.parent.kind != .PROCEDURE_CALL return false, .[];

    proc_call := cast(*Procedure_Call) ident.parent;
    if proc_call.procedure != ident return false, .[];

    decls := get_identifier_decls(ident);
    if decls.count == 0 return false, .[];

    Candidate :: struct {
        decl: *Node;
        score: int; // Leading arguments whose types match; -1 if the call can't fit.
    }
    candidates: [..]Candidate;

    for decl: decls {
        type := get_node_type(decl, stop_at_procedure=true);
        if !type || type.kind != .PROCEDURE continue;
        procedure := cast(*Procedure) type;
        if !procedure.parent continue;

        score := -1;
        if proc_call.arguments.count <= procedure.arguments.count {
            score = 0;
            for call_arg, index: proc_call.arguments {
                if !is_same_type(get_node_type(procedure.arguments[index]), get_node_type(call_arg)) break;
                score += 1;
            }
        }
        array_add(*candidates, .{procedure.parent, score});
    }

    if candidates.count == 0 return false, .[];

    best := -2;
    for candidates best = max(best, it.score);

    result: [..]*Node;
    for candidates if it.score == best array_add(*result, it.decl);

    // A unique full match wins outright; otherwise keep the ties (or everything if nothing fits).
    if best < 0 {
        array_reset(*result);
        for candidates array_add(*result, it.decl);
    }

    return true, result;
}
