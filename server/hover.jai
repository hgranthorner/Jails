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

    cursor := resolve_at_position(file, request.params.position);

    target: *Node;
    range_node: *Node;
    range_location: Node.Location;

    if cursor.ident && cursor.targets.count > 0 {
        target = cursor.targets[0];
        range_location = cursor.ident.location;
    } else if cursor.cursor_node && cursor.cursor_node.kind == .DECLARATION {
        // Hovering the name of a declaration itself.
        decl := cast(*Declaration) cursor.cursor_node;
        name_location := declaration_name_location(decl);
        if contains(name_location, lsp_location_to_node_location(request.params.position, file.path)) {
            target = decl;
            range_location = name_location;
        }
    }

    if !target {
        lsp_respond(request.id, null);
        return;
    }

    builder: String_Builder;
    append(*builder, "```jai\n");
    append(*builder, hover_code(target));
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

#scope_file

declaration_name_location :: (decl: *Declaration) -> Node.Location {
    location := decl.location;
    location.l1 = location.l0;
    location.c1 = location.c0 + decl.name.count;
    return location;
}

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

    // `x := expr`: show the inferred type.
    if !decl.type_inst && !decl.const && expression {
        type := get_node_type(decl);
        if type {
            type_name := type_to_string(type);
            if type_name.count > 0 return tprint("%: %", decl.name, type_name);
        }
    }

    text := trim_code(location_source_text(decl.location));
    if text.count > 0 return text;

    builder: String_Builder;
    ast_print(*builder, decl);
    return builder_to_string(*builder);
}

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

    if type.kind == .STRUCT || type.kind == .ENUM || type.kind == .UNION {
        if type.parent && type.parent.kind == .DECLARATION return (cast(*Declaration) type.parent).name;
        return "";
    }

    builder: String_Builder;
    ast_print(*builder, type);
    result := builder_to_string(*builder);

    // ast_print falls back to the node kind name for things it can't print.
    if result == tprint("%", type.kind) return "";
    return result;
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
            return comment_text(comment);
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
    if trim(slice(line_before_comment, 0, min(first_comment.c0, line_before_comment.count))).count > 0 return "";

    builder: String_Builder;
    for first..index {
        if it > first append(*builder, "\n");
        append(*builder, comment_text(file.comments[it]));
    }
    return builder_to_string(*builder);
}

// Line comments include their newline, so they "end" at column 0 of the next line.
comment_end_line :: (comment: Comment_Token) -> int {
    if comment.l1 > comment.l0 && comment.c1 == 0 return comment.l1 - 1;
    return comment.l1;
}

comment_text :: (comment: Comment_Token) -> string {
    location: Node.Location;
    location.file = comment.file;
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
