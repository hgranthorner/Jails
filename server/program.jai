Module_Import :: struct {
    module: string;
    root: string;
    target: *Program_File;
    is_using: bool;
    node: *Node;
    active := true; // False inside a `#if` branch that can't be taken (e.g. `#if OS == .WINDOWS` on macOS).
}

Resolved_Load :: struct {
    resolved_path: string;
    target: *Program_File;
    node: *Node;
    active := true;
}

Program_File :: struct {
    path: string;
    imports: [..]Module_Import;
    loads: [..]Resolved_Load;
    nodes: [..]*Node;
    global_block: Block;
    declarations: Table(string, *Declaration);
    comments: [..]Comment_Token;
    content: string;          // Source text the AST was parsed from (lives in ast_pool).
    line_starts: [..]int;     // Byte offset of each line in `content` (lives in ast_pool).
    // resolved_identifiers: Table(*Identifier, []*Declaration);
    linked_files: []Linked_File; // @TODO: this is probably stupid name for this!

    ast_pool: Pool;
    analysis_pool: Pool;
}

Linked_File :: struct {
    from_import: bool;
    file: *Program_File;
}

resizable_array_identifier := Identifier.{
    name = "Resizable_Array",
};

empty_identifier := Identifier.{
    name = "",
};

s64_node := Identifier.{
    name = "s64",
};

void_star_node := Identifier.{
    name = "*void",
};

unknown_identifier_node := Identifier.{
    name = "---",
};

array_count_declaration := Declaration.{
    name = "count",
    type_inst = xx *s64_node
};

// deinit_file :: (using file: *Program_File) {
//     deinit(*declarations);
//     array_free(nodes);
//     array_free(loads);
//     array_free(imports);
//     array_free(comments);
//     global_block.members.data = null;
//     global_block.members.count = 0;
//     release(*file.ast_pool);
//     release(*file.analysis_pool);
// }

reset_file :: (using file: *Program_File) {
    table_reset(*declarations);
    array_reset(*nodes);
    array_reset(*loads);
    array_reset(*imports);
    array_reset(*comments);
    // Both live in ast_pool, which is released below; just forget them.
    content = "";
    empty_line_starts: [..]int;
    line_starts = empty_line_starts;
    global_block.members.data = null;
    global_block.members.count = 0;
    release(*file.ast_pool);
}

get_file :: (path: string) -> *Program_File {
    ok, file := table_find(*server.files, path);
    if !ok return null;
    return file;
}

search_for_file :: (name: string) -> *Program_File {
    final_file: *Program_File;

    for file, file_name: server.files {
        if contains(file_name, name) {
            final_file = file;
        }
    }

    return final_file;
}

normalize_path :: (path: string) -> string {
    normalized_path := decode_url(path);

    #if OS == .WINDOWS {
        normalized_path = replace(normalized_path, "file:///", "");
        path_overwrite_separators(normalized_path, #char "/");
    } else {
        normalized_path = replace(normalized_path, "file://", "");
    }

    parsed := parse_path(normalized_path, reduce=true);
    return path_to_string(parsed);
}

normalize_and_copy_path :: (path: string) -> string {
    if(path.count == 0) {
        return "";
    }

    str := normalize_path(path);
    return copy_string(str);
}

path_to_lsp_path :: (path: string) -> string {
    #if OS == .WINDOWS {
        return join("file:///", path);
    } else {
        return join("file://", path);
    }
}

pool_alloc :: (pool: *Pool) -> Allocator {
    return .{pool_allocator_proc, pool};
}

parse_file :: (input_path: string, force := false) {
    // Reset back to default allocator, we dont want to use pool from "parent" file...
    push_allocator(context.default_allocator);
    clear_global_decls_cache(); // It points into ASTs we may be about to release.

    path := normalize_path(input_path,, temp); // file.path keeps its own copy.

    ok, file := table_find(*server.files, path);
    if !force && ok {
        // log("Skipping % because it already exists", path);
        return;
    }

    // log("Parse file: %", path);

    memory_content, is_open := get_memory_file(path);
    content := cast(string) memory_content;
    content_from_file: bool;

    if !is_open {
        exists: bool;

        content, exists = read_entire_file(path, log_errors=false);
        if !exists {
            // log_error("File % does not exists!", path);
            return;
        }

        content_from_file = true;
    }

    if ok {
        reset_file(file); // clear old data
    } else {
        file = New(Program_File);
        file.path = copy_string(path);
        set_allocators(*file.ast_pool, context.default_allocator);
        set_allocators(*file.analysis_pool, context.default_allocator);
        table_add(*server.files, file.path, file);
    }

    path_without_filename := trim_right(path_strip_filename(file.path), "/");
    pending: [..]Pending_Parse;

    {
        _pool := pool_alloc(*file.ast_pool);

        push_allocator(_pool);

        parser: Parser(Node_Visit_Data);
        parser.user_data.allocator = _pool;
        parser.user_data.file = file;
        parser.user_data.path_without_filename = normalize_path(path_without_filename);
        parser.node_visit = node_visit;
        parser.lexer = *create_lexer(content, file.path);

        while !end(parser.lexer) {
            parse(*parser, null);
        }

        file.global_block.members = parser.user_data.global_members;
        file.comments = parser.lexer.comments;
        file.content = copy_string(content);
        file.line_starts = compute_line_starts(file.content);
        pending = parser.user_data.pending_parses;
    }

    // Now that the whole file is parsed, skip imports/loads in `#if` branches that can't be
    // taken on this platform, and parse the rest.
    for * file.imports if it.node && !is_statically_active(it.node) it.active = false;
    for * file.loads   if it.node && !is_statically_active(it.node) it.active = false;
    for pending {
        if !is_statically_active(it.node) continue;
        parse_file(it.path);
    }

    if content_from_file free(content);
    // log("Parsed: % (nodes: %, declarations: %, pointer: %)", path, file.nodes.count, file.declarations.count, file);

    array_add_if_unique(*server.files_to_be_analyzed, file);
    // Files that can see this one are re-analyzed too; analyze_files finds them all at once.
    array_add_if_unique(*server.files_changed, file);
}

resolve_file_graph :: () {
    for file: server.files {
        for *imp: file.imports {
            imp.target = ifx imp.active then get_file(imp.root) else null;
        }
        for *load: file.loads {
            load.target = ifx load.active then get_file(load.resolved_path) else null;
        }
    }
}

// name lookup cache for get_declarations (see there). Holds AST pointers, so it's cleared
// whenever files are re-parsed or re-analyzed.
global_decls_cache: Table(string, []*Declaration);

clear_global_decls_cache :: () {
    for value, key: global_decls_cache {
        array_free(value,, context.default_allocator);
        free(key,, context.default_allocator);
    }
    table_reset(*global_decls_cache);
    clear_expansion_iterators_cache();
    clear_scope_bound_declarations_cache();
    reset_call_type_cache();
}

analyze_files :: () {
    context_struct_dirty = true;
    clear_global_decls_cache();

    resolve_file_graph();
    graph := build_file_graph(,, temp);

    // Everything that can see a changed file has to be re-analyzed.
    if server.files_changed.count {
        for get_dependents(*graph, server.files_changed,, temp) array_add_if_unique(*server.files_to_be_analyzed, it);

        array_reset(*server.files_changed);
    }

    for file: server.files_to_be_analyzed {
        release(*file.analysis_pool);
    }

    preload_file: *Program_File;
    runtime_support_file: *Program_File;

    for file: server.files {
        if !runtime_support_file && contains(file.path, "Runtime_Support.jai") {
            runtime_support_file = file;
        }

        if !preload_file && contains(file.path, "Preload.jai") {
            preload_file = file;
        }
    }

    for file: server.files_to_be_analyzed {
        linked_files := get_file_links(*graph, file,, pool_alloc(*file.analysis_pool));

        if file != preload_file && preload_file {
            array_add(*linked_files, .{ file=preload_file, from_import=true });
        }

        if file != runtime_support_file && runtime_support_file {
            array_add(*linked_files, .{ file=runtime_support_file, from_import=true });
        }

        file.linked_files = linked_files;
    }

    array_reset(*server.files_to_be_analyzed);
}

// --- File graph -----------------------------------------------------------------------------
//
// Which files see which. `#load`s are followed everywhere; an `#import` is followed into the
// module's loads only, or further (its imports too) when it's a `using` import. Built once per
// analysis pass in temp; each starting file is walked once (reach_from, cached in the graph)
// instead of searching once per candidate file, which was quadratic in the number of files.

File_Graph :: struct {
    files: [..]*Program_File;           // server.files order (the order linked files start in).
    index: Table(*Program_File, s32);
    loaded_by: [][..]s32;               // Reverse #load edges.
    imported_by: [][..]Import_Edge;     // Reverse #import edges.
    reach_cache: Table(s32, []u8);      // reach_from results by root.
    by_path: [..]s32;                   // Files sorted by path (the order linked files end up in).
}

Import_Edge :: struct {
    from: s32;
    is_using: bool;
}

build_file_graph :: () -> File_Graph {
    graph: File_Graph;
    for server.files {
        table_add(*graph.index, it, cast(s32) graph.files.count);
        array_add(*graph.files, it);
    }

    graph.loaded_by = NewArray(graph.files.count, [..]s32);
    graph.imported_by = NewArray(graph.files.count, [..]Import_Edge);
    for file, from: graph.files {
        for file.loads {
            to := file_index(*graph, it.target);
            if to >= 0 array_add(*graph.loaded_by[to], cast(s32) from);
        }
        for file.imports {
            to := file_index(*graph, it.target);
            if to >= 0 array_add(*graph.imported_by[to], .{cast(s32) from, it.is_using});
        }
    }

    for graph.files array_add(*graph.by_path, cast(s32) it_index);
    quick_sort(graph.by_path, *graph, (a: s32, b: s32, graph: *File_Graph) -> int {
        return compare(graph.files[a].path, graph.files[b].path);
    });
    return graph;
}

file_index :: (graph: *File_Graph, file: *Program_File) -> s32 {
    if !file return -1;
    found := table_find_pointer(*graph.index, file);
    if !found return -1;
    return found.*;
}

// What the old per-candidate search found from `root`, in one walk, with its rules intact: a file
// is expanded only the first time it's reached (in the mode it was reached in), and it counts as
// from_import when root's first edge on the way was an #import.
// reached[i]: 0 = not reached, 1 = through one of root's #loads, 2 = through one of its #imports.
reach_from :: (graph: *File_Graph, root: s32) -> []u8 {
    cached := table_find_pointer(*graph.reach_cache, root);
    if cached return cached.*;

    walk :: (graph: *File_Graph, reached: []u8, file: *Program_File, loads_only: bool, kind: u8) {
        if !loads_only for file.imports {
            to := file_index(graph, it.target);
            if to < 0 || reached[to] continue;
            next := ifx kind then kind else cast(u8) 2;
            reached[to] = next;
            walk(graph, reached, it.target, !it.is_using, next);
        }
        for file.loads {
            to := file_index(graph, it.target);
            if to < 0 || reached[to] continue;
            next := ifx kind then kind else cast(u8) 1;
            reached[to] = next;
            walk(graph, reached, it.target, loads_only, next);
        }
    }

    reached := NewArray(graph.files.count, u8);
    walk(graph, reached, graph.files[root], false, 0);
    table_add(*graph.reach_cache, root, reached);
    return reached;
}

