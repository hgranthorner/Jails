// textDocument/typeDefinition: jump from a value to the declaration of its type.

handle_type_definition :: (request: LSP_Request_Message_Definition) {
    push_allocator(temp);

    file := get_file(normalize_path(request.params.textDocument.uri));
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    target := resolve_symbol_at(file, request.params.position);
    type_decl := type_declaration_of(target);
    if !type_decl {
        lsp_respond(request.id, null);
        return;
    }

    locations: [1]LSP_Location;
    locations[0] = node_location_to_lsp_location(type_decl.location);
    lsp_respond(request.id, locations);
}

// The struct/enum/union declaration for the type of `target` (unwrapping pointers and arrays),
// or null for builtin/unresolved types.
type_declaration_of :: (target: *Node) -> *Declaration {
    if !target return null;

    if target.kind == .DECLARATION && declares_type(cast(*Declaration) target) return xx target;

    node := get_node_type(target);

    for 0..31 {
        if !node return null;

        if node.kind == {
            case .STRUCT; #through;
            case .ENUM; #through;
            case .UNION;
                if node.parent && node.parent.kind == .DECLARATION return xx node.parent;
                return null;

            case .UNARY_OPERATION;
                unwrapped := unwrap_pointer(cast(*Unary_Operation) node);
                if unwrapped == node return null;
                node = unwrapped;

            case .ARRAY_TYPE;
                node = (cast(*Array_Type) node).element_type;

            case .IDENTIFIER;
                decls := get_identifier_decls(cast(*Identifier) node);
                if decls.count == 0 return null;
                if declares_type(decls[0]) return decls[0];
                node = get_node_type(decls[0]);

            case .DECLARATION;
                decl := cast(*Declaration) node;
                if declares_type(decl) return decl;
                node = get_node_type(decl);

            case;
                return null;
        }
    }

    return null;
}

#scope_file

declares_type :: (decl: *Declaration) -> bool {
    if !decl.expression return false;
    kind := decl.expression.kind;
    return kind == .STRUCT || kind == .ENUM || kind == .UNION;
}
