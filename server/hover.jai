// textDocument/hover: show the declaration the cursor refers to, plus its doc comment.

HOVER_MAX_LINES :: 30;

handle_hover :: (request: LSP_Request_Message_Hover) {
    push_allocator(temp);

    file_path := normalize_path(request.params.textDocument.uri);
    file := get_file(file_path);
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    target, range_location := resolve_symbol_at(file, request.params.position);
    if !target {
        lsp_respond(request.id, null);
        return;
    }

    builder: String_Builder;
    append(*builder, "```jai\n");
    append(*builder, hover_code(target));

    // Several overloads could match the call: list them all.
    cursor := resolve_at_position(file, request.params.position);
    if cursor.ident && cursor.targets.count > 1 {
        for 1..min(cursor.targets.count, 8)-1 {
            append(*builder, "\n");
            append(*builder, hover_code(cursor.targets[it]));
        }
    }
    append(*builder, "\n```");

    doc := doc_comment_for(target);
    if doc.count > 0 {
        append(*builder, "\n\n");
        append(*builder, doc);
    }

    hover: LSP_Hover;
    hover.contents.value = builder_to_string(*builder);
    hover.range = lsp_range_from_node(range_location.file, range_location.l0, range_location.c0, range_location.l1, range_location.c1);

    lsp_respond(request.id, hover);
}

// Source text covered by a location, or "" if the file isn't parsed.
location_source_text :: (location: Node.Location) -> string {
    file := get_file(location.file);
    if !file || location.l0 < 0 || location.l1 >= file.line_starts.count return "";

    start := file.line_starts[location.l0] + location.c0;
    end := file.line_starts[location.l1] + location.c1;
    start = clamp(start, 0, file.content.count);
    end = clamp(end, start, file.content.count);
    return slice(file.content, start, end - start);
}

// Display name of the type of `name := expression` ("" if unknown).
inferred_type_name :: (decl: *Declaration, depth := 0) -> string {
    if depth > 8 return "";

    // A loop variable of `for table` resolves under that table's instance (see bind_declaration).
    saved_bindings := active_bindings;
    defer active_bindings = saved_bindings;
    if bound_declarations.count > 0 {
        bindings := table_find_pointer(*bound_declarations, decl);
        if bindings active_bindings = bindings.*;
    }

    type := get_node_type(decl);
    if type {
        name := type_to_string(type);
        if name.count > 0 {
            // get_node_type drops pointers; put them back for display.
            depth := pointer_depth(decl.expression);
            if depth > 0 && type.kind != .UNARY_OPERATION {
                builder: String_Builder;
                for 1..depth append(*builder, "*");
                append(*builder, name);
                return builder_to_string(*builder);
            }
            return name;
        }
    }

    // get_path_type gives up on members of builtin type (`other.health` where health: int), so
    // look the member up and use its declared type.
    // Same for an element of such a member, or of a variable: `list.names[i]`, `names[i]`.
    expression := decl.expression;
    if !expression return "";

    subscripted := false;
    if expression.kind == .ARRAY_SUBSCRIPT {
        subscripted = true;
        expression = (cast(*Array_Subscript) expression).expression;
        if !expression return "";
    }

    member: *Declaration;
    if expression.kind == .IDENTIFIER && subscripted {
        decls := get_identifier_decls(cast(*Identifier) expression);
        if decls.count > 0 member = decls[0];
    } else if expression.kind == .BINARY_OPERATION {
        op := cast(*Binary_Operation) expression;
        if op.operation != .DOT return "";

        path := get_dot_path(op, null);
        if path.count < 2 return "";

        // `list.names[i]` parses as `list . (names[i])`.
        last := path[path.count - 1];
        if last.kind == .ARRAY_SUBSCRIPT && !subscripted {
            subscripted = true;
            last = (cast(*Array_Subscript) last).expression;
        }
        if !last || last.kind != .IDENTIFIER return "";

        parent_type := get_path_type(array_view(path, 0, path.count - 1));
        if !parent_type return "";

        // On an instance (`pair.first` with `pair: Pair(string, int)`), resolve the member under
        // its bindings: the declared type may be a struct parameter.
        if get_struct_instance(parent_type) {
            type := member_type(cast(*Struct) parent_type, cast(*Identifier) last, subscripted);
            if type return type_to_string(type);
        }

        member = get_member_in(parent_type, cast(*Identifier) last);
    }
    if !member return "";

    if subscripted {
        if !member.type_inst || member.type_inst.kind != .ARRAY_TYPE return "";
        element := (cast(*Array_Type) member.type_inst).element_type;
        if !element return "";
        return type_to_string(element);
    }

    if member.type_inst return type_to_string(member.type_inst);
    if member.expression && !member.const return inferred_type_name(member, depth + 1);
    return "";
}

