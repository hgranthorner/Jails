// textDocument/inlayHint: inferred types after `name := expr` declarations.

LSP_Request_Message_Inlay_Hint :: struct {
    using request: LSP_Request_Message;
    params: struct {
        textDocument: LSP_Text_Document_Identifier;
        range: LSP_Range;
    };
}

LSP_Inlay_Hint :: struct {
    position: LSP_Position;
    label: string;
    kind: s32 = 1; // 1 = Type, 2 = Parameter
    paddingLeft := false;
    paddingRight := false;
}

handle_inlay_hint :: (request: LSP_Request_Message_Inlay_Hint) {
    push_allocator(temp);

    file := get_file(normalize_path(request.params.textDocument.uri));
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    first_line := cast(int) request.params.range.start.line;
    last_line := cast(int) request.params.range.end.line;

    hints: [..]LSP_Inlay_Hint;

    for node: file.nodes {
        if node.kind != .DECLARATION continue;
        if node.location.l0 < first_line || node.location.l0 > last_line continue;

        decl := cast(*Declaration) node;
        if decl.type_inst || decl.const || !decl.expression continue;
        if type_is_obvious(decl.expression) continue;

        label := inferred_type_name(decl);
        if label.count == 0 continue;

        name := declaration_name_location(decl);
        hint: LSP_Inlay_Hint;
        hint.position = lsp_position_from_node(file.path, name.l1, name.c1);
        hint.label = tprint(": %", label);
        array_add(*hints, hint);
    }

    if server.user_options.inlay_hints_parameter_names {
        add_parameter_name_hints(file, first_line, last_line, *hints);
    }

    lsp_respond(request.id, hints);
}

// `make_player("bob", 50)` -> `make_player(name: "bob", health: 50)` for literal arguments.
add_parameter_name_hints :: (file: *Program_File, first_line: int, last_line: int, hints: *[..]LSP_Inlay_Hint) {
    for node: file.nodes {
        if node.kind != .PROCEDURE_CALL continue;
        if node.location.l0 > last_line || node.location.l1 < first_line continue;

        call := cast(*Procedure_Call) node;
        if !call.procedure || call.procedure.kind != .IDENTIFIER || call.arguments.count == 0 continue;

        targets := resolve_identifier(cast(*Identifier) call.procedure);
        if targets.count != 1 || targets[0].kind != .DECLARATION continue; // Skip ambiguous overloads.
        decl := cast(*Declaration) targets[0];
        if !decl.expression || decl.expression.kind != .PROCEDURE continue;
        procedure := cast(*Procedure) decl.expression;

        for arg, index: call.arguments {
            if index >= procedure.arguments.count break;
            if arg.kind != .LITERAL continue; // Named (`x = 1`) and non-literal arguments speak for themselves.
            if arg.location.l0 < first_line || arg.location.l0 > last_line continue;

            parameter := unwrap_polymorphic_constant(procedure.arguments[index]);
            if !parameter || parameter.kind != .DECLARATION continue;
            name := (cast(*Declaration) parameter).name;
            if !name continue;

            hint: LSP_Inlay_Hint;
            hint.position = lsp_position_from_node(file.path, arg.location.l0, arg.location.c0);
            hint.label = tprint("%:", name);
            hint.kind = 2;
            hint.paddingRight = true;
            array_add(hints, hint);
        }
    }
}

#scope_file

// `x := Foo.{...}` and `x := cast(Foo) y` already spell out the type.
type_is_obvious :: (expression: *Node) -> bool {
    if expression.kind == .LITERAL {
        literal := cast(*Literal) expression;
        return literal.value_type == .STRUCT && literal.struct_literal_info.type != null;
    }
    return expression.kind == .CAST;
}