// Files linked to `file`: itself, then what it and the files that #load it can see, with the
// old search's from_import. Ordered for deterministic name lookup: the file itself, then loaded
// files, then imports, each by path.
get_file_links :: (graph: *File_Graph, file: *Program_File) -> [..]Linked_File {
    linked_files: [..]Linked_File;
    linked_files.allocator = context.allocator; // The file's analysis pool; the rest is scratch.
    push_allocator(temp);

    self := file_index(graph, file);
    if self < 0 return linked_files;

    // Files that #load this one, directly or through other loads (reverse walk), in graph order.
    is_loader := NewArray(graph.files.count, bool);
    stack: [..]s32;
    array_add(*stack, self);
    while stack.count {
        current := pop(*stack);
        for graph.loaded_by[current] {
            if is_loader[it] continue;
            is_loader[it] = true;
            array_add(*stack, it);
        }
    }
    loaders: [..]s32;
    for is_loader if it array_add(*loaders, cast(s32) it_index);

    // How each candidate is seen: 0 = not, 1 = loaded, 2 = imported. A file reachable from
    // several loaders takes what the first one (in graph order) says, as the old search did.
    seen := NewArray(graph.files.count, u8);
    own := reach_from(graph, self);
    for candidate: 0..graph.files.count-1 {
        if candidate == self continue;
        for loader: loaders {
            if loader == candidate { seen[candidate] = 1; break; }
            reached := reach_from(graph, loader)[candidate];
            if reached { seen[candidate] = reached; break; }
        }
        if !seen[candidate] seen[candidate] = own[candidate];
    }

    // Already in the final order: self, then loaded files by path, then imports by path.
    array_reserve(*linked_files, graph.files.count);
    array_add(*linked_files, .{file = file, from_import = false});
    for graph.by_path if it != self && seen[it] == 1 array_add(*linked_files, .{file = graph.files[it], from_import = false});
    for graph.by_path if it != self && seen[it] == 2 array_add(*linked_files, .{file = graph.files[it], from_import = true});

    return linked_files;
}

// Files that can see any of `changed` (excluding them unless through a cycle): one reverse walk.
// Forward, a path from a file (which starts in full mode) may take #loads and `using` #imports
// freely, and at most one plain #import, after which only #loads. Walking backwards, state
// TAIL means "the rest of the path is #loads only" and FULL "the rest needs full mode".
get_dependents :: (graph: *File_Graph, changed: []*Program_File) -> [..]*Program_File {
    TAIL :: 0;
    FULL :: 1;
    seen := NewArray(graph.files.count * 2, bool,, temp);
    Visit :: struct { file: s32; state: s32; }
    stack: [..]Visit;
    stack.allocator = temp;

    for changed {
        index := file_index(graph, it);
        if index < 0 continue;
        array_add(*stack, .{index, TAIL});
        array_add(*stack, .{index, FULL});
    }

    is_dependent := NewArray(graph.files.count, bool,, temp);
    while stack.count {
        v := pop(*stack);
        visit :: (to: s32, state: s32) #expand {
            if seen[to * 2 + state] return;
            seen[to * 2 + state] = true;
            is_dependent[to] = true;
            array_add(*stack, .{to, state});
        }
        for graph.loaded_by[v.file] visit(it, v.state);
        for graph.imported_by[v.file] {
            if it.is_using || v.state == TAIL visit(it.from, FULL);
        }
    }

    result: [..]*Program_File;
    for is_dependent if it array_add(*result, graph.files[it_index]);
    return result;
}

Node_Visit_Data :: struct {
    file: *Program_File;
    global_members: [..]*Node;
    allocator: Allocator;
    path_without_filename: string;
    // Imports/loads to parse once this file is done (so enclosing `#if`s are complete).
    pending_parses: [..]Pending_Parse;
}

Pending_Parse :: struct {
    path: string;
    node: *Node;
}

node_visit :: (node: *Node, data: Node_Visit_Data) {
    if !node return;

    push_allocator(data.allocator);

    file := data.file;

    if node.kind == .COMPOUND_DECLARATION {
        compound_declaration := cast(*Compound_Declaration) node;
        for member: compound_declaration.members {
            if member.kind != .COMPOUND_DECLARATION_ITEM continue;
            item := cast(*Compound_Declaration_Item) member;
            if item.item_kind != .DECLARATION || item.expression.kind != .IDENTIFIER continue;
            decl_ident := cast(*Identifier) item.expression;

            // @TODO: is this ok? Do we really wan't to create "virtual" decl here?
            decl := New(Declaration);
            decl.parent = decl_ident.parent;
            decl.location = decl_ident.location;
            decl.name = decl_ident.name;

            table_add(*file.declarations, decl.name, decl);
        }
    }

    if node.kind == .DECLARATION {
        decl := cast(*Declaration) node;
        table_add(*file.declarations, decl.name, decl);
    }

    array_add(*file.nodes, node);

    if node.kind == .DIRECTIVE_IMPORT {
        _import := cast(*Directive_Import) node;

        path := get_module_import_path(_import, data.path_without_filename);
        if path.count > 0 path = normalize_path(path);

        parent := _import.parent;
        wrapped_in_decl := parent && parent.kind == .DECLARATION;
        wrapped_in_bare_using := parent && parent.kind == .USING;

        module_import: Module_Import;
        module_import.root = path;
        module_import.module = _import.module;
        module_import.is_using = wrapped_in_bare_using;
        module_import.node = _import;

        if !wrapped_in_decl {
            array_add(*data.file.imports, module_import);
        }

        array_add(*data.pending_parses, .{path, _import});
    }

    if node.kind == .USING {
        _using := cast(*Using) node;
        if _using.expression && _using.expression.kind == .DECLARATION {
            decl := cast(*Declaration) _using.expression;
            if decl.expression && decl.expression.kind == .DIRECTIVE_IMPORT {
                _import := cast(*Directive_Import) decl.expression;
                path := get_module_import_path(_import, data.path_without_filename);
                if path.count > 0 path = normalize_path(path);

                module_import: Module_Import;
                module_import.root = path;
                module_import.module = _import.module;
                module_import.is_using = true;
                module_import.node = _import;

                array_add(*data.file.imports, module_import);
            }
        }
    }

    if node.kind == .DIRECTIVE_LOAD {
        _load := cast(*Directive_Load) node;

        load_relative_path := normalize_path(join(data.path_without_filename, _load.file, separator="/"));
        array_add(*data.file.loads, Resolved_Load.{ resolved_path=load_relative_path, node=_load });
        array_add(*data.pending_parses, .{load_relative_path, _load});
    }

    if !node.parent {
        array_add(*data.global_members, node);
        node.parent = *file.global_block;
    }
}

get_module_import_path :: (_import: *Directive_Import, current_path: string) -> string {

    get_module_entry :: (module: string) -> string {
        uri := join(module, "/module.jai");
        if file_exists(uri) return uri;

        uri = join(module, ".jai");
        if file_exists(uri) return uri;

        return "";
    }

    get_module :: (module_name: string) -> string {
        for local_modules_folder: server.local_modules {
            absolute_path: string;
            if is_absolute_path(local_modules_folder) {
                absolute_path = local_modules_folder;
            } else {
                absolute_path = join(server.project_root, local_modules_folder, separator="/");
            }

            absolute_path = normalize_path(absolute_path);

            entry := get_module_entry(join(absolute_path, module_name, separator="/"));
            if entry.count > 0 return entry;
        }

        jai_modules := join(server.args.jai_path, "/modules");

        entry := get_module_entry(join(jai_modules, module_name, separator="/"));
        if entry.count > 0 return entry;

        return "";
    }

    path: string;

    if _import.import_kind == {
        case .MODULE;
            path = get_module(_import.module);
            if path.count == 0 return "";
        case .FILE;
            path = sprint("%/%", current_path, _import.module);
        case .DIR;
            relative_path := sprint("%/%", current_path, _import.module);
            path = get_module_entry(relative_path);
            if path.count == 0 return "";
        case .STRING;
            return "";
            // @TODO: Do we wanna parse the string here?
    }

    return path;
}

// resolve_identifiers :: (file: *Program_File) {
//     for node: file.nodes {
//         if node.kind != .IDENTIFIER {
//             continue;
//         }

//         ident := cast(*Identifier) node;

//         // log("Resolving '%' ident at %:%:%", ident.name, ident.location.file, ident.location.l0, ident.location.c0);

//         // log("Ident: %", ident.name);
//         block := get_node_nearest_block(ident);
//         decls := get_declarations(file, block, *ident.location, ident.name);
//         if decls.count == 0 {
//             // array_add(*file.unresolved_identifiers, ident);
//             continue;
//         }

//         table_add(*file.resolved_identifiers, ident, decls);
//     }
// }

get_node_by_location :: (file: *Program_File, location: Node.Location, filter: Node.Kind = .UNINITIALIZATED) -> *Node {
    nearest_node: *Node;

    for node: file.nodes {
        if filter != .UNINITIALIZATED && node.kind != filter continue;
        if !contains(node.location, location) continue;

        // If we are not smaller than so far nearest node we skip.
        if nearest_node && !contains(nearest_node.location, node.location) continue;

        nearest_node = node;
    }

    return nearest_node;
}

add_all_fields_of :: (decls: *[..]*Declaration, node: *Node, filter_name: string = "") {
    if !node return;
    if !enter_resolve() return;

    block := get_block_of(node);
    if !block {
        return;
    }

    for member: block.members {
        if !member continue;

        if member.kind == {
            case .IDENTIFIER;
                ident := cast(*Identifier) member;

                decl := New(Declaration); // @MEMORY: We should free this or it is temp?
                decl.name = ident.name;
                decl.expression = *empty_identifier;
                decl.location = ident.location;
                decl.const = true;

                if !filter_name || filter_name == decl.name array_add(decls, decl);

            case .DECLARATION;
                decl := cast(*Declaration) member;
                if !filter_name || filter_name == decl.name array_add(decls, decl);

            case .UNION;
                add_all_fields_of(decls, member);

            case .COMPOUND_DECLARATION;
                compound_declaration_to_declarations(decls, cast(*Compound_Declaration) member, filter_name);

            case .DIRECTIVE_AS; #through;
            case .USING; // @TODO: handle `using` modifiers like `except`, `only` and `map`.
                used_expression := get_used_expression(member);
                if !used_expression || used_expression.kind != .DECLARATION && used_expression.kind != .IDENTIFIER {
                    continue;
                }

                if !begin_expanding_using_member(member) continue;
                used_type := get_node_type(used_expression);
                end_expanding_using_member();
                if !used_type {
                    continue;
                }

                if used_expression.kind == .DECLARATION {
                    decl := cast(*Declaration) used_expression;
                    if !filter_name || filter_name == decl.name array_add(decls, decl); // Add using expression
                }

                // Add all fields brought in by the using, honoring `using,only(...)`/`using,except(...)`.
                start := decls.count;
                add_all_fields_of(decls, used_type, filter_name);
                if member.kind == .USING apply_using_filter(decls, start, cast(*Using) member);
        }
    }
}

using_hides :: (_using: *Using, name: string) -> bool {
    if _using.filter_type != .ONLY && _using.filter_type != .EXCEPT return false;
    listed := false;
    for _using.filters {
        if it && it.kind == .IDENTIFIER && (cast(*Identifier) it).name == name { listed = true; break; }
    }
    return ifx _using.filter_type == .ONLY then !listed else listed;
}

// Drop declarations added from index `start` on that `using,only(...)`/`using,except(...)`
// hides. (`map` renames through a procedure; we keep everything for it.)
apply_using_filter :: (decls: *[..]*Declaration, start: int, _using: *Using) {
    if _using.filter_type != .ONLY && _using.filter_type != .EXCEPT return;

    listed :: (_using: *Using, name: string) -> bool {
        for _using.filters {
            if it && it.kind == .IDENTIFIER && (cast(*Identifier) it).name == name return true;
        }
        return false;
    }

    write := start;
    for index: start..decls.count-1 {
        decl := decls.*[index];
        keep := listed(_using, decl.name);
        if _using.filter_type == .EXCEPT keep = !keep;
        if keep {
            decls.*[write] = decl;
            write += 1;
        }
    }
    decls.count = write;
}

// @TODO: Refactor this! (stupid global variable)
skip_using: *Using;

