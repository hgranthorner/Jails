// textDocument/codeAction: quick fixes for compiler diagnostics.
//
// "Undeclared identifier 'X'." -> `#import "Module";` for each module that exports X.

LSP_Request_Message_Code_Action :: struct {
    using request: LSP_Request_Message;
    params: struct {
        textDocument: LSP_Text_Document_Identifier;
        range: LSP_Range;
        action_context: struct {
            diagnostics: []LSP_Diagnostic;
        }; @JsonName(context)
    };
}

LSP_Code_Action :: struct {
    title: string;
    kind := "quickfix";
    diagnostics: []LSP_Diagnostic;
    isPreferred: bool;
    edit: LSP_Workspace_Edit;
}

MAX_IMPORT_SUGGESTIONS :: 5;

handle_code_action :: (request: LSP_Request_Message_Code_Action) {
    push_allocator(temp);

    file := get_file(normalize_path(request.params.textDocument.uri));
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    actions: [..]LSP_Code_Action;

    for diagnostic: request.params.action_context.diagnostics {
        name := undeclared_identifier_name(diagnostic.message);
        if !name continue;

        modules := modules_exporting(name);
        suggestions := 0;
        for module: modules {
            if is_imported(file, module) continue;
            if suggestions >= MAX_IMPORT_SUGGESTIONS break;
            suggestions += 1;

            diagnostics := NewArray(1, LSP_Diagnostic);
            diagnostics[0] = diagnostic;

            action: LSP_Code_Action;
            action.title = tprint("Add #import \"%\";", module);
            action.diagnostics = diagnostics;
            action.edit = import_edit(file, module);
            array_add(*actions, action);
        }

        if suggestions == 1 actions[actions.count - 1].isPreferred = true;
    }

    lsp_respond(request.id, actions);
}

// Forget the module index (e.g. after the config's local modules changed).
invalidate_module_index :: () {
    module_index_built = false;
}

#scope_file

undeclared_identifier_name :: (message: string) -> string {
    PREFIX :: "Undeclared identifier '";
    index := find_index_from_left(message, PREFIX);
    if index < 0 return "";
    rest := slice(message, index + PREFIX.count, message.count - index - PREFIX.count);
    end := find_index_from_left(rest, #char "'");
    if end <= 0 return "";
    return slice(rest, 0, end);
}

is_imported :: (file: *Program_File, module: string) -> bool {
    for file.imports if it.module == module return true;
    return false;
}

// Insert after the last top-level #import (or at the top of the file).
import_edit :: (file: *Program_File, module: string) -> LSP_Workspace_Edit {
    insert_line := 0;
    for member: file.global_block.members {
        is_import := member.kind == .DIRECTIVE_IMPORT;
        if member.kind == .DECLARATION {
            decl := cast(*Declaration) member;
            is_import = decl.expression && decl.expression.kind == .DIRECTIVE_IMPORT;
        }
        if is_import && member.location.file == file.path insert_line = max(insert_line, member.location.l1 + 1);
    }

    edits := NewArray(1, LSP_Text_Edit);
    edits[0].range.start.line = xx insert_line;
    edits[0].range.end.line = xx insert_line;
    edits[0].newText = tprint("#import \"%\";\n", module);

    changes := NewArray(1, LSP_Text_Document_Edit);
    changes[0].textDocument.uri = path_to_lsp_path(file.path);
    changes[0].edits = edits;

    edit: LSP_Workspace_Edit;
    edit.documentChanges = changes;
    return edit;
}

// --- Index of exported top-level names per module (built lazily, heap allocated) -----------

module_index_built := false;
module_index: Table(string, [..]string); // declaration name -> module names

modules_exporting :: (name: string) -> []string {
    if !module_index_built build_module_index();
    found, modules := table_find(*module_index, name);
    if !found return .[];
    return modules;
}

build_module_index :: () {
    push_allocator(context.default_allocator);

    for * modules, name: module_index {
        for modules.* free(it);
        array_free(modules.*);
        free(name);
    }
    deinit(*module_index);
    module_index = .{};

    roots: [..]string;
    defer array_free(roots);

    lock(*server.config_lock);
    for server.local_modules {
        path := ifx is_absolute_path(it) then copy_string(it) else join(server.project_root, it, separator="/");
        array_add(*roots, path);
    }
    unlock(*server.config_lock);
    array_add(*roots, join(server.args.jai_path, "modules", separator="/"));

    Scan :: struct {
        root: string;
    }

    for root: roots {
        is_dir, ok := is_directory(root);
        if !is_dir || !ok continue;
        scan := Scan.{root = normalize_path(root,, temp)};
        visit_files(root, true, *scan, (info: *File_Visit_Info, scan: *Scan) {
            if !ends_with(info.full_name, ".jai") return;

            relative := info.full_name;
            if begins_with(relative, scan.root) relative = slice(relative, scan.root.count + 1, relative.count - scan.root.count - 1);

            // First path component is the module: `Math/matrix.jai` -> Math, `Sort.jai` -> Sort.
            slash := find_index_from_left(relative, #char "/");
            module := ifx slash >= 0 then slice(relative, 0, slash) else path_strip_extension(relative);
            if module.count == 0 return;

            index_file(info.full_name, module);
        });
    }

    module_index_built = true;
}

index_file :: (path: string, module: string) {
    content, ok := read_entire_file(path, log_errors=false);
    if !ok return;
    defer free(content);

    exported := true;
    for line: split(content, "\n",, temp) {
        if begins_with(line, "#scope_file") || begins_with(line, "#scope_module") { exported = false; continue; }
        if begins_with(line, "#scope_export") { exported = true; continue; }
        if !exported || line.count == 0 continue;

        // `name :: ...` starting at column 0.
        first := line[0];
        if !((first >= #char "a" && first <= #char "z") || (first >= #char "A" && first <= #char "Z") || first == #char "_") continue;

        end := 1;
        while end < line.count {
            c := line[end];
            if !((c >= #char "a" && c <= #char "z") || (c >= #char "A" && c <= #char "Z") || (c >= #char "0" && c <= #char "9") || c == #char "_") break;
            end += 1;
        }

        rest := trim_left(slice(line, end, line.count - end));
        if !begins_with(rest, "::") continue;

        name := slice(line, 0, end);
        modules := table_find_pointer(*module_index, name);
        if !modules {
            empty: [..]string;
        modules = table_add(*module_index, copy_string(name), empty);
        }

        already := false;
        for modules.* if it == module { already = true; break; }
        if !already array_add(modules, copy_string(module));
    }
}
