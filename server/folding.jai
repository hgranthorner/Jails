// textDocument/foldingRange: code blocks, comment runs and import runs. Lines only, so no
// column conversion is needed.

LSP_Request_Message_Folding_Range :: struct {
    using request: LSP_Request_Message;
    params: struct {
        textDocument: LSP_Text_Document_Identifier;
    };
}

handle_folding_range :: (request: LSP_Request_Message_Folding_Range) {
    push_allocator(temp);

    file := get_file(normalize_path(request.params.textDocument.uri));
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    ranges: [..]Fold;

    // Blocks: fold from the opening line to the line before the closing brace.
    for node: file.nodes {
        if node.kind != .BLOCK continue;
        add_fold(*ranges, node.location.l0, node.location.l1 - 1);
    }

    // Comments: multi-line block comments, and runs of consecutive line comments.
    run_start := -1;
    run_end := -1;
    for comment: file.comments {
        start := comment.l0;
        end := comment_end_line(comment);

        if comment.multiline {
            add_fold(*ranges, start, end, "comment");
            continue;
        }

        if run_start >= 0 && start == run_end + 1 && own_line(file, comment) {
            run_end = end;
            continue;
        }

        add_fold(*ranges, run_start, run_end, "comment");
        if own_line(file, comment) {
            run_start = start;
            run_end = end;
        } else {
            run_start = -1;
        }
    }
    add_fold(*ranges, run_start, run_end, "comment");

    // Consecutive top-level #import / #load lines.
    import_lines: [..]int;
    for member: file.global_block.members {
        if is_import(member) array_add(*import_lines, member.location.l0);
    }
    quick_sort(import_lines, (a: int, b: int) -> int { return a - b; });

    run_start = -1;
    for line: import_lines {
        if run_start >= 0 && line == run_end + 1 {
            run_end = line;
            continue;
        }
        add_fold(*ranges, run_start, run_end, "imports");
        run_start = line;
        run_end = line;
    }
    add_fold(*ranges, run_start, run_end, "imports");

    result := NewArray(ranges.count, JSON_Value);
    for ranges {
        object := New(JSON_Object);
        value: JSON_Value;
        json_set(*value, it.start);
        json_set(object, "startLine", value);
        json_set(*value, it.end);
        json_set(object, "endLine", value);
        if it.kind.count > 0 {
            json_set(*value, it.kind);
            json_set(object, "kind", value);
        }
        result[it_index] = json_value(object);
    }

    lsp_respond(request.id, result);
}

#scope_file

Fold :: struct {
    start: int;
    end: int;
    kind: string;
}

add_fold :: (ranges: *[..]Fold, start: int, end: int, kind := "") {
    if start < 0 || end <= start return;
    for ranges.* if it.start == start return; // Clients use one range per start line.
    array_add(ranges, .{start, end, kind});
}

own_line :: (file: *Program_File, comment: Comment_Token) -> bool {
    line := get_line_text(file.content, file.line_starts, comment.l0);
    return trim(slice(line, 0, min(cast(int) comment.c0, line.count))).count == 0;
}

is_import :: (node: *Node) -> bool {
    if node.kind == .DIRECTIVE_IMPORT || node.kind == .DIRECTIVE_LOAD return true;
    if node.kind == .DECLARATION {
        decl := cast(*Declaration) node;
        return decl.expression && decl.expression.kind == .DIRECTIVE_IMPORT;
    }
    return false;
}
