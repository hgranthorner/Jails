// textDocument/selectionRange: expand selection outward through enclosing AST nodes.

LSP_Request_Message_Selection_Range :: struct {
    using request: LSP_Request_Message;
    params: struct {
        textDocument: LSP_Text_Document_Identifier;
        positions: []LSP_Position;
    };
}

handle_selection_range :: (request: LSP_Request_Message_Selection_Range) {
    push_allocator(temp);

    file := get_file(normalize_path(request.params.textDocument.uri));
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    // Built as generic JSON so the outermost range has no `parent` key (instead of null).
    results := NewArray(request.params.positions.count, JSON_Value);

    for position: request.params.positions {
        cursor := lsp_location_to_node_location(position, file.path);

        // Innermost first, each strictly containing the previous one.
        chain: [..]Node.Location;
        node := get_node_by_location(file, cursor);
        depth := 0;
        while node && depth < 256 {
            location := node.location;
            if location.file == file.path && contains(location, cursor) {
                if chain.count == 0 {
                    array_add(*chain, location);
                } else {
                    last := chain[chain.count - 1];
                    if contains(location, last) && !same_range(location, last) array_add(*chain, location);
                }
            }
            node = node.parent;
            depth += 1;
        }

        // Whole document as the last step.
        if file.line_starts.count > 0 {
            whole: Node.Location;
            whole.file = file.path;
            whole.l1 = file.line_starts.count - 1;
            whole.c1 = file.content.count - file.line_starts[whole.l1];
            if chain.count == 0 || !same_range(chain[chain.count - 1], whole) array_add(*chain, whole);
        }

        // Fold the chain into nested objects, outermost first.
        current: JSON_Value;
        has_current := false;
        for < chain {
            object := New(JSON_Object);
            json_set(object, "range", range_to_json(lsp_range_from_node(it.file, it.l0, it.c0, it.l1, it.c1)));
            if has_current json_set(object, "parent", current);
            current = json_value(object);
            has_current = true;
        }

        results[it_index] = current;
    }

    lsp_respond(request.id, results);
}

#scope_file

same_range :: (a: Node.Location, b: Node.Location) -> bool {
    return a.l0 == b.l0 && a.c0 == b.c0 && a.l1 == b.l1 && a.c1 == b.c1;
}

range_to_json :: (range: LSP_Range) -> JSON_Value {
    position_to_json :: (position: LSP_Position) -> JSON_Value {
        object := New(JSON_Object);
        value: JSON_Value;
        json_set(*value, cast(int) position.line);
        json_set(object, "line", value);
        json_set(*value, cast(int) position.character);
        json_set(object, "character", value);
        return json_value(object);
    }

    object := New(JSON_Object);
    json_set(object, "start", position_to_json(range.start));
    json_set(object, "end", position_to_json(range.end));
    return json_value(object);
}