// Number of `*` in the type of a value expression (get_node_type unwraps pointers).
pointer_depth :: (expression: *Node, depth := 0) -> int {
    if !expression || depth > 16 return 0;

    leading_pointers :: (type: *Node) -> int, *Node {
        count := 0;
        while type && type.kind == .UNARY_OPERATION && (cast(*Unary_Operation) type).operation == .POINTER {
            count += 1;
            type = (cast(*Unary_Operation) type).expression;
        }
        return count, type;
    }

    if expression.kind == {
        case .UNARY_OPERATION;
            op := cast(*Unary_Operation) expression;
            if op.operation == .POINTER return 1 + pointer_depth(op.expression, depth + 1); // `*x`
            if op.operation == .POINTER_DEREFERENCE return max(pointer_depth(op.expression, depth + 1) - 1, 0);

        case .IDENTIFIER;
            decls := get_identifier_decls(cast(*Identifier) expression);
            if decls.count == 0 return 0;
            if decls[0].type_inst return leading_pointers(decls[0].type_inst);
            if !decls[0].const return pointer_depth(decls[0].expression, depth + 1);

        case .PROCEDURE_CALL;
            call := cast(*Procedure_Call) expression;
            if !call.procedure return 0;
            procedure: *Node;
            if call.procedure.kind == .IDENTIFIER {
                // Overloads: take the one the call resolves to (`array_add(*a)` -> `*T`).
                decls := get_identifier_decls(cast(*Identifier) call.procedure);
                if decls.count > 1 {
                    chosen := select_overload_for_call(decls, call);
                    if chosen procedure = get_node_type(chosen, stop_at_procedure=true);
                }
            }
            if !procedure procedure = get_node_type(call.procedure, stop_at_procedure=true);
            if !procedure || procedure.kind != .PROCEDURE || (cast(*Procedure) procedure).returns.count == 0 return 0;

            return_type := (cast(*Procedure) procedure).returns[0].expression;
            count := leading_pointers(return_type);
            argument, is_type_argument := bound_type_argument(cast(*Procedure) procedure, call, return_type);
            if argument {
                if is_type_argument count += leading_pointers(argument);
                else count += pointer_depth(argument, depth + 1);
            }
            return count;
    }

    return 0;
}

// Display name of a resolved type ("" if it can't be named).
type_to_string :: (type: *Node) -> string {
    if type.kind == .LITERAL {
        literal := cast(*Literal) type;
        if literal.value_type == {
            case .INT;    return "int";
            case .FLOAT;  return "float";
            case .STRING; return "string";
            case .BOOL;   return "bool";
            case .STRUCT;
                if literal.struct_literal_info.type return type_to_string(literal.struct_literal_info.type);
        }
        return "";
    }

    if type.kind == .STRUCT {
        instance := get_struct_instance(type);
        if instance return instance_to_string(instance);
    }

    if type.kind == .STRUCT || type.kind == .ENUM || type.kind == .UNION {
        if type.parent && type.parent.kind == .DECLARATION return (cast(*Declaration) type.parent).name;
        return "";
    }

    // Arrays whose element was resolved to a type node (`[] Entity` from `-> [] T`).
    if type.kind == .ARRAY_TYPE {
        array := cast(*Array_Type) type;
        if array.element_type && (array.element_type.kind == .STRUCT || array.element_type.kind == .ENUM || array.element_type.kind == .UNION) {
            element := type_to_string(array.element_type);
            if element.count == 0 return "";

            prefix: Array_Type = array.*;
            prefix.element_type = null;
            builder: String_Builder;
            ast_print(*builder, *prefix);
            append(*builder, element);
            return builder_to_string(*builder);
        }
    }

    builder: String_Builder;
    ast_print(*builder, type);
    result := builder_to_string(*builder);

    // ast_print falls back to the node kind name for things it can't print.
    if result == tprint("%", type.kind) return "";
    return result;
}

// (Helpers below are shared with completion resolve.)

hover_code :: (target: *Node) -> string {
    if target.kind != .DECLARATION return trim_code(location_source_text(target.location));

    decl := cast(*Declaration) target;
    expression := decl.expression;

    if expression && expression.kind == .PROCEDURE {
        // Only the header: `name :: (args) -> returns`.
        procedure := cast(*Procedure) expression;
        header := procedure.header_location;
        if header.l1 > 0 || header.c1 > 0 {
            location := decl.location;
            location.l1 = header.l1;
            location.c1 = header.c1;
            text := trim_code(location_source_text(location));
            if text.count > 0 return text;
        }
    }

    // Synthesized declarations (loop variables `it`, `name` in `for name: names`) have a type but
    // no source of their own.
    if !decl.parent && decl.type_inst {
        type_name := type_to_string(decl.type_inst);
        if type_name.count > 0 && type_name != "---" return tprint("%: %", decl.name, type_name);
    }

    // `x := expr`: show the inferred type.
    if !decl.type_inst && !decl.const && expression {
        type_name := inferred_type_name(decl);
        if type_name.count > 0 return tprint("%: %", decl.name, type_name);
    }

    text := trim_code(location_source_text(decl.location));
    if text.count > 0 return text;

    builder: String_Builder;
    ast_print(*builder, decl);
    return builder_to_string(*builder);
}

