

handle_completitions :: (request: LSP_Request_Message_Completion) {
    push_allocator(temp);

    file_path := normalize_path(request.params.textDocument.uri);

    file := get_file(file_path);
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    cursor_location := lsp_location_to_node_location(request.params.position, file_path);

    // We don't wanna to give completions inside comments.
    if inside_comment(cursor_location) {
        lsp_respond(request.id, null);
        return;
    }

    cursor_node := get_node_by_location(file, cursor_location);

    if cursor_node {
        // We don't wanna to give completions inside strings.
        if cursor_node.kind == .DIRECTIVE_STRING || (cursor_node.kind == Node.Kind.LITERAL && cursor_node.(*Literal).value_type == .STRING) {
            lsp_respond(request.id, null);
            return;
        }

        if cursor_node.kind == .DIRECTIVE_IMPORT {
            handle_completitions_import(request, xx cursor_node);
            return;
        }

        if cursor_node.kind == .DIRECTIVE_LOAD {
            handle_completitions_load(request, file, xx cursor_node);
            return;
        }

        if handle_struct_literal_completions(request, cursor_node) return;

        // `.GR|`: a partially typed inferred enum value. Complete as if the cursor were on the `.`.
        if cursor_node.kind == .IDENTIFIER && cursor_node.parent && cursor_node.parent.kind == .UNARY_OPERATION {
            unary := cast(*Unary_Operation) cursor_node.parent;
            if unary.operation == .DOT {
                if handle_assignment_completitions(request, unary) return;
                if handle_case_completions(request, unary) return;
                if handle_types_in_declaration(request, unary) return;
            }
        }

        if handle_dot_completitions(request, cursor_node, cursor_location) {
            return;
        }

        if handle_assignment_completitions(request, cursor_node) {
            return;
        }

        if handle_case_completions(request, cursor_node) {
            return;
        }

        if handle_types_in_declaration(request, cursor_node) {
            return;
        }
    }

    // General
    decls := get_declarations(file, cursor_node, *cursor_location);
    send_completions_decls(request, decls, should_add_basic_keywords=true, extra=named_argument_completions(cursor_node));
}

// `foo(na|` / `foo(name = ...)`: offer `name = ` for the callee's parameters that the call
// hasn't named yet.
named_argument_completions :: (cursor_node: *Node) -> []LSP_Completion_Item {
    if !cursor_node return .[];

    call: *Procedure_Call;
    current: *Identifier;

    if cursor_node.kind == .PROCEDURE_CALL {
        call = cast(*Procedure_Call) cursor_node;
    } else if cursor_node.kind == .IDENTIFIER && cursor_node.parent {
        ident := cast(*Identifier) cursor_node;
        parent := cursor_node.parent;
        if parent.kind == .PROCEDURE_CALL && (cast(*Procedure_Call) parent).procedure != cursor_node {
            call = cast(*Procedure_Call) parent;
            current = ident;
        } else if parent.kind == .BINARY_OPERATION && parent.parent && parent.parent.kind == .PROCEDURE_CALL {
            op := cast(*Binary_Operation) parent;
            if op.operation == .ASSIGN && op.left == cursor_node {
                call = cast(*Procedure_Call) parent.parent;
                current = ident;
            }
        }
    }

    if !call || !call.procedure || call.procedure.kind != .IDENTIFIER return .[];

    procedure: *Procedure;
    for get_identifier_decls(cast(*Identifier) call.procedure) {
        if it.expression && it.expression.kind == .PROCEDURE {
            procedure = cast(*Procedure) it.expression;
            break;
        }
    }
    if !procedure return .[];

    // Parameters already passed by name (other than the one being typed).
    named: [..]string;
    for arg: call.arguments {
        if arg.kind != .BINARY_OPERATION continue;
        op := cast(*Binary_Operation) arg;
        if op.operation != .ASSIGN || !op.left || op.left.kind != .IDENTIFIER || op.left == current continue;
        array_add(*named, (cast(*Identifier) op.left).name);
    }

    items: [..]LSP_Completion_Item;
    for arg: procedure.arguments {
        unwrapped := unwrap_polymorphic_constant(arg);
        if !unwrapped || unwrapped.kind != .DECLARATION continue;
        decl := cast(*Declaration) unwrapped;
        if array_find(named, decl.name) continue;

        item: LSP_Completion_Item;
        item.label = tprint("% =", decl.name);
        item.insertText = tprint("% = ", decl.name);
        item.kind = xx LSP_Completion_Item.Kind.Field;
        item.labelDetails.description = "named argument";
        item.data.file = decl.location.file;
        item.data.line = decl.location.l0;
        item.data.column = decl.location.c0;
        item.data.name = decl.name;
        item.data.name = decl.name;
        array_add(*items, item);
    }

    return items;
}

