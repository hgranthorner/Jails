// textDocument/references and helpers shared with highlight/rename.

LSP_Request_Message_References :: struct {
    using request: LSP_Request_Message;
    params: struct {
        textDocument: LSP_Text_Document_Identifier;
        position: LSP_Position;
        reference_context: struct {
            includeDeclaration: bool;
        }; @JsonName(context)
    };
}

Reference :: struct {
    location: Node.Location;
    is_declaration: bool;
    is_write: bool; // Declaration or left side of an assignment.
    ident: *Identifier; // The referencing identifier (null for the declaration itself).
}

handle_references :: (request: LSP_Request_Message_References) {
    push_allocator(temp);

    file_path := normalize_path(request.params.textDocument.uri);
    file := get_file(file_path);
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    target := resolve_symbol_at(file, request.params.position);
    if !target || target.kind != .DECLARATION {
        lsp_respond(request.id, null);
        return;
    }

    references := find_references(cast(*Declaration) target, reference_search_files(target));

    locations: [..]LSP_Location;
    for references {
        if it.is_declaration && !request.params.reference_context.includeDeclaration continue;
        array_add(*locations, node_location_to_lsp_location(it.location));
    }

    lsp_respond(request.id, locations);
}

// Files that may reference `target`: just its own file for locals, otherwise every project
// file (plus local modules). We don't scan the standard library.
reference_search_files :: (target: *Node) -> []*Program_File {
    files: [..]*Program_File;

    target_file := get_file(target.location.file);
    if target_file array_add(*files, target_file);

    if is_local_declaration(target) return files;

    for file: server.files {
        if file == target_file continue;
        if !is_project_file(file.path) continue;
        array_add(*files, file);
    }

    return files;
}

is_project_file :: (path: string) -> bool {
    return begins_with(path, server.project_root);
}

// Declared inside a procedure (local variable or parameter).
is_local_declaration :: (node: *Node) -> bool {
    current := node.parent;
    depth := 0;
    while current && depth < 512 {
        if current.kind == .PROCEDURE return true;
        current = current.parent;
        depth += 1;
    }
    return false;
}

// All references to `decl` in `files`, the declaration itself first. Sorted by position per file.
find_references :: (decl: *Declaration, files: []*Program_File) -> []Reference {
    references: [..]Reference;

    if is_in(decl.location.file, files) {
        array_add(*references, .{ location = declaration_name_location(decl), is_declaration = true, is_write = true });
    }

    for file: files {
        for node: file.nodes {
            if node.kind != .IDENTIFIER continue;

            ident := cast(*Identifier) node;
            if ident.name != decl.name continue; // Cheap filter before resolving.

            targets := resolve_identifier(ident);
            for targets {
                if !same_declaration(it, decl) continue;
                add_unique(*references, .{ location = ident.location, is_write = is_assignment_target(ident), ident = ident });
                break;
            }
        }
    }

    return references;
}

// Some declarations are synthesized on every lookup (e.g. enum members written without a
// value), so compare by identity first and then by name + position.
same_declaration :: (a: *Node, b: *Node) -> bool {
    if a == b return true;
    if !a || !b || a.kind != .DECLARATION || b.kind != .DECLARATION return false;
    return (cast(*Declaration) a).name == (cast(*Declaration) b).name
        && a.location.file == b.location.file
        && a.location.l0 == b.location.l0
        && a.location.c0 == b.location.c0;
}

LSP_Request_Message_Document_Highlight :: struct {
    using request: LSP_Request_Message;
    params: LSP_Text_Document_Position;
}

LSP_Document_Highlight :: struct {
    range: LSP_Range;
    kind: s32; // 1 = Text, 2 = Read, 3 = Write
}

handle_document_highlight :: (request: LSP_Request_Message_Document_Highlight) {
    push_allocator(temp);

    file_path := normalize_path(request.params.textDocument.uri);
    file := get_file(file_path);
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    target := resolve_symbol_at(file, request.params.position);
    if !target || target.kind != .DECLARATION {
        lsp_respond(request.id, null);
        return;
    }

    files: [1]*Program_File;
    files[0] = file;
    references := find_references(cast(*Declaration) target, files);

    highlights := NewArray(references.count, LSP_Document_Highlight);
    for references {
        highlights[it_index].range = lsp_range_from_node(it.location.file, it.location.l0, it.location.c0, it.location.l1, it.location.c1);
        highlights[it_index].kind = xx ifx it.is_write then 3 else 2;
    }

    lsp_respond(request.id, highlights);
}

// `x = ...`, `x += ...`, `a.b.x = ...`.
is_assignment_target :: (ident: *Identifier) -> bool {
    node: *Node = ident;

    // Climb out of member accesses where we're the accessed member: `a.b.x`.
    while node.parent && node.parent.kind == .BINARY_OPERATION {
        op := cast(*Binary_Operation) node.parent;
        if op.operation != .DOT || op.right != node break;
        node = op;
    }

    if !node.parent || node.parent.kind != .BINARY_OPERATION return false;
    op := cast(*Binary_Operation) node.parent;
    return op.left == node && is_assignment_operator(op.operation);
}

// Not using jai_parser's convert_operator_to_level: its empty `case`s don't fall through, so it
// only reports one of the assignment operators.
is_assignment_operator :: (operation: _Operator) -> bool {
    if operation == {
        case .ASSIGN;                          return true;
        case .BITWISE_AND_ASSIGNMENT;          return true;
        case .BITWISE_XOR_ASSIGNMENT;          return true;
        case .PIPE_EQUAL;                      return true;
        case .PLUS_EQUAL;                      return true;
        case .MINUS_EQUAL;                     return true;
        case .MOD_EQUAL;                       return true;
        case .DIV_EQUAL;                       return true;
        case .TIMES_EQUAL;                     return true;
        case .LOGICAL_AND_ASSIGNMENT;          return true;
        case .LOGICAL_OR_ASSIGNMENT;           return true;
        case .LEFT_SHIFT_ASSIGNMENT;           return true;
        case .RIGHT_SHIFT_ASSIGNMENT;          return true;
        case .UNSIGNED_RIGHT_SHIFT_ASSIGNMENT; return true;
        case .UNSIGNED_LEFT_SHIFT_ASSIGNMENT;  return true;
        case .ARRAY_SUBSCRIPT_ASSIGNMENT;      return true;
    }
    return false;
}

#scope_file

add_unique :: (references: *[..]Reference, reference: Reference) {
    for references.* {
        if it.location.file == reference.location.file && it.location.l0 == reference.location.l0 && it.location.c0 == reference.location.c0 return;
    }
    array_add(references, reference);
}

is_in :: (path: string, files: []*Program_File) -> bool {
    for files if it.path == path return true;
    return false;
}
