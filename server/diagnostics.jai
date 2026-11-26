// This file contains code for running compiler for getting errors and warning.

DIAGNOSTICS_TIMEOUT_MS :: 30_000;

Diagnostics :: struct {
    thread: Thread;
    wake: Semaphore;

    lock: Mutex;
    pending: bool;
    quit: bool;

    published_uris: [..]string; // Files we last published non-empty diagnostics for (heap).

    progress_counter: int;
    acknowledged_token: string; // Heap. Last window/workDoneProgress/create the client answered.
}

// Called on the main thread when the client answers one of our requests.
progress_token_acknowledged :: (id: string) {
    if !begins_with(id, PROGRESS_TOKEN_PREFIX) return;
    lock(*diagnostics.lock);
    defer unlock(*diagnostics.lock);
    free(diagnostics.acknowledged_token,, context.default_allocator);
    diagnostics.acknowledged_token = copy_string(id,, context.default_allocator);
}

PROGRESS_TOKEN_PREFIX :: "jails-diagnostics-";
PROGRESS_ACK_TIMEOUT_MS :: 2000;

// Creates a progress token and reports `begin`. Returns "" if the client doesn't support
// progress or didn't acknowledge the token in time. Diagnostics thread only.
begin_progress :: (title: string, message: string) -> string {
    if !server.supports_work_done_progress return "";

    diagnostics.progress_counter += 1;
    token := tprint("%0%", PROGRESS_TOKEN_PREFIX, diagnostics.progress_counter);

    Create_Request :: struct {
        using base: LSP_Message;
        id: string;
        method := "window/workDoneProgress/create";
        params: struct { token: string; };
    }
    create: Create_Request;
    create.id = token; // Same as the token, so the response tells us which token is ready.
    create.params.token = token;
    lsp_send(create);

    waited := 0;
    while true {
        lock(*diagnostics.lock);
        acknowledged := diagnostics.acknowledged_token == token;
        unlock(*diagnostics.lock);
        if acknowledged break;

        if waited >= PROGRESS_ACK_TIMEOUT_MS return "";
        sleep_milliseconds(10);
        waited += 10;
    }

    Begin :: struct {
        using base: LSP_Message;
        method := "$/progress";
        params: struct {
            token: string;
            value: struct {
                kind := "begin";
                title: string;
                message: string;
            };
        };
    }
    begin: Begin;
    begin.params.token = token;
    begin.params.value.title = title;
    begin.params.value.message = message;
    lsp_send(begin);
    return token;
}

end_progress :: (token: string) {
    if !token return;

    End :: struct {
        using base: LSP_Message;
        method := "$/progress";
        params: struct {
            token: string;
            value: struct { kind := "end"; };
        };
    }
    end: End;
    end.params.token = token;
    lsp_send(end);
}

diagnostics: Diagnostics;

init_diagnostics :: () {
    init(*diagnostics.lock);
    init(*diagnostics.wake);
}

start_diagnostics_thread :: () {
    thread_init(*diagnostics.thread, diagnostics_thread_proc);
    thread_start(*diagnostics.thread);
}

stop_diagnostics_thread :: () {
    lock(*diagnostics.lock);
    diagnostics.quit = true;
    unlock(*diagnostics.lock);

    signal(*diagnostics.wake);
}

run_diagnostics :: () {
    if server.build_root.count == 0 return;

    lock(*diagnostics.lock);
    diagnostics.pending = true;
    unlock(*diagnostics.lock);

    signal(*diagnostics.wake);
}

#scope_file

diagnostics_thread_proc :: (thread: *Thread) -> s64 {
    while true {
        wait_for(*diagnostics.wake);

        lock(*diagnostics.lock);
        pending := diagnostics.pending;
        quit    := diagnostics.quit;
        diagnostics.pending = false;
        unlock(*diagnostics.lock);

        if quit break;
        if !pending continue;

        run_diagnostics_now();

        reset_temporary_storage();
    }

    return 0;
}

resolve_jai_executable :: () -> string, bool {
    if server.args.jai_path.count == 0 {
        return DEFAULT_JAI_EXE_NAME, true;
    }

    candidates: [3]string;
    candidates[0] = server.args.jai_exe_name;
    candidates[1] = DEFAULT_JAI_EXE_NAME;
    candidates[2] = "jai";

    for candidate: candidates {
        if candidate.count == 0 continue;

        path := join(server.args.jai_path, "bin", candidate, separator="/",, temp);
        if file_exists(path) return path, true;
    }

    return "", false;
}