add_decls_from_using :: (decls: *[..]*Declaration, _using: *Using, name: string) {
    if skip_using == _using || !_using.expression return;
    if _using.expression.kind != .IDENTIFIER && _using.expression.kind != .PROCEDURE_CALL return;

    copied_using := skip_using;
    skip_using = _using;
    defer skip_using = copied_using; // Restore on every path, or later lookups skip this using.

    // `using Make_Counter();` / `using s;` on a Scope: the names bound into it.
    scope_decl := using_scope_declaration(_using.expression);
    if scope_decl {
        start := decls.count;
        for get_scope_bound_declarations(scope_decl) {
            if name.count == 0 || it.name == name array_add(decls, it);
        }
        apply_using_filter(decls, start, _using);
        return;
    }
    if _using.expression.kind != .IDENTIFIER return;

    used_type := get_node_type(_using.expression);
    if !used_type return;

    start := decls.count;
    add_all_fields_of(decls, used_type, name);
    apply_using_filter(decls, start, _using);
}

// --- using a Scope (Jai beta 0.3.002) ------------------------------------------------------
//
// `using Make_Counter();` where the macro ends in `return,macro_constant scope;`, or `using s;`
// where `s :: #scope_make(...)`, brings in the names bound into that scope with
// `#scope_bind(s)(a, b)`: the macro's locals `a` and `b`.

// The `s :: #scope_make(...)` declaration a `using` expression stands for, or null.
using_scope_declaration :: (expression: *Node, depth := 0) -> *Declaration {
    if !expression || depth > 4 return null;

    if expression.kind == .IDENTIFIER {
        decls := get_identifier_decls(cast(*Identifier) expression);
        if decls.count == 0 return null;
        decl := decls[0];
        if !decl.expression || decl.expression.kind != .DIRECTIVE_GET_SCOPE return null;
        if (cast(*Directive_Get_Scope) decl.expression).scope_kind != .MAKE return null;
        return decl;
    }

    if expression.kind == .PROCEDURE_CALL {
        call := cast(*Procedure_Call) expression;
        if !call.procedure return null;
        type := get_node_type(call.procedure, stop_at_procedure = true);
        if !type || type.kind != .PROCEDURE return null;
        procedure := cast(*Procedure) type;
        if !procedure.body return null;

        file := get_file(procedure.location.file);
        if !file return null;
        for node: file.nodes {
            if node.kind != .RETURN || !contains(procedure.body.location, node.location) continue;
            _return := cast(*Return) node;
            if !_return.macro_constant || _return.returns.count != 1 continue;
            return using_scope_declaration(_return.returns[0], depth + 1);
        }
    }

    return null;
}

// Per scope declaration; holds AST pointers, so cleared with global_decls_cache.
scope_bound_declarations_cache: Table(*Declaration, [..]*Declaration);

// The declarations bound into the scope `scope_decl` makes: `a` and `b` of `#scope_bind(s)(a, b)`.
get_scope_bound_declarations :: (scope_decl: *Declaration) -> []*Declaration {
    cached := table_find_pointer(*scope_bound_declarations_cache, scope_decl);
    if cached return cached.*;

    result: [..]*Declaration;
    result.allocator = context.default_allocator;

    file := get_file(scope_decl.location.file);
    if file {
        // Binds into it are in the same procedure (scopes are compile-time constants made there).
        region := scope_decl.location;
        owner := get_node_nearest_parent(scope_decl, kind => kind == .PROCEDURE, limit = 64);
        if owner region = owner.location;

        for node: file.nodes {
            if node.kind != .DIRECTIVE_SCOPE_BIND || !contains(region, node.location) continue;
            bind := cast(*Directive_Scope_Bind) node;
            if !bind.scope || bind.scope.kind != .IDENTIFIER continue;

            targets := get_identifier_decls(cast(*Identifier) bind.scope);
            if targets.count == 0 || !same_declaration(targets[0], scope_decl) continue;

            for bound: bind.names {
                if bound.kind != .IDENTIFIER continue;
                decls := get_identifier_decls(cast(*Identifier) bound);
                if decls.count > 0 array_add_if_unique(*result, decls[0]);
            }
        }
    }

    if !scope_bound_declarations_cache.allocator.proc scope_bound_declarations_cache.allocator = context.default_allocator;
    table_set(*scope_bound_declarations_cache, scope_decl, result);
    return result;
}

clear_scope_bound_declarations_cache :: () {
    for scope_bound_declarations_cache array_free(it,, context.default_allocator);
    table_reset(*scope_bound_declarations_cache);
}

get_declarations_from_for :: (decls: *[..]*Declaration, node: *Node, from_loc: *Node.Location, name := "") {
    _for := cast(*For) node;

    saved_skip_node := skip_node;
    defer skip_node = saved_skip_node;
    skip_node = _for;

    element_type: *Node;

    // `for i: 0..n`: the value is an integer.
    is_range := _for.iterator && _for.iterator.kind == .BINARY_OPERATION && (cast(*Binary_Operation) _for.iterator).operation == .RANGE;

    iterator_type: *Node;
    if is_range {
        element_type = *s64_node;
    } else {
        iterator_type = get_node_type(_for.iterator, false);
        if !iterator_type {
            return;
        }
    }
    it_source, it_index_source: *Declaration; // What a for_expansion binds as `it` / `it_index`.

    if iterator_type if iterator_type.kind == {
        case .STRUCT;
            expansion := find_for_expansion(_for, cast(*Struct) iterator_type);
            if expansion {
                iterators := get_expansion_iterators(expansion);
                it_source = pick_expansion_iterator(iterators.it, _for.by_pointer);
                it_index_source = pick_expansion_iterator(iterators.it_index, false);
            }

        case .ARRAY_TYPE;
            array_type := cast(*Array_Type) iterator_type;
            if !array_type.element_type {
                return;
            }

            element_type = array_type.element_type;

        case .LITERAL;
            literal := cast(*Literal) iterator_type;
            if literal.value_type != .ARRAY {
                return;
            }

            element_type = literal.array_literal_info.element_type;
    }

    if !element_type {
        element_type = *unknown_identifier_node;
    }

    it_declaration := New(Declaration);
    it_declaration.name = "it";
    it_declaration.location = _for.iterator.location;

    if _for.value && _for.value.kind == .IDENTIFIER {
        value_identifier := cast(*Identifier) _for.value;
        it_declaration.name = value_identifier.name;
        it_declaration.location = value_identifier.location;
    }

    it_index_decl := New(Declaration);
    it_index_decl.name = "it_index";
    it_index_decl.location = _for.iterator.location;
    it_index_decl.type_inst = *s64_node;

    if _for.index && _for.index.kind == .IDENTIFIER {
        index_identifier := cast(*Identifier) _for.index;
        it_index_decl.name = index_identifier.name;
        it_index_decl.location = index_identifier.location;
    }

    if it_source {
        // The macro's own `it := ...` resolves in the macro's scope (its parents are intact).
        // It already accounts for `for *` (via `flags & .POINTER`), so don't wrap it again.
        it_declaration.type_inst = it_source.type_inst;
        it_declaration.expression = it_source.expression;
    } else if _for.by_pointer {
        pointer_wrapper := New(Unary_Operation);
        pointer_wrapper.operation = .POINTER;
        pointer_wrapper.expression = element_type;
        it_declaration.type_inst = pointer_wrapper;
    } else {
        it_declaration.type_inst = element_type;
    }

    if it_index_source {
        it_index_decl.type_inst = it_index_source.type_inst;
        it_index_decl.expression = it_index_source.expression;
    }

    // `for table` over `Table(string, int)`: the expansion's `it` resolves under that instance.
    instance := get_struct_instance(iterator_type);
    if instance && it_source      bind_declaration(it_declaration, instance.bindings);
    if instance && it_index_source bind_declaration(it_index_decl, instance.bindings);

    if name.count == 0 || it_declaration.name == name array_add(decls, it_declaration);
    if name.count == 0 || it_index_decl.name == name array_add(decls, it_index_decl);
}

// The for_expansion macro used by `for x` when x is a struct: the visible `for_expansion` (or
// the `for :name x` expander) whose first parameter is that struct, or a pointer to it.
find_for_expansion :: (_for: *For, struct_type: *Struct) -> *Procedure {
    candidates: []*Declaration;
    if _for.expansion && _for.expansion.kind == .IDENTIFIER {
        candidates = get_identifier_decls(cast(*Identifier) _for.expansion);
    } else {
        file := get_file(_for.location.file);
        if !file return null;
        candidates = get_declarations(file, null, null, "for_expansion");
    }

    for decl: candidates {
        if !decl.expression || decl.expression.kind != .PROCEDURE continue;
        procedure := cast(*Procedure) decl.expression;
        if procedure.arguments.count == 0 continue;

        first := unwrap_polymorphic_constant(procedure.arguments[0]);
        if !first || first.kind != .DECLARATION continue;
        base := (cast(*Declaration) first).type_inst;
        if base && base.kind == .UNARY_OPERATION && (cast(*Unary_Operation) base).operation == .POINTER {
            base = (cast(*Unary_Operation) base).expression;
        }
        // `table: *$T/Table`: match on the restriction.
        if base && base.kind == .POLYMORPHIC_CONSTANT base = (cast(*Polymorphic_Constant) base).restriction;
        if !base continue;

        if declared_struct(get_node_type(base)) == declared_struct(struct_type) return procedure;
    }

    return null;
}

// Declarations a for_expansion binds as `it` and `it_index`: locals named in
// `#scope_bind(iterators)(it, it_index)` (Jai 0.3.001), or backticked `` `it := ...`` (older).
// There can be several, e.g. one per branch of `#if flags & .POINTER`.
Expansion_Iterators :: struct {
    it: [..]*Declaration;
    it_index: [..]*Declaration;
}

// Per macro; holds AST pointers, so cleared with global_decls_cache.
expansion_iterators_cache: Table(*Procedure, Expansion_Iterators);

get_expansion_iterators :: (procedure: *Procedure) -> Expansion_Iterators {
    cached := table_find_pointer(*expansion_iterators_cache, procedure);
    if cached return cached.*;

    push_allocator(context.default_allocator);

    result: Expansion_Iterators;
    file := get_file(procedure.location.file);
    if file && procedure.body {
        body := procedure.body.location;

        // Which of `it` / `it_index` the macro hands over with #scope_bind.
        binds_it, binds_it_index: bool;
        for node: file.nodes {
            if node.kind != .DIRECTIVE_SCOPE_BIND || !contains(body, node.location) continue;
            for name: (cast(*Directive_Scope_Bind) node).names {
                if name.kind != .IDENTIFIER continue;
                if (cast(*Identifier) name).name == "it"       binds_it = true;
                if (cast(*Identifier) name).name == "it_index" binds_it_index = true;
            }
        }

        for node: file.nodes {
            if node.kind != .DECLARATION || !contains(body, node.location) continue;
            decl := cast(*Declaration) node;
            if decl.const continue;
            if decl.name == "it"       && (decl.backticked || binds_it)       array_add(*result.it, decl);
            if decl.name == "it_index" && (decl.backticked || binds_it_index) array_add(*result.it_index, decl);
        }
    }

    table_set(*expansion_iterators_cache, procedure, result);
    return result;
}

clear_expansion_iterators_cache :: () {
    for expansion_iterators_cache {
        array_free(it.it,, context.default_allocator);
        array_free(it.it_index,, context.default_allocator);
    }
    table_reset(*expansion_iterators_cache);
}

// `for *` wants the candidate that takes an address (`it := *entry.value`), plain `for` the other.
pick_expansion_iterator :: (candidates: []*Declaration, by_pointer: bool) -> *Declaration {
    for candidates {
        is_pointer := pointer_depth(it.expression) > 0;
        if it.type_inst is_pointer = it.type_inst.kind == .UNARY_OPERATION && (cast(*Unary_Operation) it.type_inst).operation == .POINTER;
        if is_pointer == by_pointer return it;
    }
    if candidates.count > 0 return candidates[0];
    return null;
}

