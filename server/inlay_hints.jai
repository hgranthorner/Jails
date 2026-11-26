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

    lsp_respond(request.id, hints);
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
