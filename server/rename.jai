// textDocument/prepareRename and textDocument/rename.

LSP_Request_Message_Prepare_Rename :: struct {
    using request: LSP_Request_Message;
    params: LSP_Text_Document_Position;
}

LSP_Request_Message_Rename :: struct {
    using request: LSP_Request_Message;
    params: struct {
        textDocument: LSP_Text_Document_Identifier;
        position: LSP_Position;
        newName: string;
    };
}

LSP_Prepare_Rename_Result :: struct {
    range: LSP_Range;
    placeholder: string;
}

handle_prepare_rename :: (request: LSP_Request_Message_Prepare_Rename) {
    push_allocator(temp);

    file, target, name_location, error := get_rename_target(request.params.textDocument.uri, request.params.position);
    if error {
        lsp_respond_error(request.id, .REQUEST_FAILED, error);
        return;
    }

    if !target {
        lsp_respond(request.id, null);
        return;
    }

    result: LSP_Prepare_Rename_Result;
    result.range = lsp_range_from_node(name_location.file, name_location.l0, name_location.c0, name_location.l1, name_location.c1);
    result.placeholder = (cast(*Declaration) target).name;
    lsp_respond(request.id, result);
}

handle_rename :: (request: LSP_Request_Message_Rename) {
    push_allocator(temp);

    new_name := request.params.newName;
    if !is_valid_identifier(new_name) {
        lsp_respond_error(request.id, .INVALID_PARAMS, tprint("'%' is not a valid identifier", new_name));
        return;
    }

    file, target, name_location, error := get_rename_target(request.params.textDocument.uri, request.params.position);
    if error {
        lsp_respond_error(request.id, .REQUEST_FAILED, error);
        return;
    }

    if !target {
        lsp_respond(request.id, null);
        return;
    }

    references := find_references(cast(*Declaration) target, reference_search_files(target));

    // Group edits by file.
    Edits :: struct {
        path: string;
        edits: [..]LSP_Text_Edit;
    }
    by_file: [..]Edits;

    for reference: references {
        path := reference.location.file;
        if !is_project_file(path) {
            lsp_respond_error(request.id, .REQUEST_FAILED, tprint("Can't rename: '%' is used outside the project (%)", (cast(*Declaration) target).name, path));
            return;
        }

        group: *Edits;
        for * by_file if it.path == path { group = it; break; }
        if !group {
            group = array_add(*by_file);
            group.path = path;
        }

        array_add(*group.edits, .{
            range = lsp_range_from_node(path, reference.location.l0, reference.location.c0, reference.location.l1, reference.location.c1),
            newText = new_name,
        });
    }

    workspace_edit: LSP_Workspace_Edit;
    workspace_edit.documentChanges = NewArray(by_file.count, LSP_Text_Document_Edit);
    for by_file {
        workspace_edit.documentChanges[it_index].textDocument.uri = path_to_lsp_path(it.path);
        workspace_edit.documentChanges[it_index].edits = it.edits;
    }

    lsp_respond(request.id, workspace_edit);
}

#scope_file

// Returns the declaration to rename, or an error message if renaming isn't allowed.
get_rename_target :: (uri: string, position: LSP_Position) -> file: *Program_File, target: *Node, name_location: Node.Location, error: string {
    file := get_file(normalize_path(uri));
    if !file return null, null, .{}, "";

    target, name_location := resolve_symbol_at(file, position);
    if !target || target.kind != .DECLARATION return file, null, .{}, "";

    if !is_project_file(target.location.file) {
        return file, null, .{}, tprint("Can't rename '%': it's declared outside the project", (cast(*Declaration) target).name);
    }

    return file, target, name_location, "";
}

JAI_KEYWORDS :: string.[
    "if", "ifx", "then", "else", "case", "for", "while", "break", "continue", "return",
    "defer", "using", "cast", "xx", "inline", "no_inline", "struct", "union", "enum",
    "enum_flags", "null", "true", "false", "remove", "push_context", "operator",
    "interface", "size_of", "type_of", "type_info", "initializer_of", "context", "it",
    "it_index",
];

is_valid_identifier :: (name: string) -> bool {
    if name.count == 0 return false;

    for cast([]u8) name {
        is_letter := (it >= #char "a" && it <= #char "z") || (it >= #char "A" && it <= #char "Z") || it == #char "_" || it >= 0x80;
        is_digit := it >= #char "0" && it <= #char "9";
        if it_index == 0 && !is_letter return false;
        if !is_letter && !is_digit return false;
    }

    for JAI_KEYWORDS if it == name return false;
    return true;
}
