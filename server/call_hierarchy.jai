// textDocument/prepareCallHierarchy, callHierarchy/incomingCalls, callHierarchy/outgoingCalls.

LSP_Call_Hierarchy_Item :: struct {
    name: string;
    kind: s32 = 12; // SymbolKind.Function
    detail: string;
    uri: string;
    range: LSP_Range;
    selectionRange: LSP_Range;
    data: struct {
        file: string;
        line: s64;
        column: s64;
    };
}

LSP_Request_Message_Prepare_Call_Hierarchy :: struct {
    using request: LSP_Request_Message;
    params: LSP_Text_Document_Position;
}

LSP_Request_Message_Call_Hierarchy_Calls :: struct {
    using request: LSP_Request_Message;
    params: struct {
        item: LSP_Call_Hierarchy_Item;
    };
}

LSP_Call_Hierarchy_Incoming_Call :: struct {
    from: LSP_Call_Hierarchy_Item;
    fromRanges: []LSP_Range;
}

LSP_Call_Hierarchy_Outgoing_Call :: struct {
    to: LSP_Call_Hierarchy_Item;
    fromRanges: []LSP_Range;
}

handle_prepare_call_hierarchy :: (request: LSP_Request_Message_Prepare_Call_Hierarchy) {
    push_allocator(temp);

    file := get_file(normalize_path(request.params.textDocument.uri));
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    target := resolve_symbol_at(file, request.params.position);
    if !is_procedure_declaration(target) {
        lsp_respond(request.id, null);
        return;
    }

    items: [1]LSP_Call_Hierarchy_Item;
    items[0] = call_hierarchy_item(cast(*Declaration) target);
    lsp_respond(request.id, items);
}

handle_incoming_calls :: (request: LSP_Request_Message_Call_Hierarchy_Calls) {
    push_allocator(temp);

    decl := item_declaration(request.params.item);
    if !decl {
        lsp_respond(request.id, null);
        return;
    }

    Group :: struct {
        caller: *Declaration;
        ranges: [..]LSP_Range;
    }
    groups: [..]Group;

    for reference: find_references(decl, reference_search_files(decl)) {
        ident := reference.ident;
        if !ident || !is_call_of(ident) continue;

        caller := enclosing_procedure_declaration(ident);
        if !caller continue; // e.g. a call inside #run at file scope

        group: *Group;
        for * groups if it.caller == caller { group = it; break; }
        if !group {
            group = array_add(*groups);
            group.caller = caller;
        }
        array_add(*group.ranges, node_range(ident));
    }

    calls := NewArray(groups.count, LSP_Call_Hierarchy_Incoming_Call);
    for groups {
        calls[it_index].from = call_hierarchy_item(it.caller);
        calls[it_index].fromRanges = it.ranges;
    }
    lsp_respond(request.id, calls);
}

handle_outgoing_calls :: (request: LSP_Request_Message_Call_Hierarchy_Calls) {
    push_allocator(temp);

    decl := item_declaration(request.params.item);
    if !decl {
        lsp_respond(request.id, null);
        return;
    }

    file := get_file(decl.location.file);
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    Group :: struct {
        callee: *Declaration;
        ranges: [..]LSP_Range;
    }
    groups: [..]Group;

    for node: file.nodes {
        if node.kind != .PROCEDURE_CALL continue;
        call := cast(*Procedure_Call) node;
        if !call.procedure || call.procedure.kind != .IDENTIFIER continue;

        // Only calls whose nearest enclosing procedure is this one (not nested procedures).
        if enclosing_procedure_declaration(call) != decl continue;

        ident := cast(*Identifier) call.procedure;
        targets := resolve_identifier(ident);
        if targets.count == 0 || !is_procedure_declaration(targets[0]) continue;
        callee := cast(*Declaration) targets[0];

        group: *Group;
        for * groups if same_declaration(it.callee, callee) { group = it; break; }
        if !group {
            group = array_add(*groups);
            group.callee = callee;
        }
        array_add(*group.ranges, node_range(ident));
    }

    calls := NewArray(groups.count, LSP_Call_Hierarchy_Outgoing_Call);
    for groups {
        calls[it_index].to = call_hierarchy_item(it.callee);
        calls[it_index].fromRanges = it.ranges;
    }
    lsp_respond(request.id, calls);
}

#scope_file

is_procedure_declaration :: (node: *Node) -> bool {
    if !node || node.kind != .DECLARATION return false;
    decl := cast(*Declaration) node;
    return decl.expression && decl.expression.kind == .PROCEDURE;
}

is_call_of :: (ident: *Identifier) -> bool {
    if !ident.parent || ident.parent.kind != .PROCEDURE_CALL return false;
    return (cast(*Procedure_Call) ident.parent).procedure == ident;
}

enclosing_procedure_declaration :: (node: *Node) -> *Declaration {
    current := node.parent;
    depth := 0;
    while current && depth < 512 {
        if current.kind == .PROCEDURE {
            if current.parent && current.parent.kind == .DECLARATION return cast(*Declaration) current.parent;
            return null;
        }
        current = current.parent;
        depth += 1;
    }
    return null;
}

node_range :: (node: *Node) -> LSP_Range {
    l := node.location;
    return lsp_range_from_node(l.file, l.l0, l.c0, l.l1, l.c1);
}

call_hierarchy_item :: (decl: *Declaration) -> LSP_Call_Hierarchy_Item {
    name := declaration_name_location(decl);

    item: LSP_Call_Hierarchy_Item;
    item.name = decl.name;
    item.detail = hover_code(decl);
    item.uri = path_to_lsp_path(decl.location.file);
    item.range = node_range(decl);
    item.selectionRange = lsp_range_from_node(name.file, name.l0, name.c0, name.l1, name.c1);
    item.data.file = decl.location.file;
    item.data.line = decl.location.l0;
    item.data.column = decl.location.c0;
    return item;
}

item_declaration :: (item: LSP_Call_Hierarchy_Item) -> *Declaration {
    node := find_declaration_at(item.data.file, item.data.line, item.data.column, item.name);
    if !is_procedure_declaration(node) return null;
    return cast(*Declaration) node;
}