run_diagnostics_now :: () {
    // Snapshot the config: the main thread may reload it while the compiler runs.
    Config :: struct {
        build_root: string;
        project_root: string;
        intermediate_path: string;
        local_modules: []string;
        jai_exe_path: string;
        jai_exe_found: bool;
    }
    config: Config;
    {
        lock(*server.config_lock);
        defer unlock(*server.config_lock);
        config.build_root = copy_string(server.build_root,, temp);
        config.project_root = copy_string(server.project_root,, temp);
        config.intermediate_path = copy_string(server.intermediate_path,, temp);
        modules := NewArray(server.local_modules.count, string,, temp);
        for server.local_modules modules[it_index] = copy_string(it,, temp);
        config.local_modules = modules;
        exe_path, found := resolve_jai_executable();
        config.jai_exe_path = copy_string(exe_path,, temp);
        config.jai_exe_found = found;
    }

    if config.build_root.count == 0 return;
    build_root_absolute := join(config.project_root, config.build_root, separator="/");
    defer free(build_root_absolute);

    log("Running diagnostics %", build_root_absolute);

    command: [..] string;
    defer array_free(command);

    jai_exe_path, found := config.jai_exe_path, config.jai_exe_found;
    if !found {
        log_error("Diagnostics: could not find the Jai compiler executable in '%/bin' (tried '%', '%' and 'jai').", server.args.jai_path, server.args.jai_exe_name, DEFAULT_JAI_EXE_NAME);
        return;
    }

    array_add(*command, jai_exe_path);
    array_add(*command, build_root_absolute, "-quiet", "-no_color");

    // Use fast x64 backend on supported CPUs.
    if CPU == .X64 {
        array_add(*command, "-x64");
    }

    for local_module_folder: config.local_modules {
        array_add(*command, "-import_dir", local_module_folder);
    }

    array_add(*command, "+jails_diagnostics");

    if config.intermediate_path.count > 0 {
        joined := join(config.project_root, config.intermediate_path, separator="/",, temp);
        normalised := normalize_path(joined,, temp);
        array_add(*command, "-intermediate_path", normalised);
    }

    array_add(*command, "---", "import_dir", server.diagnostics_metaprogram_path);

    progress_token := begin_progress("Jails", tprint("Checking %", config.build_root));
    defer end_progress(progress_token);

    result, output, error, timeout_reached := run_command(..command, working_directory=config.project_root, capture_and_return_output=true, timeout_ms=DIAGNOSTICS_TIMEOUT_MS);
    defer { free(output); free(error); } // Heap strings from run_command; this runs on every save.
    if timeout_reached {
        log_error("Diagnostics: the compiler did not finish within % ms, skipping diagnostics for this run.", DIAGNOSTICS_TIMEOUT_MS);
        return;
    }

    if result.type == .FAILED_TO_LAUNCH {
        log_error("Diagnostics: failed to launch the compiler (%).", command[0]);
        return;
    }

    compiler_output := tprint("%\n%", output, error);
    parsed := parse_compiler_diagnostics(compiler_output);

    if result.exit_code != 0 && parsed.count == 0 {
        log_error("Diagnostics: the compiler failed without a locatable error:\n%", compiler_output);
    }

    publish_compiler_diagnostics(parsed);
}

Compiler_Message :: struct {
    path: string;
    line: int;        // 1-based
    column: int;      // 1-based, bytes
    width: int;       // Number of ^ under the snippet (0 if none).
    severity: LSP_Diagnostic_Severity;
    message: string;
    related: [..]Compiler_Message;
}

// Parses `path:line,column: Error|Warning|Info: message` blocks. Info blocks attach to the
// preceding error/warning as related information. Allocates in temp.
parse_compiler_diagnostics :: (text: string) -> []Compiler_Message {
    push_allocator(temp);

    messages: [..]Compiler_Message;

    // The block a following caret line (`^^^`) belongs to: messages[last_message] itself, or
    // its last related Info when last_related_too is set.
    last_message := -1;
    last_related_too := false;
    awaiting_caret := false;

    lines := split(text, "\n");
    for raw_line: lines {
        line := trim_right(raw_line, "\r");

        header_ok, message := parse_compiler_header(line);
        if header_ok {
            if message.severity == .INFORMATION {
                if last_message < 0 continue;
                array_add(*messages[last_message].related, message);
                last_related_too = true;
            } else {
                array_add(*messages, message);
                last_message = messages.count - 1;
                last_related_too = false;
            }
            awaiting_caret = true;
            continue;
        }

        if !awaiting_caret continue;

        stripped := trim(line);
        if stripped.count > 0 && is_all_carets(stripped) {
            owner := *messages[last_message];
            if last_related_too owner = *owner.related[owner.related.count - 1];
            owner.width = stripped.count;
            awaiting_caret = false;
        }
    }

    // The compiler sometimes reports the same error twice.
    unique: [..]Compiler_Message;
    for message: messages {
        duplicate := false;
        for unique {
            if it.path == message.path && it.line == message.line && it.column == message.column && it.message == message.message {
                duplicate = true;
                break;
            }
        }
        if !duplicate array_add(*unique, message);
    }

    return unique;
}