skip_node: *Node;

get_declarations_from_parent :: (decls: *[..]*Declaration, node: *Node, from_loc: *Node.Location, name := "", only_consts := false) {
    if !node return;

    // Constants-only lookups (inside a struct) still see enclosing structs' parameters:
    // `item: T` in a struct nested in `Pool :: struct (T: Type)`.
    if skip_node != null && node == skip_node || only_consts && node.kind != .BLOCK && node.kind != .STRUCT && node.kind != .UNION {
        get_declarations_from_parent(decls, node.parent, from_loc, name, only_consts);
        return;
    }

    if node.kind == {
        case .CASE;
            _case := cast(*Case) node;

            if !from_loc return;

            for _case.members {
                // We only accept `nodes` if they were declared before our cursor location.
                if from_loc.l0 < it.location.l0 continue;

                if it.kind == {
                    case .USING;
                        add_decls_from_using(decls, cast(*Using) it, name);

                    case .DECLARATION;
                        decl := cast(*Declaration) it;
                        if !name || name == decl.name array_add(decls, decl);
                }

            }


        case .PROCEDURE;
            proc := cast(*Procedure) node;

            for arg: proc.arguments {
                if arg.kind != .DECLARATION continue;
                decl := cast(*Declaration) arg;

                if name.count == 0 || decl.name == name array_add(decls, decl);
            }

            only_consts = true;

        case .STRUCT;
            _struct := cast(*Struct) node;

            for arg: _struct.polymorphic_arguments {
                if arg.kind != .DECLARATION continue;
                decl := cast(*Declaration) arg;

                if name.count == 0 || decl.name == name array_add(decls, decl);
            }

            only_consts = true;

        case .UNION;
            _union := cast(*Union) node;

            for arg: _union.polymorphic_arguments {
                if arg.kind != .DECLARATION continue;
                decl := cast(*Declaration) arg;

                if name.count == 0 || decl.name == name array_add(decls, decl);
            }

            only_consts = true;

        case .BLOCK;
            block := cast(*Block) node;

            // global file block we dont want that!
            if !block.parent {
                return;
            }

            if !from_loc return;

            for block.members {

                // We only accept `nodes` if they were declared before our cursor/node location.
                if from_loc.l0 < it.location.l0 continue;

                if it.kind == {
                    case .USING; // @TODO: solve crash when having two using
                        add_decls_from_using(decls, cast(*Using) it, name);

                    case .COMPOUND_DECLARATION;
                        comp_decl := cast(*Compound_Declaration) it;
                        if only_consts && !comp_decl.const {
                            continue;
                        }

                        compound_declaration_to_declarations(decls, comp_decl, name);

                    case .DECLARATION;
                        decl := cast(*Declaration) it;

                        add_decl := true;

                        if only_consts && !decl.const {
                            add_decl = false;
                        }

                        if name && name != decl.name {
                            add_decl = false;
                        }

                        if add_decl array_add(decls, decl);
                }

            }

        case .FOR; get_declarations_from_for(decls, node, from_loc, name);
    }

    get_declarations_from_parent(decls, node.parent, from_loc, name, only_consts);
}

get_declarations :: (file: *Program_File, from_node: *Node = null, from_loc: *Node.Location = null, name := "", only_loaded := false) -> []*Declaration {
    decls: [..]*Declaration;

    // Enclosing scopes first: locals shadow globals, and callers usually take decls[0].
    if from_node {
        get_declarations_from_parent(*decls, from_node, from_loc, name, false);
    }

    // Globals in all linked files (loaded or imported). Looking a name up walks every linked
    // file (hundreds with big imports), so named lookups are cached until the next analysis.
    if file && name.count > 0 {
        key := tprint("%:%:%", cast(u64) file, only_loaded, name);
        found, cached := table_find(*global_decls_cache, key);
        if !found {
            globals: [..]*Declaration;
            globals.allocator = context.default_allocator;
            for linked_file: file.linked_files {
                if only_loaded && linked_file.from_import continue;
                for decl: table_find_multiple(*linked_file.file.declarations, name,, temp) {
                    if is_global(decl, file, linked_file.file, linked_file.from_import) array_add(*globals, decl);
                }
            }
            cached = globals;
            // Pin the table to the heap: its first allocation would otherwise come from the
            // request's temp storage, which is wiped after every message.
            if !global_decls_cache.allocator.proc global_decls_cache.allocator = context.default_allocator;
            table_add(*global_decls_cache, copy_string(key,, context.default_allocator), cached);
        }
        array_add(*decls, ..cached);
        return decls;
    }

    if file {
        for linked_file: file.linked_files {
            // log("Linked file: %", linked_file.file.path);

            if only_loaded && linked_file.from_import {
                continue;
            }

            // -- Global using --
            // We are accepting usings only from loaded files.
            // if !linked_file.from_import {

            //     // This is stupid!!
            //     for linked_file.file.nodes {
            //         if !is_global(it, file, linked_file.file, linked_file.from_import) {
            //             continue;
            //         }

            //         if it.kind != .USING {
            //             continue;
            //         }

            //         _using := cast(*Using, it);

            //         if skip_using == _using {
            //             continue;
            //         }

            //         if !_using.expression {
            //             continue;
            //         }

            //         copied_using := skip_using;
            //         skip_using = _using;

            //         used_type := get_node_type(_using.expression);
            //         if !used_type continue;

            //         add_all_fields_of(*decls, used_type, name);

            //         skip_using = copied_using;
            //     }
            // }

            // We are searching for specific decl
            if name.count > 0 {
                for decl: table_find_multiple(*linked_file.file.declarations, name) {
                    if is_global(decl, file, linked_file.file, linked_file.from_import) array_add(*decls, decl);
                }
            } else { // We are adding all globals decls
                for decl: linked_file.file.declarations {
                    if is_global(decl, file, linked_file.file, linked_file.from_import) array_add(*decls, decl);
                }
            }
        }
    }


    // @TODO: Maybe deduplicate stuff here? (global stuff vs local shadowing etc)

    return decls;
}

get_node_nearest_parent :: (node: *Node, predicate: (Node.Kind) -> bool, limit := 15) -> *Node {
    current: *Node = node;
    i: int;

    while true {
        if predicate(current.kind) return current;

        if i >= limit break;
        i += 1;
        if !current.parent break;

        current = current.parent;
    }

    return null;
}

is_parent_of :: (parent: *Node, node: *Node, limit := 5) -> bool {
    if parent == node return true;

    current: *Node = node;
    i: int;

    while true {
        if current == parent return true;

        if i >= limit break;
        i += 1;
        if !current.parent break;

        current = current.parent;
    }

    return false;
}

is_global :: (node: *Node, from_file: *Program_File, it_file: *Program_File, from_import: bool) -> bool {
    if !node.parent return true;

    if node.parent.kind == .BLOCK {
        return is_global(node.parent, from_file, it_file, from_import);
    }

    // @TODO: Make this more robust!
    if node.parent.kind == .IF {
        _if := cast(*If) node.parent;
        if !_if.compile_time return false;
        return is_global(_if, from_file, it_file, from_import);
    }

    if node.parent.kind == .DIRECTIVE_SCOPE {
        directive_scope := cast(*Directive_Scope) node.parent;

        if directive_scope.scope_kind == .MODULE && !from_import return true;
        if directive_scope.scope_kind == .EXPORT return true;
        if directive_scope.scope_kind == .FILE && from_file == it_file return true;
    }

    return false;
}

get_node_nearest_block :: (node: *Node) -> *Block {
    current_node := node;

    while current_node.parent {
        current_node = current_node.parent;
        if current_node.kind == .BLOCK {
            return cast(*Block) current_node;
        }
    }

    return null;
}

is_child_of_block :: (block: *Block, node: *Node, ignore_scoping := false) -> bool {
    if !block || !node return false;

    current_node := node;

    if current_node == block return true;

    while current_node.parent {
        current_node = current_node.parent;

        if !ignore_scoping && current_node.kind != .BLOCK && current_node.kind != .IF && current_node.kind != .CASE && current_node.kind != .FOR && current_node.kind != .WHILE {
            return false;
        }

        if current_node == block return true;
    }

    return true;
}

contains :: (a: Node.Location, b: Node.Location) -> bool {
    if a.l0 > b.l0 return false;
    if a.l1 < b.l1 return false;

    if a.l0 == b.l0 && a.c0 > b.c0 return false;
    if a.l1 == b.l1 && a.c1 < b.c1 return false;

    return true;
}

is_after :: (a: Node.Location, b: Node.Location) -> bool {
    if b.l0 > a.l1 return true;
    if b.c0 > a.c1 return true;
    return false;
}

get_identifier_decls :: (ident: *Identifier) -> []*Declaration {
    file := get_file(ident.location.file);
    if !file {
        return .[];
    }

    return get_declarations(file, ident, *ident.location, ident.name);
}

select_first_decl :: (decls: []*Declaration, level: int) -> *Declaration {
    if decls.count == 0 {
        return null;
    }

    return decls[0];
}

// The overload of a called procedure to take the return type from: one whose parameter count
// fits the call (defaults and `..T` considered), preferring an exact count, then the most
// leading argument types that match.
select_overload_for_call :: (decls: []*Declaration, call: *Procedure_Call) -> *Declaration {
    best: *Declaration;
    best_score := -1;

    for decl: decls {
        procedure: *Procedure;
        if decl.expression && decl.expression.kind == .PROCEDURE procedure = cast(*Procedure) decl.expression;
        if !procedure {
            if !best best = decl;
            continue;
        }

        required, variadic := 0, false;
        for procedure.arguments {
            d := cast(*Declaration) unwrap_polymorphic_constant(it);
            if !d || d.kind != .DECLARATION continue;
            if d.type_inst && d.type_inst.kind == .UNARY_OPERATION && (cast(*Unary_Operation) d.type_inst).operation == .ELLIPSIS {
                variadic = true;
            } else if !d.expression {
                required += 1;
            }
        }

        arguments := call.arguments.count;
        if arguments < required continue;
        if arguments > procedure.arguments.count && !variadic continue;

        score := 1000;
        if arguments == procedure.arguments.count && !variadic score += 500;
        for call_arg, index: call.arguments {
            if index >= procedure.arguments.count break;
            if !is_same_type(get_node_type(procedure.arguments[index]), get_node_type(call_arg)) break;
            score += 1;
        }

        if score > best_score {
            best = decl;
            best_score = score;
        }
    }

    if best return best;
    return decls[0];
}

MAX_RESOLVE_DEPTH :: 256;
resolve_depth: int;

MAX_TYPE_CHAIN_LENGTH :: 64;

enter_resolve :: (caller := #scope_caller) -> bool #expand {
    resolve_depth += 1;
    defer,scope(caller) resolve_depth -= 1;

    if resolve_depth > MAX_RESOLVE_DEPTH {
        log_error("Type resolution depth limit reached (cyclic declarations?), giving up.");
        return false;
    }

    return true;
}

// Types of calls resolved in the current message. Overload selection and `$T` binding resolve
// every argument of a call, so without this, nested calls (`f(f(f(1)))`) were exponential in
// depth. Only context-free resolutions are cached (no instance or `$T` bindings, no for-loop
// skip, default options). Reset after every message and whenever ASTs change.
call_type_cache: Table(*Node, *Node);

reset_call_type_cache :: () {
    table_reset(*call_type_cache);
}

get_node_type :: (root: *Node, solve_array := false, select_decl := select_first_decl, stop_at_procedure := false) -> *Node {
    cacheable := root && root.kind == .PROCEDURE_CALL && !solve_array && !stop_at_procedure && select_decl == select_first_decl && !active_bindings && !active_params && !skip_node;
    if !cacheable return get_node_type_uncached(root, solve_array, select_decl, stop_at_procedure);

    cached := table_find_pointer(*call_type_cache, root);
    if cached return cached.*;

    result := get_node_type_uncached(root);
    if !call_type_cache.allocator.proc call_type_cache.allocator = context.default_allocator;
    table_set(*call_type_cache, root, result);
    return result;
}

