// Keep the model in sync with changes made outside the editor (git checkout, codegen, ...).

LSP_Did_Change_Watched_Files :: struct {
    using request: LSP_Request_Message;
    params: struct {
        changes: []struct {
            uri: string;
            type: s32; // 1 = Created, 2 = Changed, 3 = Deleted
        };
    };
}

FILE_CHANGE_DELETED :: 3;

register_file_watchers :: () {
    Watcher :: struct {
        globPattern: string;
    }

    Registration :: struct {
        id := "jails-watched-files";
        method := "workspace/didChangeWatchedFiles";
        registerOptions: struct {
            watchers: []Watcher;
        };
    }

    Register_Request :: struct {
        using base: LSP_Message;
        id := "jails-register-watched-files";
        method := "client/registerCapability";
        params: struct {
            registrations: []Registration;
        };
    }

    watchers := Watcher.[.{"**/*.jai"}, .{"**/jails.json"}];
    registrations: [1]Registration;
    registrations[0].registerOptions.watchers = watchers;

    message: Register_Request;
    message.params.registrations = registrations;
    lsp_send(message);
}

reload_project :: () {
    // Config and roots outlive the request (and are read by the diagnostics thread), so never
    // allocate them in the caller's temp storage.
    push_allocator(context.default_allocator);
    log("Reloading project configuration.");
    load_project();
    invalidate_module_index();
    run_diagnostics();
}

handle_did_change_watched_files :: (notification: LSP_Did_Change_Watched_Files) {
    push_allocator(temp);

    changed_any := false;

    for change: notification.params.changes {
        path := normalize_path(change.uri);

        if ends_with(path, "/jails.json") {
            if path == tprint("%/jails.json", server.project_root) {
                reload_project();
            }
            continue;
        }

        if !ends_with(path, ".jai") continue;

        // Open documents are owned by the editor (didChange); ignore disk changes for them.
        _, is_open := get_memory_file(path);
        if is_open continue;

        file := get_file(path);
        if !file continue; // Not part of the program (yet); it's picked up when something loads it.

        if change.type == FILE_CHANGE_DELETED {
            reset_file(file);
            array_add_if_unique(*server.files_to_be_analyzed, file);
            array_add_if_unique(*server.files_changed, file); // Its dependents get re-analyzed.
        } else {
            parse_file(path, true);
        }

        changed_any = true;
    }

    if changed_any {
        analyze_files();
        run_diagnostics();
    }
}
