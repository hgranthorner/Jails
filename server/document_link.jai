// textDocument/documentLink: make `#import "Module"` and `#load "file.jai"` clickable.

LSP_Request_Message_Document_Link :: struct {
    using request: LSP_Request_Message;
    params: struct {
        textDocument: LSP_Text_Document_Identifier;
    };
}

LSP_Document_Link :: struct {
    range: LSP_Range;
    target: string;
}

handle_document_link :: (request: LSP_Request_Message_Document_Link) {
    push_allocator(temp);

    file := get_file(normalize_path(request.params.textDocument.uri));
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    directory := trim_right(path_strip_filename(file.path), "/");
    links: [..]LSP_Document_Link;

    for node: file.nodes {
        name: string;
        target: string;

        if node.kind == .DIRECTIVE_IMPORT {
            _import := cast(*Directive_Import) node;
            name = _import.module;
            target = get_module_import_path(_import, directory);
        } else if node.kind == .DIRECTIVE_LOAD {
            _load := cast(*Directive_Load) node;
            name = _load.file;
            target = normalize_path(join(directory, _load.file, separator="/"));
        } else {
            continue;
        }

        if name.count == 0 || target.count == 0 || !file_exists(target) continue;

        // The quoted name ends right before the directive's closing quote.
        location := node.location;
        start := location.c1 - name.count - 1;
        if start < 0 continue;

        array_add(*links, .{
            range = lsp_range_from_node(file.path, location.l1, start, location.l1, location.c1 - 1),
            target = path_to_lsp_path(target),
        });
    }

    lsp_respond(request.id, links);
}