get_node_type_uncached :: (root: *Node, solve_array := false, select_decl := select_first_decl, stop_at_procedure := false) -> *Node {
    if !enter_resolve() return null;

    saved_bindings, saved_params := active_bindings, active_params; // Changed below while following instances.
    defer { active_bindings = saved_bindings; active_params = saved_params; }

    current_node: *Node = root;
    call_for_return: *Procedure_Call; // The call whose callee we're resolving (for polymorphic returns).
    subscripts := 0;                  // Pending `[i]`s to apply to the array type we reach.

    level: int;
    while true {
        defer level += 1;
        if !current_node break;

        if level > MAX_TYPE_CHAIN_LENGTH {
            log_error("Type chain too long while resolving % (self-referential declaration?), giving up.", root.kind);
            return null;
        }

        // log("Resolving type: % (%:%:%)", current_node.kind, current_node.location.file, current_node.location.l0, current_node.location.c0);

        if current_node.kind == .IDENTIFIER {
            ident := cast(*Identifier, current_node);

            // `T` in the return type of `(x: $T) -> T`, bound by the call being resolved.
            if active_params {
                param := find_param_binding(ident);
                if param {
                    active_bindings = param.type_structs;
                    active_params = param.type_params;
                    current_node = param.type;
                    continue;
                }
            }

            ident_decls := get_identifier_decls(ident);

            if ident_decls.count == 0 {
                // `context` is built in: Context_Base plus every #add_context in the program.
                if ident.name == "context" {
                    context_struct := get_context_struct();
                    if context_struct return context_struct;
                }

                // Constants declared inside the same struct: `allocator := default_allocator;`
                // next to `default_allocator :: Allocator.{...}`.
                struct_block := cast(*Block) get_node_nearest_parent(ident, kind => kind == .BLOCK, limit = 8);
                if struct_block && struct_block.parent && struct_block.parent.kind == .STRUCT {
                    sibling := get_block_member(struct_block, ident);
                    if sibling && cast(*Node) sibling != current_node.parent {
                        current_node = sibling;
                        continue;
                    }
                }
                return current_node;
            }

            if call_for_return && call_for_return.procedure == ident && ident_decls.count > 1 {
                current_node = select_overload_for_call(ident_decls, call_for_return);
            } else {
                current_node = select_decl(ident_decls, level);
            }

            // `Value_Type` inside `Table` while an instance `Table(string, int)` is bound: `int`.
            // The argument belongs to the code outside that instantiation.
            if current_node && current_node.kind == .DECLARATION && active_bindings {
                param := cast(*Declaration) current_node;
                owner := struct_of_parameter(param);
                binding := ifx owner then find_struct_binding(active_bindings, owner) else null;
                argument := ifx binding then struct_argument(owner, binding.call, param) else null;
                if argument {
                    active_bindings = binding.next;
                    active_params = binding.params;
                    current_node = argument;
                }
            }

            continue;
        }

        if current_node.kind == .STRUCT {
            return instantiate_struct(cast(*Struct) current_node, call_for_return);
        }

        // `table: *$T/Table`: the restriction is the type.
        if current_node.kind == .POLYMORPHIC_CONSTANT {
            poly := cast(*Polymorphic_Constant) current_node;
            if !poly.restriction break;
            current_node = poly.restriction;
            continue;
        }

        if current_node.kind == .UNION {
            return current_node;
        }

        if current_node.kind == .ENUM {
            return current_node;
        }

        if current_node.kind == .DIRECTIVE_IMPORT {
            return current_node;
        }

        if current_node.kind == .ARRAY_SUBSCRIPT {
            array_subscript := cast(*Array_Subscript) current_node;
            current_node = array_subscript.expression;
            subscripts += 1; // `xs[i]` is an element of whatever `xs` is.
            continue;
        }

        if current_node.kind == .ARRAY_TYPE {
            array_type := cast(*Array_Type, current_node);

            if subscripts > 0 {
                subscripts -= 1;
                current_node = array_type.element_type;
                continue;
            }

            if solve_array {
                current_node = array_type.element_type;
                continue;
            }

            // `-> [] T` of a bound call: resolve the element now, while the binding is active.
            if (active_params || active_bindings) && array_type.element_type {
                element := get_node_type(array_type.element_type);
                if element && element != array_type.element_type {
                    copy := New(Array_Type,, temp);
                    copy.* = array_type.*;
                    copy.element_type = element;
                    return copy;
                }
            }
            return array_type;
        }

        if current_node.kind == .LITERAL {
            literal := cast(*Literal) current_node;

            if literal.value_type == {
                case .STRUCT;
                    struct_literal_info := literal.values.struct_literal_info;
                    if struct_literal_info.type {
                        current_node = struct_literal_info.type;
                        continue;
                    }

                case .ARRAY;
                    array_literal_info := literal.values.array_literal_info;

                    if solve_array && array_literal_info.element_type {
                        current_node = array_literal_info.element_type;
                        continue;
                    } else {
                        return current_node;
                    }

                case;
                    return current_node;
            }
        }

        if current_node.kind == .DECLARATION {
            decl := cast(*Declaration) current_node;

            if bound_declarations.count > 0 {
                bindings := table_find_pointer(*bound_declarations, decl);
                if bindings active_bindings = bindings.*;
            }

            if decl.type_inst {
                current_node = decl.type_inst;
                continue;
            }

            if decl.expression {
                current_node = decl.expression;
                continue;
            }

        }

        if current_node.kind == .RETURN_VALUE {
            return_value := cast(*Return_Value) current_node;
            current_node = return_value.expression;
            continue;
        }

        if current_node.kind == .BINARY_OPERATION {
            bin_op := cast(*Binary_Operation)current_node;

            if bin_op.operation == {
                case .IS_NOT_EQUAL;
                    #through;
                case .IS_EQUAL;
                    #through;
                case .ASSIGN;
                    if bin_op.left.kind == .BINARY_OPERATION {
                        path := get_dot_path(xx bin_op.left, null);
                        current_node = get_path_type(path);
                    } else {
                        current_node = get_path_type(.[bin_op.left]);
                    }
                case;
                    path := get_dot_path(bin_op, null);
                    current_node = get_path_type(path);
            }

            continue;
        }

        if current_node.kind == .PROCEDURE_CALL {
            proc_call := cast(*Procedure_Call) current_node;
            current_node = proc_call.procedure;
            call_for_return = proc_call;
            continue;
        }

        if current_node.kind == .PROCEDURE {
            proc := cast(*Procedure) current_node;

            if stop_at_procedure {
                return proc;
            }

            if proc.returns.count > 0 {
                return_type := proc.returns[0].expression;

                // `New :: ($T: Type) -> *T` called as `New(Entity)`: T is Entity.
                if call_for_return {
                    call := call_for_return;
                    call_for_return = null;
                    substituted := substitute_type_parameter(proc, call, return_type);
                    if substituted {
                        current_node = substituted;
                        continue;
                    }

                    // `-> *table.Value_Type`
                    from_parameter := substitute_parameter_path(proc, call, return_type);
                    if from_parameter return from_parameter;

                    // `(pool: *Pool($T)) -> *T`, `(array: [] $T) -> [] T`, `($T: Type) -> Pool(T)`
                    params := bind_procedure_parameters(proc, call);
                    if params active_params = params;
                }

                current_node = return_type;
                continue;
            }
        }

        if current_node.kind == .DIRECTIVE_TYPE {
            dt := cast(*Directive_Type) current_node;
            if dt.expression && dt.expression.kind == .PROCEDURE {
                current_node = dt.expression;
                continue;
            }

            break;
        }

        if current_node.kind == .DIRECTIVE_BAKE_ARGUMENTS {
            directive_bake_arguments := cast(*Directive_Bake_Arguments) current_node;
            if directive_bake_arguments.expression && directive_bake_arguments.expression.kind == .PROCEDURE {
                current_node = directive_bake_arguments.expression;
                continue;
            }

            break;
        }

        if current_node.kind == .UNARY_OPERATION {
            unary_op := cast(*Unary_Operation) current_node;
            if unary_op.operation == .POINTER {
                current_node = unwrap_pointer(xx current_node);
                continue;
            }

            if unary_op.operation == .POINTER_DEREFERENCE {
                if !unary_op.expression {
                    break;
                }

                current_node = unary_op.expression;
                continue;
            }

            break;
        }

        if current_node.kind == .CAST {
            _cast := cast(*Cast) current_node;
            current_node = _cast.cast_expression;
            continue;
        }

        break;
    }

    return null;
}

// If `return_type` (ignoring pointers) names a polymorphic parameter of `procedure`, return what
// it is bound to by `call`:
//   `($T: Type) -> *T`  called with `(Entity)` -> the `Entity` argument;
//   `(x: $T) -> T`      called with `(value)`  -> the type of `value`.
substitute_type_parameter :: (procedure: *Procedure, call: *Procedure_Call, return_type: *Node) -> *Node {
    argument, is_type_argument := bound_type_argument(procedure, call, return_type);
    if !argument return null;
    if is_type_argument return argument;
    return get_node_type(argument);
}

// The call argument a polymorphic return type is bound to, and whether that argument *is* the
// type (`$T: Type`) rather than a value of that type (`x: $T`).
bound_type_argument :: (procedure: *Procedure, call: *Procedure_Call, return_type: *Node) -> argument: *Node, is_type_argument: bool {
    base := return_type;
    while base && base.kind == .UNARY_OPERATION && (cast(*Unary_Operation) base).operation == .POINTER {
        base = (cast(*Unary_Operation) base).expression;
    }
    if !base || base.kind != .IDENTIFIER return null, false;
    name := (cast(*Identifier) base).name;

    for arg, index: procedure.arguments {
        if index >= call.arguments.count break;

        // `$T: Type`
        if arg.kind == .POLYMORPHIC_CONSTANT {
            inner := unwrap_polymorphic_constant(arg);
            if inner && inner.kind == .DECLARATION && (cast(*Declaration) inner).name == name {
                return call.arguments[index], true;
            }
        }

        // `x: $T` (the parser may put the `$` on the argument or on its type).
        decl := cast(*Declaration) unwrap_polymorphic_constant(arg);
        if !decl || decl.kind != .DECLARATION || !decl.type_inst continue;

        type_inst := decl.type_inst;
        type_is_polymorphic := arg.kind == .POLYMORPHIC_CONSTANT || type_inst.kind == .POLYMORPHIC_CONSTANT;
        type_param := unwrap_polymorphic_constant(type_inst);
        if type_is_polymorphic && type_param && type_param.kind == .IDENTIFIER && (cast(*Identifier) type_param).name == name {
            return call.arguments[index], false;
        }
    }

    return null, false;
}

// --- Polymorphic struct instances -----------------------------------------------------------
//
// `Table(string, int)` resolves to a copy of the `Table` Struct node, registered in
// `struct_instances` with the call that instantiated it. Members of an instance are resolved
// with its bindings active (`active_bindings`), and a name that resolves to a parameter of a
// bound struct (`Value_Type`) continues with the call's argument (`int`). Structs declared inside
// a bound struct (`Table.Entry`) become instances with the same bindings.
//
// Instances and bindings live for one message: `reset_struct_instances` runs after each one.

Struct_Binding :: struct {
    declared: *Struct;         // The polymorphic struct as declared.
    call: *Procedure_Call;     // `Table(string, int)`
    next: *Struct_Binding;     // Bindings of enclosing instantiations.
    params: *Param_Binding;    // Procedure parameters the call's arguments may name (`-> Pool(T)`).
}

// `$T` of a polymorphic procedure, bound by matching a call's arguments to its parameters.
// Identifiers named `name` inside `procedure`'s header resolve to `type`, which is resolved
// under the bindings that were active where it came from.
Param_Binding :: struct {
    procedure: *Procedure;
    name: string;
    type: *Node;
    type_structs: *Struct_Binding;
    type_params: *Param_Binding;
    next: *Param_Binding;
}