handle_completitions_load :: (request: LSP_Request_Message_Completion, file: *Program_File, directive_load: *Directive_Load) {
    completions: [..]LSP_Completion_Item;
    current_file_dir := path_strip_filename(file.path);

    visit_file :: (info: *File_Visit_Info, completions: *[..]LSP_Completion_Item) {
        if !info.is_directory && !contains(info.short_name, ".jai") return;

        // visit_files reuses the buffers behind info's strings: copy them.
        name := copy_string(info.short_name);
        array_add(completions, .{
            label=name,
            kind=xx (ifx info.is_directory then LSP_Completion_Item.Kind.Folder else LSP_Completion_Item.Kind.File),
            insertText=name,
            insertTextFormat=xx LSP_Completion_Item.Insert_Text_Format.SNIPPET,
            labelDetails = .{ description=copy_string(info.full_name) }
        });
    }

    path_to_visit := current_file_dir;
    if contains(directive_load.file, "/") {
        path_to_visit = tprint("%/%", path_to_visit, directive_load.file);
    }

    is_dir, ok := is_directory(path_to_visit);
    if !is_dir || !ok {
        lsp_respond(request.id, null);
        return;
    }

    visit_files(path_to_visit, false, *completions, visit_file, true, true);

    lsp_respond(request.id, completions);
}

handle_completitions_import :: (request: LSP_Request_Message_Completion, directive_import: *Directive_Import) {
    completions: [..]LSP_Completion_Item;

    modules_dir := sprint("%/modules", server.args.jai_path);

    visit_modules :: (info: *File_Visit_Info, completions: *[..]LSP_Completion_Item) {
        if !info.is_directory && !contains(info.short_name, ".jai") return;

        // visit_files reuses the buffers behind info's strings: copy them.
        module_name := copy_string(info.short_name);
        if !info.is_directory {
            module_name = replace(info.short_name, ".jai", "");
        } else {
            if !file_exists(tprint("%/module.jai", info.full_name)) return;
        }

        array_add(completions, .{
            label=module_name,
            kind=xx LSP_Completion_Item.Kind.Module,
            insertText=module_name,
            insertTextFormat=xx LSP_Completion_Item.Insert_Text_Format.SNIPPET,
            labelDetails = .{ description=copy_string(info.full_name) }
        });
    }

    // Compiler modules
    visit_files(modules_dir, false, *completions, visit_modules, true, true);

    // Local modules
    for local_module: server.local_modules {
        local_modules_dir := ifx is_absolute_path(local_module) then local_module else tprint("%/%", server.project_root, local_module);
        is_dir, ok := is_directory(local_modules_dir);
        if !is_dir || !ok continue; // e.g. the default "modules" folder doesn't exist
        visit_files(local_modules_dir, false, *completions, visit_modules, true, true);
    }

    lsp_respond(request.id, completions);
}

MAX_METHOD_COMPLETIONS :: 50;