#scope_file

is_all_carets :: (s: string) -> bool {
    for cast([]u8) s if it != #char "^" return false;
    return true;
}

parse_compiler_header :: (line: string) -> bool, Compiler_Message {
    message: Compiler_Message;

    MARKERS :: string.[": Error: ", ": Warning: ", ": Info: "];
    SEVERITIES :: LSP_Diagnostic_Severity.[.ERROR, .WARNING, .INFORMATION];

    marker_index := -1;
    marker_at := -1;
    for MARKERS {
        index := find_index_from_left(line, it);
        if index >= 0 && (marker_at < 0 || index < marker_at) {
            marker_index = it_index;
            marker_at = index;
        }
    }
    if marker_index < 0 return false, message;

    location := slice(line, 0, marker_at);
    message.message = trim(slice(line, marker_at + MARKERS[marker_index].count, line.count - marker_at - MARKERS[marker_index].count));
    message.severity = SEVERITIES[marker_index];

    // location = path:line,column (the path itself may contain ':' on Windows).
    colon := find_index_from_right(location, #char ":");
    if colon < 0 return false, message;

    line_and_column := split(slice(location, colon + 1, location.count - colon - 1), ",");
    if line_and_column.count < 2 return false, message;

    line_number, line_ok := parse_int(*line_and_column[0]);
    column, column_ok := parse_int(*line_and_column[1]);
    if !line_ok || !column_ok return false, message;

    message.path = normalize_path(replace(slice(location, 0, colon), "//", "/"));
    message.line = line_number;
    message.column = column;
    return true, message;
}

to_lsp_range :: (message: Compiler_Message, file_lines: *Table(string, string)) -> LSP_Range {
    found, content := table_find(file_lines, message.path);
    if !found {
        content = read_entire_file(message.path, log_errors=false,, temp);
        table_set(file_lines, message.path, content);
    }

    line_index := max(message.line - 1, 0);
    line_text := get_line_text(content, line_index);
    start_byte := max(message.column - 1, 0);
    end_byte := start_byte + max(message.width, 1);

    range: LSP_Range;
    range.start.line = xx line_index;
    range.end.line = xx line_index;
    range.start.character = xx byte_column_to_lsp_column(line_text, start_byte);
    range.end.character = xx byte_column_to_lsp_column(line_text, end_byte);
    return range;
}

publish_compiler_diagnostics :: (messages: []Compiler_Message) {
    push_allocator(temp);

    file_contents: Table(string, string);

    Per_File :: struct {
        uri: string;
        diagnostics: [..]LSP_Diagnostic;
    }
    per_file: [..]Per_File;

    for message: messages {
        diagnostic: LSP_Diagnostic;
        diagnostic.range = to_lsp_range(message, *file_contents);
        diagnostic.severity = xx message.severity;
        diagnostic.message = message.message;
        diagnostic.source = "jai";

        if message.related.count > 0 {
            related := NewArray(message.related.count, LSP_Diagnostic_Related_Information);
            for message.related {
                related[it_index].location.uri = path_to_lsp_path(it.path);
                related[it_index].location.range = to_lsp_range(it, *file_contents);
                related[it_index].message = it.message;
            }
            diagnostic.relatedInformation = related;
        }

        uri := path_to_lsp_path(message.path);
        group: *Per_File;
        for * per_file if it.uri == uri { group = it; break; }
        if !group {
            group = array_add(*per_file);
            group.uri = uri;
        }
        array_add(*group.diagnostics, diagnostic);
    }

    for per_file {
        lsp_send(LSP_Client_Message(LSP_Publish_Diagnostics).{
            method = "textDocument/publishDiagnostics",
            params = .{ uri = it.uri, diagnostics = it.diagnostics },
        });
    }

    // Clear files that had diagnostics last time but not now.
    for old: diagnostics.published_uris {
        still := false;
        for per_file if it.uri == old { still = true; break; }
        if still continue;

        lsp_send(LSP_Client_Message(LSP_Publish_Diagnostics).{
            method = "textDocument/publishDiagnostics",
            params = .{ uri = old, diagnostics = LSP_Diagnostic.[] },
        });
    }

    // Remember what we published (heap, survives the temp reset).
    for diagnostics.published_uris free(it,, context.default_allocator);
    array_reset(*diagnostics.published_uris);
    diagnostics.published_uris.allocator = context.default_allocator;
    for per_file array_add(*diagnostics.published_uris, copy_string(it.uri,, context.default_allocator));
}