active_params: *Param_Binding;

Struct_Instance :: struct {
    declared: *Struct;         // The struct this is a copy of (`Entry` for an `Entry` instance).
    bindings: *Struct_Binding;
}

struct_instances: Table(*Struct, Struct_Instance);
bound_declarations: Table(*Declaration, *Struct_Binding); // Synthesized loop variables.
active_bindings: *Struct_Binding;

reset_struct_instances :: () {
    reset_call_type_cache(); // May hold instances.
    table_reset(*struct_instances);
    table_reset(*bound_declarations);
    active_bindings = null;
    active_params = null;
}

get_struct_instance :: (node: *Node) -> *Struct_Instance {
    if !node || node.kind != .STRUCT || struct_instances.count == 0 return null;
    return table_find_pointer(*struct_instances, cast(*Struct) node);
}

// The struct as declared, for identity comparisons (an instance is a copy).
declared_struct :: (node: *Node) -> *Node {
    instance := get_struct_instance(node);
    if instance return instance.declared;
    return node;
}

// Remember the bindings a synthesized declaration's type must be resolved under.
bind_declaration :: (decl: *Declaration, bindings: *Struct_Binding) {
    if !bindings return;
    if !bound_declarations.allocator.proc bound_declarations.allocator = context.default_allocator;
    table_set(*bound_declarations, decl, bindings);
}

// The binding of `s` or of a struct `s` is declared in.
find_struct_binding :: (bindings: *Struct_Binding, s: *Node) -> *Struct_Binding {
    if !bindings return null;
    node := s;
    for 0..31 {
        if !node break;
        if node.kind == .STRUCT {
            binding := bindings;
            while binding {
                if binding.declared == cast(*Struct) node return binding;
                binding = binding.next;
            }
        }
        node = node.parent;
    }
    return null;
}

// What a struct reached by type resolution stands for: an instance if `call` instantiates it
// (`Pair(string, int)`) or if it's inside a bound struct; otherwise the struct itself.
instantiate_struct :: (s: *Struct, call: *Procedure_Call) -> *Struct {
    if get_struct_instance(s) return s;

    bindings: *Struct_Binding;
    if call && s.polymorphic_arguments.count > 0 {
        bindings = New(Struct_Binding,, temp);
        bindings.* = .{declared = s, call = call, next = active_bindings, params = active_params};
    } else if find_struct_binding(active_bindings, s) {
        bindings = active_bindings;
    } else {
        return s;
    }

    instance := New(Struct,, temp);
    instance.* = s.*;
    if !struct_instances.allocator.proc struct_instances.allocator = context.default_allocator;
    table_set(*struct_instances, instance, .{declared = s, bindings = bindings});
    return instance;
}

// The struct whose polymorphic parameter `decl` is (`Value_Type` of `Table`), or null.
struct_of_parameter :: (decl: *Declaration) -> *Struct {
    parent := decl.parent;
    if parent && parent.kind == .POLYMORPHIC_CONSTANT parent = parent.parent;
    if !parent || parent.kind != .STRUCT return null;
    s := cast(*Struct) parent;
    for s.polymorphic_arguments if unwrap_polymorphic_constant(it) == cast(*Node) decl return s;
    return null;
}

// The argument `call` passes for parameter `param` of `s`: named (`Second = Entity`), positional,
// or the parameter's default.
struct_argument :: (s: *Struct, call: *Procedure_Call, param: *Declaration) -> *Node {
    index := -1;
    for s.polymorphic_arguments {
        if unwrap_polymorphic_constant(it) == cast(*Node) param {
            index = it_index;
            break;
        }
    }
    if index < 0 return null;

    positional := 0;
    for arg: call.arguments {
        if arg.kind == .BINARY_OPERATION {
            op := cast(*Binary_Operation) arg;
            if op.operation == .ASSIGN && op.left && op.left.kind == .IDENTIFIER {
                if (cast(*Identifier) op.left).name == param.name return op.right;
                continue;
            }
        }
        if positional == index return arg;
        positional += 1;
    }

    return param.expression;
}

// `x.Value_Type` on an instance of `Table`: the argument for that parameter.
instance_parameter_type :: (instance: *Struct_Instance, ident: *Identifier) -> *Node {
    binding := find_struct_binding(instance.bindings, instance.declared);
    if !binding return null;

    for binding.declared.polymorphic_arguments {
        param := cast(*Declaration) unwrap_polymorphic_constant(it);
        if !param || param.kind != .DECLARATION || param.name != ident.name continue;

        argument := struct_argument(binding.declared, binding.call, param);
        if !argument return null;

        saved, saved_params := active_bindings, active_params;
        defer { active_bindings = saved; active_params = saved_params; }
        active_bindings = binding.next;
        active_params = binding.params;
        return get_node_type(argument);
    }

    return null;
}

// Type of a member of `type`, honoring instance bindings. Arrays of bound element types get a
// copy whose element is already resolved, so the binding isn't lost when they're iterated.
member_type :: (type: *Struct, ident: *Identifier, solve_array: bool) -> *Node {
    instance := get_struct_instance(type);
    if !instance return get_block_member_type(type.block, ident, solve_array);

    saved := active_bindings;
    defer active_bindings = saved;
    active_bindings = instance.bindings;

    result := get_block_member_type(type.block, ident, solve_array);
    if !result return instance_parameter_type(instance, ident);

    if result.kind == .ARRAY_TYPE {
        array := cast(*Array_Type) result;
        element := ifx array.element_type then get_node_type(array.element_type) else null;
        if element && element != array.element_type {
            copy := New(Array_Type,, temp);
            copy.* = array.*;
            copy.element_type = element;
            return copy;
        }
    }

    return result;
}

// Bind the `$T`s of `procedure` from `call`: each parameter's declared type is matched against
// the type of the argument passed for it. Returns the new bindings (prepended to active_params),
// or null if nothing was bound.
bind_procedure_parameters :: (procedure: *Procedure, call: *Procedure_Call) -> *Param_Binding {
    bindings := active_params;
    bound_any := false;

    bind :: (name: string, type: *Node, structs: *Struct_Binding, params: *Param_Binding) #expand {
        if !type || !name return;
        binding := New(Param_Binding,, temp);
        binding.* = .{procedure = procedure, name = name, type = type, type_structs = structs, type_params = params, next = bindings};
        bindings = binding;
        bound_any = true;
    }

    // `[] $T` against `[..] Entity`, `Pool($T)` against an instance of Pool, `$T` against anything.
    match :: (pattern: *Node, actual: *Node) #expand {
        stack: [8] struct { pattern: *Node; actual: *Node; };
        count := 1;
        stack[0] = .{pattern, actual};
        while count > 0 {
            count -= 1;
            p := stack[count].pattern;
            a := stack[count].actual;
            while p && p.kind == .UNARY_OPERATION && (cast(*Unary_Operation) p).operation == .POINTER {
                p = (cast(*Unary_Operation) p).expression;
            }
            if !p || !a continue;

            if p.kind == {
                case .POLYMORPHIC_CONSTANT;
                    poly := cast(*Polymorphic_Constant) p;
                    if poly.expression && poly.expression.kind == .IDENTIFIER {
                        bind((cast(*Identifier) poly.expression).name, a, active_bindings, active_params);
                    }

                case .ARRAY_TYPE;
                    if a.kind != .ARRAY_TYPE || count >= stack.count continue;
                    stack[count] = .{(cast(*Array_Type) p).element_type, (cast(*Array_Type) a).element_type};
                    count += 1;

                case .PROCEDURE_CALL;
                    pattern_call := cast(*Procedure_Call) p;
                    instance := get_struct_instance(a);
                    if !instance || !pattern_call.procedure continue;
                    if declared_struct(get_node_type(pattern_call.procedure)) != cast(*Node) instance.declared continue;
                    binding := find_struct_binding(instance.bindings, instance.declared);
                    if !binding || binding.declared != instance.declared continue;

                    for pattern_arg, index: pattern_call.arguments {
                        if index >= binding.declared.polymorphic_arguments.count break;
                        if pattern_arg.kind != .POLYMORPHIC_CONSTANT continue;
                        poly := cast(*Polymorphic_Constant) pattern_arg;
                        if !poly.expression || poly.expression.kind != .IDENTIFIER continue;
                        param := cast(*Declaration) unwrap_polymorphic_constant(binding.declared.polymorphic_arguments[index]);
                        if !param || param.kind != .DECLARATION continue;
                        bind((cast(*Identifier) poly.expression).name, struct_argument(binding.declared, binding.call, param), binding.next, binding.params);
                    }
            }
        }
    }

    positional := 0;
    for call_arg: call.arguments {
        // Named argument: `f(x = value)`.
        argument := call_arg;
        param_index := -1;
        if call_arg.kind == .BINARY_OPERATION {
            op := cast(*Binary_Operation) call_arg;
            if op.operation == .ASSIGN && op.left && op.left.kind == .IDENTIFIER {
                name := (cast(*Identifier) op.left).name;
                for procedure.arguments {
                    d := cast(*Declaration) unwrap_polymorphic_constant(it);
                    if d && d.kind == .DECLARATION && d.name == name { param_index = it_index; break; }
                }
                argument = op.right;
            }
        }
        if param_index < 0 {
            param_index = positional;
            positional += 1;
        }
        if param_index >= procedure.arguments.count || !argument continue;

        arg := procedure.arguments[param_index];
        decl := cast(*Declaration) unwrap_polymorphic_constant(arg);
        if !decl || decl.kind != .DECLARATION continue;

        // `$T: Type`: the argument is the type.
        if arg.kind == .POLYMORPHIC_CONSTANT {
            bind(decl.name, argument, active_bindings, active_params);
            continue;
        }

        if !decl.type_inst || !mentions_polymorphic_constant(decl.type_inst) continue;
        match(decl.type_inst, get_node_type(argument));
    }

    if !bound_any return null;
    return bindings;
}

mentions_polymorphic_constant :: (type: *Node, depth := 0) -> bool {
    if !type || depth > 8 return false;
    if type.kind == {
        case .POLYMORPHIC_CONSTANT; return true;
        case .UNARY_OPERATION;      return mentions_polymorphic_constant((cast(*Unary_Operation) type).expression, depth + 1);
        case .ARRAY_TYPE;           return mentions_polymorphic_constant((cast(*Array_Type) type).element_type, depth + 1);
        case .PROCEDURE_CALL;
            for (cast(*Procedure_Call) type).arguments if mentions_polymorphic_constant(it, depth + 1) return true;
    }
    return false;
}

// The binding for identifier `ident` if it names a `$T` of a procedure whose header it's in.
find_param_binding :: (ident: *Identifier) -> *Param_Binding {
    binding := active_params;
    while binding {
        if binding.name == ident.name && binding.procedure.location.file == ident.location.file && contains(binding.procedure.location, ident.location) {
            return binding;
        }
        binding = binding.next;
    }
    return null;
}

// `-> *table.Value_Type` where `table` is a parameter: resolve the path on the type of the call's
// argument for it (which may be an instance).
substitute_parameter_path :: (procedure: *Procedure, call: *Procedure_Call, return_type: *Node) -> *Node {
    base := return_type;
    while base && base.kind == .UNARY_OPERATION && (cast(*Unary_Operation) base).operation == .POINTER {
        base = (cast(*Unary_Operation) base).expression;
    }
    if !base || !is_dot_binary_op(base) return null;

    path := get_dot_path(cast(*Binary_Operation) base, null);
    if path.count < 2 || path[0].kind != .IDENTIFIER return null;
    name := (cast(*Identifier) path[0]).name;

    for arg, index: procedure.arguments {
        if index >= call.arguments.count break;
        decl := cast(*Declaration) unwrap_polymorphic_constant(arg);
        if !decl || decl.kind != .DECLARATION || decl.name != name continue;

        argument := call.arguments[index];
        if argument.kind == .BINARY_OPERATION && (cast(*Binary_Operation) argument).operation == .ASSIGN return null;
        start := get_node_type(argument);
        if !start return null;
        return get_path_type(array_view(path, 1, path.count - 1), start_type = start);
    }

    return null;
}