add_method_style_completions :: (items: *[..]LSP_Completion_Item, request: LSP_Request_Message_Completion, receiver_start: *Node, struct_type: *Struct, receiver_is_pointer: bool) {
    file := get_file(normalize_path(request.params.textDocument.uri));
    if !file return;

    // The receiver text `a.b` runs from the start of the path to the `.` before the word
    // being typed. Only single-line receivers.
    cursor := lsp_location_to_node_location(request.params.position, file.path);
    line := get_line_text(file.content, file.line_starts, cursor.l0);
    word_start := min(cursor.c0, line.count);
    while word_start > 0 {
        c := line[word_start - 1];
        if !((c >= #char "a" && c <= #char "z") || (c >= #char "A" && c <= #char "Z") || (c >= #char "0" && c <= #char "9") || c == #char "_") break;
        word_start -= 1;
    }
    if word_start == 0 || line[word_start - 1] != #char "." return;
    if receiver_start.location.l0 != cursor.l0 || receiver_start.location.c0 >= word_start - 1 return;
    receiver := slice(line, receiver_start.location.c0, word_start - 1 - receiver_start.location.c0);

    delete_range := lsp_range_from_node(file.path, cursor.l0, receiver_start.location.c0, cursor.l0, word_start);

    for decl: get_declarations(file) {
        if items.count >= MAX_METHOD_COMPLETIONS break;
        if !decl.const || !decl.expression || decl.expression.kind != .PROCEDURE continue;
        procedure := cast(*Procedure) decl.expression;
        if procedure.arguments.count == 0 continue;

        first := unwrap_polymorphic_constant(procedure.arguments[0]);
        if !first || first.kind != .DECLARATION || !(cast(*Declaration) first).type_inst continue;
        type_inst := (cast(*Declaration) first).type_inst;

        // Cheap name check before resolving: the parameter type must mention the struct's name.
        struct_name := ifx struct_type.parent && struct_type.parent.kind == .DECLARATION then (cast(*Declaration) struct_type.parent).name else "";
        if !struct_name continue;
        base := type_inst;
        wants_pointer := false;
        if base.kind == .UNARY_OPERATION && (cast(*Unary_Operation) base).operation == .POINTER {
            wants_pointer = true;
            base = (cast(*Unary_Operation) base).expression;
        }
        if !base || base.kind != .IDENTIFIER || (cast(*Identifier) base).name != struct_name continue;
        if declared_struct(get_node_type(base)) != declared_struct(struct_type) continue;

        argument := receiver;
        if wants_pointer && !receiver_is_pointer argument = tprint("*%", receiver);
        if !wants_pointer && receiver_is_pointer argument = tprint("%.*", receiver);
        rest := ifx procedure.arguments.count > 1 then ", $0" else "$0";

        edits := NewArray(1, LSP_Text_Edit);
        edits[0] = .{range = delete_range, newText = ""};

        item: LSP_Completion_Item;
        item.label = decl.name;
        item.insertText = tprint("%(%0%)", decl.name, argument, rest);
        item.insertTextFormat = xx LSP_Completion_Item.Insert_Text_Format.SNIPPET;
        item.kind = xx LSP_Completion_Item.Kind.Method;
        item.labelDetails.detail = tprint("(%)", receiver);
        item.labelDetails.description = "method-style call";
        item.additionalTextEdits = edits;
        item.data.file = decl.location.file;
        item.data.line = decl.location.l0;
        item.data.column = decl.location.c0;
        item.data.name = decl.name;
        array_add(items, item);
    }
}

// Whether the value a dot path ends with is a pointer (`e` in `e.`, `a.next` in `a.next.`).
path_is_pointer :: (path: []*Node) -> bool {
    if path.count == 0 return false;
    if path.count == 1 return pointer_depth(path[0]) > 0;

    last := path[path.count - 1];
    if last.kind != .IDENTIFIER return false;
    parent_type := get_path_type(array_view(path, 0, path.count - 1));
    if !parent_type return false;
    member := get_member_in(parent_type, cast(*Identifier) last);
    if !member return false;
    if member.type_inst {
        return member.type_inst.kind == .UNARY_OPERATION && (cast(*Unary_Operation) member.type_inst).operation == .POINTER;
    }
    return member.expression && pointer_depth(member.expression) > 0;
}

// Member names inside `.{na|}` / `Foo.{na| = 1}`.
handle_struct_literal_completions :: (request: LSP_Request_Message_Completion, cursor_node: *Node) -> bool {
    node := cursor_node;
    if node.kind == .IDENTIFIER && node.parent && node.parent.kind == .BINARY_OPERATION {
        op := cast(*Binary_Operation) node.parent;
        if op.operation != .ASSIGN || op.left != node return false;
        node = op;
    }
    if node.kind != .IDENTIFIER && node.kind != .BINARY_OPERATION return false;
    if !node.parent || node.parent.kind != .LITERAL return false;

    literal := cast(*Literal) node.parent;
    if literal.value_type != .STRUCT return false;

    struct_type: *Node;
    if literal.struct_literal_info.type {
        struct_type = get_node_type(literal.struct_literal_info.type);
    } else {
        struct_type = inferred_literal_type(literal);
    }
    if !struct_type return false;

    return handle_completitions_for_node(request, struct_type);
}

handle_dot_completitions :: (request: LSP_Request_Message_Completion, cursor_node: *Node, cursor_location: Node.Location) -> bool {
    if !cursor_node {
        return false;
    }

    // `Math.ab|s(x)` / `a.ite|ms[0]`: the identifier is the callee of a call (or the base of a
    // subscript) on the right of the dot. Complete as if the call weren't there.
    if cursor_node.kind == .IDENTIFIER && cursor_node.parent {
        parent := cursor_node.parent;
        if parent.kind == .PROCEDURE_CALL && (cast(*Procedure_Call) parent).procedure == cursor_node {
            cursor_node = parent;
        } else if parent.kind == .ARRAY_SUBSCRIPT && (cast(*Array_Subscript) parent).expression == cursor_node {
            cursor_node = parent;
        }
    }

    op: *Binary_Operation;
    if is_dot_binary_op(cursor_node) {
        op = cast(*Binary_Operation) cursor_node;
    } else if is_dot_binary_op(cursor_node.parent) {
        op = cast(*Binary_Operation) cursor_node.parent;
    } else {
        return false;
    }

    root_binary_op := op;
    while root_binary_op.right && root_binary_op.right.kind == .BINARY_OPERATION {
        right := cast(*Binary_Operation) root_binary_op.right;
        if right.operation != .DOT || is_after(cursor_location, right.location) {
            break;
        }

        root_binary_op = right;
    }

    if root_binary_op.operation != .DOT {
        return false;
    }

    path: [..]*Node;

    array_add(*path, root_binary_op.left);

    current := root_binary_op.parent;
    while current && current.kind == .BINARY_OPERATION {
        current_op := cast(*Binary_Operation) current;
        if current_op.operation != .DOT {
            break;
        }

        if current_op.left {
            array_add(*path, current_op.left);
        }

        current = current.parent;
    }

    array_reverse(path);

    type := get_path_type(path);
    if !type {
        lsp_respond(request.id, null);
        return true;
    }

    // `ptr.` -> also offer `*` (dereference: `ptr.*`).
    extra: [..]LSP_Completion_Item;
    if path_is_pointer(path) {
        array_add(*extra, .{
            label = "*",
            insertText = "*",
            kind = xx LSP_Completion_Item.Kind.Operator,
            labelDetails = .{description = "dereference"},
        });
    }

    // `x.` on a struct value: also offer `foo(x, ...)` for procedures taking that struct first.
    if type.kind == .STRUCT && path.count > 0 {
        add_method_style_completions(*extra, request, path[0], cast(*Struct) type, path_is_pointer(path));
    }

    return handle_completitions_for_node(request, type, extra);
}

handle_types_in_declaration :: (request: LSP_Request_Message_Completion, cursor_node: *Node) -> bool {
    if cursor_node.kind == .UNARY_OPERATION && cursor_node.parent && cursor_node.parent.kind == .DECLARATION {
        node_type := get_node_type(cursor_node.parent);
        if !node_type {
            return false;
        }

        return handle_completitions_for_node(request, node_type);
    }


    return false;
}

handle_case_completions :: (request: LSP_Request_Message_Completion, cursor_node: *Node) -> bool {
    if cursor_node.kind == .UNARY_OPERATION && cursor_node.parent && cursor_node.parent.kind == .CASE {
        case_node := cast(*Case)cursor_node.parent;

        if case_node.parent && case_node.parent.kind == .BLOCK && case_node.parent.parent && case_node.parent.parent.kind == .IF {
            if_node := cast(*If)case_node.parent.parent;

            case_type := get_node_type(if_node.condition, true);
            if !case_type {
                return false;
            }

            return handle_completitions_for_node(request, case_type);
        }
    }

    return false;
}

handle_assignment_completitions :: (request: LSP_Request_Message_Completion, cursor_node: *Node) -> bool {
    op: *Binary_Operation;
    if cursor_node.kind == .BINARY_OPERATION {
        op = cast(*Binary_Operation, cursor_node);
    } else if cursor_node.parent && cursor_node.parent.kind == .BINARY_OPERATION {
        op = cast(*Binary_Operation, cursor_node.parent);
    } else {
        return false;
    }

    if op.operation != .ASSIGN && op.operation != .IS_EQUAL && op.operation != .IS_NOT_EQUAL {
        return false;
    }

    // @TODO: support more types!
    if cursor_node.kind != .UNARY_OPERATION {
        return false;
    }

    left_type := get_node_type(op, true);
    if !left_type {
        return false;
    }

    return handle_completitions_for_node(request, left_type);
}

handle_completitions_for_node :: (request: LSP_Request_Message_Completion, node: *Node, extra: []LSP_Completion_Item = .[]) -> bool {
    decls: [..]*Declaration;
    defer array_free(decls);

    // This is a macro so the declaration survive until parent scope.
    add_decls_from_internal_array_struct :: (decls: *[..]*Declaration, resizable: bool, type: *Node) #expand {
        internal_array_struct := get_internal_array_struct(resizable);
        if !internal_array_struct {
            return;
        }

        for member: internal_array_struct.block.members {
            if member.kind != .DECLARATION {
                continue;
            }

            decl := cast(*Declaration) member;
            if decl.name == "data" && type {
                data_decl := Declaration.{
                    name = "data",
                    type_inst = *(Unary_Operation.{
                        operation=.POINTER,
                        expression=type
                    }),
                };

                array_add(decls, *data_decl);
                continue;
            }

            array_add(decls, decl);
        }
    }

    if node.kind == {
        case .UNION; #through;
        case .ENUM; #through;
        case .STRUCT;
            add_all_fields_of(*decls, node);

        case .ARRAY_TYPE;
            array_type := cast(*Array_Type, node);
            add_decls_from_internal_array_struct(*decls, array_type.resizable, array_type.element_type);

        case .IDENTIFIER;
            identifier := cast(*Identifier, node);

            if identifier.name == {
                case "string";
                    internal_string_struct := get_internal_string_struct();
                    if internal_string_struct {
                        return handle_completitions_for_node(request, internal_string_struct, extra);
                    }
            }

        case .LITERAL;
            literal := cast(*Literal, node);

            if literal.value_type == {
                case .STRING;
                    internal_string_struct := get_internal_string_struct();
                    if internal_string_struct {
                        return handle_completitions_for_node(request, internal_string_struct, extra);
                    }

                case .ARRAY;
                    array_literal_info := literal.values.array_literal_info;
                    add_decls_from_internal_array_struct(*decls, false, array_literal_info.element_type);
            }

        case .DIRECTIVE_IMPORT;
            import := cast(*Directive_Import) node;

            module_file_path := get_module_import_path(import, node.location.file);
            module_file := get_file(module_file_path);

            if !module_file {
                return false;
            }

            for get_declarations(module_file, only_loaded=true) {
                array_add(*decls, it);
            }
    }

    // if decls.count == 0 {
    //     return false;
    // }

    send_completions_decls(request, decls, extra=extra);

    return true;
}

add_basic_keywords :: (completions: *[..]LSP_Completion_Item) {
    array_add(completions, .{label="string", insertText="string", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="bool", insertText="bool", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="int", insertText="int", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="s64", insertText="s64", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="s32", insertText="s32", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="s16", insertText="s16", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="s8", insertText="s8", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="u8", insertText="u8", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="u16", insertText="u16", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="u32", insertText="u32", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="u64", insertText="u64", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="float", insertText="float", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="float32", insertText="float32", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="float64", insertText="float64", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="Any", insertText="Any", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});

    array_add(completions, .{label="struct", insertText="struct", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="enum", insertText="enum", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="enum_flags", insertText="enum_flags", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});

    // Keywords and builtins that were missing.
    for string.["while", "defer", "xx", "ifx", "union", "push_context", "it", "it_index", "null", "true", "false", "void", "Type", "Code", "Scope", "no_inline", "operator", "interface"] {
        array_add(completions, .{label=it, insertText=it, kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    }
    for string.["size_of", "type_of", "type_info", "initializer_of", "is_constant", "cast", "align_of"] {
        array_add(completions, .{
            label=it,
            insertText=tprint("%($0)", it),
            insertTextFormat=xx LSP_Completion_Item.Insert_Text_Format.SNIPPET,
            kind=cast(u8) LSP_Completion_Item.Kind.Function,
            labelDetails=.{description="builtin"},
        });
    }

    array_add(completions, .{label="return", insertText="return", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="break", insertText="break", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="case", insertText="case", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="remove", insertText="remove", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="continue", insertText="continue", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="if", insertText="if", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="else", insertText="else", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="for", insertText="for", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="then", insertText="then", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="using", insertText="using", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="context", insertText="context", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    array_add(completions, .{label="inline", insertText="inline", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});

    // array_add(completions, .{label="#if", insertText="#if", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#ifx", insertText="#ifx", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#run", insertText="#run", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#insert", insertText="#insert", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#code", insertText="#code", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#compile_time", insertText="#compile_time", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#modify", insertText="#modify", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#placeholder", insertText="#placeholder", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#bake_arguments", insertText="#bake_arguments", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#expand", insertText="#expand", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#no_reset", insertText="#no_reset", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#assert", insertText="#assert", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#compiler", insertText="#compiler", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#exists", insertText="#exists", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#procedure_name", insertText="#procedure_name", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#location", insertText="#location", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#caller_location", insertText="#caller_location", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#filepath", insertText="#filepath", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#dump", insertText="#dump", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#import", insertText="#import", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#load", insertText="#load", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#module_parameters", insertText="#module_parameters", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#scope_file", insertText="#scope_file", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#scope_export", insertText="#scope_export", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#add_context", insertText="#add_context", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#Context", insertText="#Context", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#foreign", insertText="#foreign", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#elsewhere", insertText="#elsewhere", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#library", insertText="#library", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#c_call", insertText="#c_call", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#cpp_method", insertText="#cpp_method", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#cpp_return_type_is_non_pod", insertText="#cpp_return_type_is_non_pod", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#program_export", insertText="#program_export", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#intrinsic", insertText="#intrinsic", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#no_context", insertText="#no_context", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#type", insertText="#type", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#as", insertText="#as", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#align", insertText="#align", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#overlay", insertText="#overlay", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#no_padding", insertText="#no_padding", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#this", insertText="#this", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#specified", insertText="#specified", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#complete", insertText="#complete", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#type_info_none", insertText="#type_info_none", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#type_info_procedures_are_void_pointers", insertText="#type_info_procedures_are_void_pointers", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#type_info_no_size_complaint", insertText="#type_info_no_size_complaint", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#through", insertText="#through", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#char", insertText="#char", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#string", insertText="#string", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#bytes", insertText="#bytes", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#asm", insertText="#asm", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#no_abc", insertText="#no_abc", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#no_aoc", insertText="#no_aoc", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#no_debug", insertText="#no_debug", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#deprecated", insertText="#deprecated", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
    // array_add(completions, .{label="#symmetric", insertText="#symmetric", kind=cast(u8) LSP_Completion_Item.Kind.Keyword});
}

// Lists longer than this are filtered on the server by the word being typed and sent as
// incomplete, so the client asks again as the user types. (Importing POSIX alone brings ~10k
// names into scope; sending them all was ~6MB per request.)
MAX_COMPLETION_ITEMS :: 500;

send_completions_decls :: (request: LSP_Request_Message_Completion, decls_in: []*Declaration, should_add_basic_keywords := false, extra: []LSP_Completion_Item = .[]) {
    completions: [..]LSP_Completion_Item;
    defer array_free(completions);

    fixed: [..]LSP_Completion_Item; // Named arguments, keywords: cheap, already built.
    array_add(*fixed, ..extra);
    if should_add_basic_keywords {
        add_basic_keywords(*fixed);
    }

    decls := decls_in;
    is_incomplete := false;

    if fixed.count + decls.count > MAX_COMPLETION_ITEMS {
        is_incomplete = true;
        prefix := completion_prefix(request);

        // Prefix matches first, then fuzzy (subsequence) matches; stop at the cap.
        matching: [..]*Declaration;
        for decls if matches_prefix(it.name, prefix) array_add(*matching, it);
        for decls if !matches_prefix(it.name, prefix) && matches_fuzzy(it.name, prefix) array_add(*matching, it);

        kept: [..]LSP_Completion_Item;
        for fixed if matches_prefix(it.label, prefix) || matches_fuzzy(it.label, prefix) array_add(*kept, it);
        fixed = kept;

        room := max(MAX_COMPLETION_ITEMS - fixed.count, 0);
        if matching.count > room matching.count = room;
        decls = matching;
    }

    array_add(*completions, ..fixed);

    ast_print_to_string :: (node: *Node) -> string {
        builder: String_Builder;
        ast_print(*builder, node); // @Memory @TODO: we need to free this afterwards!!
        return builder_to_string(*builder);
    }

    for decl: decls {
        if !decl.expression && !decl.type_inst continue;

        preview_node: *Node;
        if decl.expression {
            preview_node = decl.expression;
        } else {
            preview_node = decl.type_inst;
        }

        item: LSP_Completion_Item;
        item.label = decl.name;
        item.data.file = decl.location.file;
        item.data.line = decl.location.l0;
        item.data.column = decl.location.c0;
        item.insertText = decl.name;
        item.insertTextFormat=xx LSP_Completion_Item.Insert_Text_Format.SNIPPET;
        item.labelDetails.description = "---";

        if preview_node.kind == {
            case .PROCEDURE;
                item.kind = xx LSP_Completion_Item.Kind.Function;
                procedure := cast(*Procedure) preview_node;
                item.deprecated = procedure.deprecated_note.count > 0;

                if server.user_options.auto_insert_parentheses {
                    item.insertText = sprint("%($0)", decl.name);
                } else {
                    item.insertText = decl.name;
                }

                item.labelDetails.description = ast_print_to_string(preview_node);

            case .STRUCT;
                item.kind = xx LSP_Completion_Item.Kind.Struct;
                item.labelDetails.description = "struct";

            case .ENUM;
                item.kind = xx LSP_Completion_Item.Kind.Enum;
                item.labelDetails.description = "enum";

            case;
                item.kind = xx LSP_Completion_Item.Kind.Variable;
                item.labelDetails.description = ast_print_to_string(preview_node);
        }

        array_add(*completions, item);
    }

    if is_incomplete {
        lsp_respond(request.id, LSP_Completion_List.{isIncomplete = true, items = completions});
    } else {
        lsp_respond(request.id, completions);
    }
}

LSP_Completion_List :: struct {
    isIncomplete: bool;
    items: []LSP_Completion_Item;
}

// The identifier characters right before the cursor.
completion_prefix :: (request: LSP_Request_Message_Completion) -> string {
    file := get_file(normalize_path(request.params.textDocument.uri,, temp));
    if !file return "";
    cursor := lsp_location_to_node_location(request.params.position, file.path);
    line := get_line_text(file.content, file.line_starts, cursor.l0);
    end := min(cursor.c0, line.count);
    start := end;
    while start > 0 {
        c := line[start - 1];
        if !((c >= #char "a" && c <= #char "z") || (c >= #char "A" && c <= #char "Z") || (c >= #char "0" && c <= #char "9") || c == #char "_") break;
        start -= 1;
    }
    return slice(line, start, end - start);
}

lower :: inline (c: u8) -> u8 { return ifx c >= #char "A" && c <= #char "Z" then c + 32 else c; }

matches_prefix :: (name: string, prefix: string) -> bool {
    if prefix.count > name.count return false;
    for 0..prefix.count-1 if lower(name[it]) != lower(prefix[it]) return false;
    return true;
}

// Every character of `pattern` appears in `name`, in order (case-insensitive).
matches_fuzzy :: (name: string, pattern: string) -> bool {
    i := 0;
    for 0..name.count-1 {
        if i == pattern.count break;
        if lower(name[it]) == lower(pattern[i]) i += 1;
    }
    return i == pattern.count;
}

LSP_Request_Message_Completion_Resolve :: struct {
    using request: LSP_Request_Message;
    params: LSP_Completion_Item;
}

// Fill in the signature (detail) and doc comment (documentation) of a completion item.
handle_completion_resolve :: (request: LSP_Request_Message_Completion_Resolve) {
    push_allocator(temp);

    item := request.params;
    target := find_declaration_at(item.data.file, item.data.line, item.data.column, ifx item.data.name then item.data.name else item.label);
    if target {
        item.detail = hover_code(target);
        item.documentation = doc_comment_for(target);
    }

    lsp_respond(request.id, item);
}