// Strip trailing `;`/whitespace and cap the number of lines.
trim_code :: (input: string) -> string {
    text := trim(input);
    while text.count > 0 && text[text.count - 1] == #char ";" {
        text.count -= 1;
        text = trim_right(text);
    }

    lines := split(text, "\n");
    if lines.count <= HOVER_MAX_LINES return text;

    builder: String_Builder;
    for 0..HOVER_MAX_LINES-1 {
        append(*builder, lines[it]);
        append(*builder, "\n");
    }
    append(*builder, "    ...");
    return builder_to_string(*builder);
}

// Line comments directly above the declaration (no blank line in between), or a comment
// trailing on the declaration's last line.
doc_comment_for :: (target: *Node) -> string {
    file := get_file(target.location.file);
    if !file return "";

    location := target.location;

    // Trailing comment: `health: int; // Hit points`.
    for comment: file.comments {
        if comment.l0 == location.l1 && comment.c0 >= location.c1 {
            return comment_text(comment, location.file);
        }
        if comment.l0 > location.l1 break;
    }

    // A comment above only documents a declaration that starts its line (not e.g. a parameter).
    decl_line := get_line_text(file.content, file.line_starts, location.l0);
    if trim(slice(decl_line, 0, min(location.c0, decl_line.count))).count > 0 return "";

    // Find the last comment ending on the line directly above, then walk upward.
    index := -1;
    for comment: file.comments {
        if comment_end_line(comment) == location.l0 - 1 index = it_index;
        if comment.l0 >= location.l0 break;
    }
    if index < 0 return "";

    first := index;
    while first > 0 {
        previous := file.comments[first - 1];
        if comment_end_line(previous) != file.comments[first].l0 - 1 break;
        first -= 1;
    }

    // The comment block must be on its own lines, not trailing code above.
    first_comment := file.comments[first];
    line_before_comment := get_line_text(file.content, file.line_starts, first_comment.l0);
    if trim(slice(line_before_comment, 0, min(cast(int) first_comment.c0, line_before_comment.count))).count > 0 return "";

    builder: String_Builder;
    for first..index {
        if it > first append(*builder, "\n");
        append(*builder, comment_text(file.comments[it], location.file));
    }
    return builder_to_string(*builder);
}

comment_text :: (comment: Comment_Token, path: string) -> string {
    location: Node.Location;
    location.file = path;
    location.l0 = comment.l0;
    location.c0 = comment.c0;
    location.l1 = comment.l1;
    location.c1 = comment.c1;
    text := trim(location_source_text(location));

    if begins_with(text, "//") {
        return trim(slice(text, 2, text.count - 2));
    }

    if begins_with(text, "/*") {
        text = slice(text, 2, text.count - 2);
        if ends_with(text, "*/") text.count -= 2;
        return trim(text);
    }

    return text;
}

// `Pool(Entity)` for an instance made by `Pool(Entity)` or by `-> Pool(T)` with T bound.
// Aliases (`Entity_Pool :: Pool(Entity)`) keep their name, nested structs (`Slot`) their own.
instance_to_string :: (instance: *Struct_Instance) -> string {
    name := "";
    if instance.declared.parent && instance.declared.parent.kind == .DECLARATION {
        name = (cast(*Declaration) instance.declared.parent).name;
    }

    binding := instance.bindings;
    if !binding || binding.declared != instance.declared return name;

    call := binding.call;
    if call.parent && call.parent.kind == .DECLARATION {
        alias := cast(*Declaration) call.parent;
        if alias.const && alias.expression == cast(*Node) call return alias.name;
    }

    saved_bindings, saved_params := active_bindings, active_params;
    defer { active_bindings = saved_bindings; active_params = saved_params; }

    builder: String_Builder;
    append(*builder, name);
    append(*builder, "(");
    for arg: call.arguments {
        if it_index > 0 append(*builder, ", ");

        value := arg;
        if arg.kind == .BINARY_OPERATION && (cast(*Binary_Operation) arg).operation == .ASSIGN {
            op := cast(*Binary_Operation) arg;
            if op.left && op.left.kind == .IDENTIFIER {
                append(*builder, (cast(*Identifier) op.left).name);
                append(*builder, " = ");
            }
            value = op.right;
        }

        // Type arguments print as their resolved type; values (`4`) as written.
        text := "";
        if value && value.kind != .LITERAL {
            active_bindings = binding.next;
            active_params = binding.params;
            resolved := get_node_type(value);
            if resolved text = type_to_string(resolved);
        }
        if text.count == 0 && value text = location_source_text(value.location);
        append(*builder, text);
    }
    append(*builder, ")");
    return builder_to_string(*builder);
}