unwrap_polymorphic_constant :: (node: *Node) -> *Node {
    if !node return null;

    if node.kind != .POLYMORPHIC_CONSTANT {
        return node;
    }

    const := cast(*Polymorphic_Constant) node;

    return const.expression;
}

unwrap_pointer :: (unary_op: *Unary_Operation) -> *Node {
    if unary_op.operation != .POINTER return unary_op;

    if !unary_op.expression return null;

    // nested pointers
    if unary_op.expression.kind == .UNARY_OPERATION {
        return unwrap_pointer(xx unary_op.expression);
    }

    return unary_op.expression;
}

get_block_of :: (node: *Node) -> *Block {
    if node.kind == .BLOCK return cast(*Block) node;

    if node.kind == {
        case .STRUCT; return (cast(*Struct) node).block;
        case .ENUM;   return (cast(*Enum) node).block;
        case .UNION;  return (cast(*Union) node).block;
    }

    return null;
}

// This depends on Preload having this type. We need to keep this in sync with the compiler.
get_internal_array_struct :: (resizable: bool) -> *Struct {
    preload := search_for_file("modules/Preload.jai");
    if !preload {
        return null;
    }

    // @TODO: Array_View_64 is actually not correct type because data in it is type of *u8 and it should be *void.
    // Currently there is no plain Array_View with *void in Preload so we will keep it this way for now.
    // In the future we can put this builtins inside some "virtual" file.
    search_for := ifx resizable then "Resizable_Array" else "Array_View_64";

    ok, decl := table_find(*preload.declarations, search_for);
    if !ok || !decl.expression || decl.expression.kind != .STRUCT {
        return null;
    }

    return cast(*Struct) decl.expression;
}

// This depends on Preload having this type. We need to keep this in sync with the compiler.
get_internal_string_struct :: () -> *Struct {
    preload := search_for_file("modules/Preload.jai");
    if !preload {
        return null;
    }

    ok, decl := table_find(*preload.declarations, "Newstring");
    if !ok || !decl.expression || decl.expression.kind != .STRUCT {
        return null;
    }

    return cast(*Struct) decl.expression;
}

get_member_in :: (parent: *Node, ident: *Identifier) -> *Declaration {
    decls := get_members_in(parent, ident);
    if decls.count == 0 {
        return null;
    }

    return decls[0];
}

get_members_in :: (parent: *Node, ident: *Identifier) -> []*Declaration {
    decls: [..]*Declaration;

    if parent.kind == .DIRECTIVE_IMPORT {
        import := cast(*Directive_Import) parent;

        module_file_path := get_module_import_path(import, parent.location.file);
        module_file := get_file(module_file_path);

        if !module_file {
            return decls;
        }

        return get_declarations(module_file, only_loaded=true, name=ident.name);
    }

    // Special case for array
    if parent.kind == .ARRAY_TYPE {
        parent_array_type := cast(*Array_Type) parent;
        internal_array_struct := get_internal_array_struct(parent_array_type.resizable);
        if internal_array_struct {
            parent = internal_array_struct;
        }
    }

    // Special case for string
    parent_base_type := get_base_type_from_ident_or_literal(parent);
    if parent_base_type == .STRING {
        internal_string_struct := get_internal_string_struct();
        if internal_string_struct {
            parent = internal_string_struct;
        }
    }

    block := get_block_of(parent);
    if !block {
        return decls;
    }

    block_member := get_block_member(block, ident);
    if !block_member {
        return decls;
    }

    array_add(*decls, block_member);

    return decls;
}

get_block_member_type :: (block: *Block, ident: *Identifier, solve_array := false) -> *Node {
    decl := get_block_member(block, ident);
    if !decl {
        return null;
    }

    return get_node_type(decl, solve_array);
}

// `using` members (of structs) whose type is being resolved further up the stack. Resolving a
// using member's type can come back to the same member: an unresolvable
// `using specific: Platform_Type` (e.g. its declaration is in an #if branch for another
// platform) makes the type lookup search the struct's own members again, which recursed to the
// depth limit and logged an error.
expanding_using_members: [16]*Node;
expanding_using_count: int;

begin_expanding_using_member :: (member: *Node) -> bool {
    for 0..expanding_using_count-1 if expanding_using_members[it] == member return false;
    if expanding_using_count >= expanding_using_members.count return false;
    expanding_using_members[expanding_using_count] = member;
    expanding_using_count += 1;
    return true;
}

end_expanding_using_member :: () {
    expanding_using_count -= 1;
}

get_block_member :: (block: *Block, ident: *Identifier) -> *Declaration {
    if !block return null;
    if !enter_resolve() return null;

    for member: block.members {
        if member.kind == {
            case .UNION;
                _union := cast(*Union)member;

                if _union.block {
                    found := get_block_member(_union.block, ident);
                    if found return found;
                }
            case .IDENTIFIER;
                _ident := cast(*Identifier) member;
                if _ident.name == ident.name {
                    decl := New(Declaration); // @MEMORY: We should free this or it is temp?
                    decl.name = _ident.name;
                    decl.expression = *empty_identifier;
                    decl.location = _ident.location;
                    decl.const = true;

                    return decl;
                }
            case .DECLARATION;
                decl := cast(*Declaration) member;
                if decl.name == ident.name return xx member;

            case .DIRECTIVE_AS; #through;
            case .USING;
                used_expression := get_used_expression(member);
                if !used_expression || used_expression.kind != .DECLARATION && used_expression.kind != .IDENTIFIER {
                    continue;
                }

                if !begin_expanding_using_member(member) continue;
                used_type := get_node_type(used_expression);
                end_expanding_using_member();
                if used_type && !(member.kind == .USING && using_hides(cast(*Using) member, ident.name)) {
                    decl := get_member_in(used_type, ident);
                    if decl && decl.name == ident.name {
                        return decl;
                    }
                }

                if used_expression.kind == .DECLARATION {
                    used_decl := cast(*Declaration) used_expression;
                    if used_decl.name == ident.name {
                        return used_decl;
                    }
                }
        }
    }

    return null;
}

unwrap_as :: (node: *Node) -> *Node {
    if !node return null;

    if node.kind == .DIRECTIVE_AS {
        directive_as := cast(*Directive_As) node;

        if directive_as.expression && directive_as.expression.kind == .DIRECTIVE_AS {
            return unwrap_as(directive_as.expression);
        }

        return directive_as.expression;
    }

    return node;
}

// get type of `using`
get_used_expression :: (node: *Node) -> *Node {
    unwrapped_node := unwrap_as(node);

    if !unwrapped_node || unwrapped_node.kind != .USING return null;

    _using := cast(*Using) unwrapped_node;
    return unwrap_as(_using.expression);
}

get_used_type :: (node: *Node) -> *Node {
    used_expression := get_used_expression(node);
    if !used_expression return null;

    if used_expression.kind != .IDENTIFIER && used_expression.kind != .DECLARATION {
        return null;
    }

    return get_node_type(used_expression);
}

get_last_binary_op :: (first: *Binary_Operation) -> *Binary_Operation {
    current := first;

    while current.right && current.right.kind == .BINARY_OPERATION {
        current = cast(*Binary_Operation) current.right;
    }

    return current;
}

// !!! Can return null as last node !!!
// This procedure is designed to walk binary op from right to left.
// Its currently using `get_last_binary_op` to get the most right (ending) binary op.
get_dot_path :: (binary_op: *Binary_Operation, from: *Node) -> []*Node {
    path: [..]*Node;

    if binary_op.operation != .DOT {
        // log("binary_op.operation != .DOT -> %", to_string(binary_op));
        return path;
    }

    root_binary_op := ifx from == null then get_last_binary_op(binary_op) else binary_op;

    if root_binary_op.operation != .DOT {
        // log("root_binary_op.operation != .DOT -> %", to_string(root_binary_op));
        return path;
    }

    if !from {
        // Append even null nodes so we know we have empty "." entry (monster.items[0].)
        array_add(*path, root_binary_op.right);
        array_add(*path, root_binary_op.left);
    } else {
        if root_binary_op.right == from {
            array_add(*path, root_binary_op.right);
            array_add(*path, root_binary_op.left); // this cannot be null?
        } else if root_binary_op.left == from {
            array_add(*path, root_binary_op.left);
        } else {
            // log_error("left nor right is from"); // is this correct? Should we assert?
            return path;
        }
    }

    current_op: *Binary_Operation = root_binary_op;
    while current_op.parent && current_op.parent.kind == .BINARY_OPERATION {
        current_op = cast(*Binary_Operation, current_op.parent);

        if current_op.operation != .DOT {
            break;
        }

        if current_op.left array_add(*path, current_op.left);
    }

    array_reverse(path);

    return path;
}

// `start_type`: the type of whatever comes before `path` (path[0] is then a member of it).
get_path_type :: (path: []*Node, recursion_limit: s16 = 64, start_type: *Node = null) -> *Node {
    current_type := start_type;
    resolved_nodes: int;

    if recursion_limit <= 0 {
        // Enforce some kind of limit to the recursive search, else we run the risk
        // of exhausting our stack and getting killed. A good way to test this is to do
        // a goto definition search on a context's field.
        log_error("Recurisve search limit reached, quitting search");
        return null;
    }

    if !enter_resolve() {
        return null;
    }

    saved_bindings, saved_params := active_bindings, active_params;
    defer { active_bindings = saved_bindings; active_params = saved_params; }

    for node: path {
        if !node break;

        if node.kind == {
            case .PROCEDURE_CALL; #through;
            case .ARRAY_SUBSCRIPT; #through;
            case .IDENTIFIER;
                identifier: *Identifier;
                solve_array: bool = false;

                if node.kind == .IDENTIFIER {
                    identifier = cast(*Identifier) node;
                } else if node.kind == .ARRAY_SUBSCRIPT {
                    array_subscript := cast(*Array_Subscript, node);
                    if !array_subscript.expression || array_subscript.expression.kind != .IDENTIFIER {
                        return null;
                    }

                    identifier = cast(*Identifier) array_subscript.expression;
                    solve_array = true;
                } else if node.kind == .PROCEDURE_CALL {
                    proc_call := cast(*Procedure_Call) node;
                    if !proc_call.procedure || proc_call.procedure.kind != .IDENTIFIER {
                        return null;
                    }

                    identifier = cast(*Identifier) proc_call.procedure;
                }

                if !current_type {
                    select_first_non_procedure_decl :: (decls: []*Declaration, level: int) -> *Declaration {
                        if level > 0 {
                            return select_first_decl(decls, level);
                        }

                        for decl: decls {
                            if decl.expression && decl.expression.kind == .PROCEDURE continue;

                            return decl;
                        }

                        return null;
                    }

                    if node.kind == .PROCEDURE_CALL {
                        current_type = get_node_type(node, solve_array);
                    } else {
                        current_type = get_node_type(identifier, solve_array, select_first_non_procedure_decl);
                    }
                    if !current_type {
                        break;
                    }

                    resolved_nodes += 1;
                    continue;
                }

                if current_type.kind == .DIRECTIVE_IMPORT {
                    decl := get_member_in(current_type, identifier);
                    if !decl {
                        break;
                    }

                    current_type = get_node_type(decl, solve_array);
                    resolved_nodes += 1;
                    continue;
                }

                if current_type.kind == .STRUCT {
                    _struct := cast(*Struct, current_type);
                    if !_struct.block {
                        break;
                    }

                    type := member_type(_struct, identifier, solve_array);
                    if !type {
                        // log_error("Failed to get member type for %", identifier.name);
                        break;
                    }

                    current_type = type;
                    resolved_nodes += 1;
                    continue;
                }

            case .LITERAL;
                current_type = node;
                resolved_nodes += 1;

            case .UNARY_OPERATION;
                _unary_op := cast(*Unary_Operation) node;
                if _unary_op.operation == .POINTER_DEREFERENCE {
                    if !_unary_op.expression {
                        break;
                    }

                    current_type = get_node_type(_unary_op.expression, true);
                    if !current_type {
                        break;
                    }

                    resolved_nodes += 1;
                }

            case .CAST;
                _cast := cast(*Cast) node;

                cast_type := _cast.cast_expression;
                if cast_type && cast_type.kind == .UNARY_OPERATION {
                    cast_type = unwrap_pointer(cast(*Unary_Operation) _cast.cast_expression);
                }

                if !cast_type {
                    break;
                }

                current_type = get_node_type(cast_type, true);
                if !current_type {
                    return null;
                }

                resolved_nodes += 1;
            case; // abort!
                return null;
        }
    }

    if current_type && current_type.kind == .IDENTIFIER && current_type.location.file.data != null {
        if path.count == 1 && path[0] == current_type {
            return null;
        }

        return get_path_type(.[current_type], recursion_limit - 1);
    }

    // We are unable to resolve whole path so the final type would be invalid.
    if path.count > resolved_nodes  {
        return null;
    }

    return current_type;
}

Base_Type :: enum {
    UNKNOWN;

    STRING;

    INT;
    S64;
    S32;
    S16;
    S8;
    U64;
    U32;
    U16;
    U8;

    FLOAT;
    FLOAT32;
    FLOAT64;

    BOOL;

    VOID;
}

get_base_type_from_ident_or_literal :: (node: *Node) -> Base_Type {
    if node.kind == .IDENTIFIER {
        ident := cast(*Identifier) node;

        if ident.name == {
            case "string";  return .STRING;

            case "int";     return .INT;
            case "s64";     return .S64;
            case "s32";     return .S32;
            case "s16";     return .S16;
            case "s8";      return .S8;
            case "u64";     return .U64;
            case "u32";     return .U32;
            case "u16";     return .U16;
            case "u8";      return .U8;

            case "float";     return .FLOAT;
            case "float32";   return .FLOAT32;
            case "float64";   return .FLOAT64;

            case "bool";      return .BOOL;

            case "void";      return .VOID;
        }

        return .UNKNOWN;
    }

    if node.kind == .LITERAL {
        literal := cast(*Literal) node;

        if literal.value_type == {
            case .INT;      return .INT;
            case .FLOAT;    return .FLOAT;
            case .STRING;   return .STRING;
            case .BOOL;     return .BOOL;
            case;           return .UNKNOWN;
        }
    }

    return .UNKNOWN;
}

is_same_type :: (a: *Node, b: *Node) -> bool {
    if !a || !b {
        return false;
    }

    // complex types (user defined) as Entity, Monster, Player...
    if a.kind != .IDENTIFIER && a.kind != .LITERAL || b.kind != .IDENTIFIER && b.kind != .LITERAL  {
        return a == b;
    }

    // likely base type as string, int...
    a_base_type := get_base_type_from_ident_or_literal(a);
    b_base_type := get_base_type_from_ident_or_literal(b);

    if a_base_type == .UNKNOWN || b_base_type == .UNKNOWN {
        return false;
    }

    return a_base_type == b_base_type;
}

// @TODO: vargs, polymorphic types
get_best_overload_for_procedure_call :: (procedures: []*Procedure, call: *Procedure_Call) -> int {
    if procedures.count < 2 {
        return 0;
    }

    current_best := 0;
    current_best_matched_args: u16 = 0;

    for procedure: procedures {
        matched_args: u16;

        if call.arguments.count > procedure.arguments.count {
            continue;
        }

        for call_arg, call_arg_index: call.arguments {
            arg := procedure.arguments[call_arg_index];

            call_arg_type := get_node_type(call_arg);
            arg_type := get_node_type(arg);

            // log("Arg [%]: caller (% - %), calle (% - %)", arg_index, to_string(call_arg_type), call_arg_type.kind, to_string(arg_type), arg_type.kind);

            if !is_same_type(arg_type, call_arg_type) {
                break call_arg;
            }

            matched_args += 1;
        }

        if matched_args > current_best_matched_args {
            current_best = it_index;
            current_best_matched_args = matched_args;
        }
    }

    return current_best;
}

inside_comment :: (location: Node.Location) -> bool {
    file := get_file(location.file);
    if !file {
        return false;
    }

    for comment: file.comments {
        // location start >= comment start
        if (location.l0 < comment.l1 || (location.l0 == comment.l1 && location.c0 < comment.c1)) {
              // location.end > comment.start
              if (location.l1 > comment.l0 || (location.l1 == comment.l0 && location.c1 > comment.c0)) {
                  return true;
              }
          }
    }

    return false;
}

is_dot_binary_op :: (node: *Node) -> bool {
    if !node {
        return false;
    }

    if node.kind != .BINARY_OPERATION {
        return false;
    }

    binary_op := cast(*Binary_Operation) node;
    if binary_op.operation != .DOT {
        return false;
    }

    return true;
}

compound_declaration_to_declarations :: (decls: *[..]*Declaration, comp_decl: *Compound_Declaration, filter_name: string = "") {
    type_or_value_expr: *Node;
    if comp_decl.type_inst {
        if comp_decl.type_inst.expression {
            type_or_value_expr = comp_decl.type_inst.expression;
        } else if comp_decl.type_inst.type_inst {
            type_or_value_expr = comp_decl.type_inst.type_inst;
        }
    }

    for comp_member: comp_decl.members {
        if comp_member.kind != .COMPOUND_DECLARATION_ITEM {
            continue;
        }

        comp_item := cast(*Compound_Declaration_Item) comp_member;
        if comp_item.item_kind != .DECLARATION || !comp_item.expression || comp_item.expression.kind != .IDENTIFIER {
            continue;
        }

        comp_item_ident := cast(*Identifier) comp_item.expression;

        if filter_name && filter_name != comp_item_ident.name {
            continue;
        }

        item_expr: *Node = *unknown_identifier_node;
        if type_or_value_expr {
            if type_or_value_expr.kind == .IDENTIFIER {
                item_expr = type_or_value_expr;
            }

            if type_or_value_expr.kind == .COMMA_SEPARATED_EXPRESSION {
                comma_sep_expr := cast(*Comma_Separated_Expression) type_or_value_expr;

                if comma_sep_expr.members.count > it_index {
                    item_expr = comma_sep_expr.members[it_index];
                }
            }

            if type_or_value_expr.kind == .PROCEDURE_CALL {
                proc_call := cast(*Procedure_Call) type_or_value_expr;

                proc_node := get_node_type(proc_call, stop_at_procedure = true);

                if proc_node && proc_node.kind == .PROCEDURE {
                    proc := cast(*Procedure) proc_node;

                    if it_index < proc.returns.count {
                        item_expr = proc.returns[it_index];
                    }
                }
            }
        }

        // @TODO: is this ok? Do we really wan't to create "virtual" decl here?
        decl := New(Declaration);
        decl.parent = comp_item_ident.parent;
        decl.location = comp_item_ident.location;
        decl.name = comp_item_ident.name;
        decl.expression = item_expr;

        array_add(decls, decl);
    }
}

// --- The implicit `context` -------------------------------------------------------------------

context_struct_dirty := true;
context_struct: Struct;
context_block: Block;
context_members: [..]*Node;

// A synthesized struct with Context_Base's members and every `#add_context` declaration from
// the parsed files. Rebuilt lazily after each analysis (it points into file ASTs).
get_context_struct :: () -> *Struct {
    if !context_struct_dirty return ifx context_members.count > 0 then *context_struct else null;
    context_struct_dirty = false;

    context_members.allocator = context.default_allocator;
    array_reset_keeping_memory(*context_members);

    runtime_support := get_file(normalize_path(tprint("%/modules/Runtime_Support.jai", server.args.jai_path),, temp));
    if runtime_support {
        for table_find_multiple(*runtime_support.declarations, "Context_Base",, temp) {
            if !it.expression || it.expression.kind != .STRUCT continue;
            base := cast(*Struct) it.expression;
            if base.block array_add(*context_members, ..base.block.members);
            break;
        }
    }

    for file: server.files {
        for node: file.nodes {
            if node.kind != .DIRECTIVE_ADD_CONTEXT continue;
            expression := (cast(*Directive_Add_Context) node).expression;
            if expression && expression.kind == .DECLARATION array_add(*context_members, expression);
        }
    }

    context_block.members = context_members;
    context_struct.block = *context_block;
    context_block.parent = *context_struct;
    return ifx context_members.count > 0 then *context_struct else null;
}

// --- Static `#if` conditions ------------------------------------------------------------------

Static_Truth :: enum u8 { UNKNOWN; FALSE; TRUE; }

SERVER_OS  :: #run tprint("%", OS);
SERVER_CPU :: #run tprint("%", CPU);

// Whether `node` can be reached given the `#if`s around it. Only conditions over OS/CPU are
// evaluated (assuming the target is the machine Jails runs on); anything else counts as active.
is_statically_active :: (node: *Node) -> bool {
    child := node;
    current := node.parent;
    depth := 0;
    while current && depth < 256 {
        if current.kind == .IF {
            _if := cast(*If) current;
            if _if.compile_time && child != _if.condition {
                truth := evaluate_static_condition(_if.condition);
                if child == _if._then && truth == .FALSE return false;
                if child == _if._else && truth == .TRUE return false;
            }
        }
        child = current;
        current = current.parent;
        depth += 1;
    }
    return true;
}

evaluate_static_condition :: (node: *Node) -> Static_Truth {
    if !node return .UNKNOWN;

    if node.kind == {
        case .BINARY_OPERATION;
            op := cast(*Binary_Operation) node;
            if op.operation == {
                case .LOGICAL_AND;
                    a := evaluate_static_condition(op.left);
                    b := evaluate_static_condition(op.right);
                    if a == .FALSE || b == .FALSE return .FALSE;
                    if a == .TRUE && b == .TRUE return .TRUE;
                    return .UNKNOWN;
                case .LOGICAL_OR;
                    a := evaluate_static_condition(op.left);
                    b := evaluate_static_condition(op.right);
                    if a == .TRUE || b == .TRUE return .TRUE;
                    if a == .FALSE && b == .FALSE return .FALSE;
                    return .UNKNOWN;
                case .IS_EQUAL; #through;
                case .IS_NOT_EQUAL;
                    actual := platform_value(op.left);
                    expected := enum_literal_name(op.right);
                    if !actual || !expected {
                        actual = platform_value(op.right);
                        expected = enum_literal_name(op.left);
                    }
                    if !actual || !expected return .UNKNOWN;
                    equal := actual == expected;
                    if op.operation == .IS_NOT_EQUAL equal = !equal;
                    return ifx equal then .TRUE else .FALSE;
            }

        case .UNARY_OPERATION;
            op := cast(*Unary_Operation) node;
            if op.operation == .NEGATE {
                inner := evaluate_static_condition(op.expression);
                if inner == .TRUE return .FALSE;
                if inner == .FALSE return .TRUE;
            }
    }

    return .UNKNOWN;
}

#scope_file

platform_value :: (node: *Node) -> string {
    if !node || node.kind != .IDENTIFIER return "";
    name := (cast(*Identifier) node).name;
    if name == "OS" return SERVER_OS;
    if name == "CPU" return SERVER_CPU;
    return "";
}

// `.WINDOWS` -> "WINDOWS"
enum_literal_name :: (node: *Node) -> string {
    if !node || node.kind != .UNARY_OPERATION return "";
    op := cast(*Unary_Operation) node;
    if op.operation != .DOT || !op.expression || op.expression.kind != .IDENTIFIER return "";
    return (cast(*Identifier) op.expression).name;
}
