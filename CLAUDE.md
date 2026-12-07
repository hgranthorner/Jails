# Jails — Jai Language Server

Jails is an LSP server for Jai, written in Jai. It parses Jai source with its own parser
(`modules/jai_parser`) for navigation and completion, and runs the real compiler via a
metaprogram for diagnostics.

The current work plan is in **`docs/roadmap.md`**. Work through it one step at a time and tick
off steps as they land.

## Jai toolchain

- The compiler and standard library live at **`$HOME/.local/opt/jai`** (`bin/`, `modules/`,
  `examples/`, `how_to/`). `jai` is on `PATH`.
- Read `$HOME/.local/opt/jai/how_to/` and `examples/` for language questions. Read the stdlib
  source in `$HOME/.local/opt/jai/modules/` (e.g. `Basic`, `String`, `Hash_Table`, `Compiler`)
  rather than guessing at an API.
- Jai looks a lot like Odin, but don't assume Odin semantics. Check how-tos or existing code.

## Build and run

```sh
jai build.jai                 # debug build -> bin/jails (~2s)
jai build.jai - -release      # optimized build -> dist/jails (never replaces bin/jails)
jai build.jai - -very-debug   # extra checks
jai build.jai - -vscode       # build + launch VS Code with the dev extension (macOS/Windows)
```

- Build after every change. A clean build has no errors. Treat new warnings as failures.
- Tests: `python3 tests/run.py` (builds first, stdlib only, ~15s with `--slow`). Flags:
  `-k <substr>`, `--slow` (also runs tests that invoke the real compiler), `--no-build`,
  `-v` (dump server logs), `-j N` (parallel groups; `-j 1` runs serially). Run `--slow` before
  every commit.
- Writing tests: add `@test("<fixture>")` functions to `tests/test_*.py`. Fixtures are small
  Jai projects in `tests/fixtures/<name>/`. Mark cursor positions with `/*|name*/` and get them
  with `s.at("main.jai", "name")`. Tests that edit documents (`s.edit`) or write fixture files
  need `fresh=True`. Tests sharing a fixture's session run in order; everything else runs in
  parallel, so don't rely on other tests' side effects.
  Assert on the text a returned range covers (`s.text_at(rel, range)`), not raw line numbers.
- Smoke test on a real project: `python3 tests/smoke.py <dir>` opens every `.jai` file and fires
  every request type at random positions, then reports crashes, error logs and slow requests.
  Point it at a copy: the diagnostics build runs the project's build program.
- The server talks JSON-RPC on stdin/stdout. To poke it by hand, pipe `Content-Length`-framed
  messages into `bin/jails`.

## Layout

```
server/
  main.jai            entry point, Server struct, config loading, handle_request dispatch
  lsp_interface.jai   LSP message structs, LSP_Result_Initialize (capabilities), lsp_send/
                      lsp_respond/lsp_respond_with_error, lsp_log
  rpc.jai             stdin reading / Content-Length framing
  positions.jai       byte columns <-> LSP columns (UTF-16 / UTF-8), line lookup
  program.jai         Program_File, parse_file, analyze_files, name/type resolution
                      (get_declarations, get_identifier_decls, get_node_type, get_dot_path, ...)
  resolve.jai         what the identifier at a position refers to (shared by goto/hover/...)
  goto.jai            textDocument/definition
  completition.jai    textDocument/completion   (sic, the filename is misspelled; leave it)
  signature_help.jai  textDocument/signatureHelp
  symbols.jai         documentSymbol, workspace/symbol
  hover.jai           textDocument/hover (+ inferred_type_name, type_to_string,
                      location_source_text, doc comment lookup)
  references.jai      references + documentHighlight (find_references, same_declaration)
  rename.jai          prepareRename / rename
  type_definition.jai textDocument/typeDefinition
  folding.jai         textDocument/foldingRange
  selection_range.jai textDocument/selectionRange
  document_link.jai   textDocument/documentLink
  semantic_tokens.jai textDocument/semanticTokens/full
  watched_files.jai   didChangeWatchedFiles, config reload, client/registerCapability
  inlay_hints.jai     textDocument/inlayHint (inferred types, optional parameter names)
  call_hierarchy.jai  prepareCallHierarchy, incoming/outgoing calls
  code_action.jai     quick fix: add missing #import (lazy module export index)
  diagnostics.jai     background thread that runs the compiler, publishDiagnostics
  memory_files.jai    in-memory contents of open documents (didOpen/didChange)
metaprogram/jails_diagnostics.jai   compiler metaprogram used for diagnostics
modules/              git submodules: jai_parser, jaison (JSON), unicode_utils
vscode_extension/     thin VS Code client (TypeScript)
docs/roadmap.md       feature plan (all phases done; see "Next candidates")
docs/upstream_issues.md  bugs in the submodules, written up to file upstream
tests/                harness (lsp.py), runner (run.py), smoke.py, fixtures/
todo.md               older language-support todo list
```

## How it works

- **Request flow**: `main` loop → `read_message_from_stdin` → parse as `LSP_Request_Message`
  → `handle_request` switches on `method` → re-parses the raw body into the specific struct
  with `json_parse_string(raw, T,, temp)` → handler calls `lsp_respond(id, result)`.
  `reset_temporary_storage()` runs after every message.
- **Files**: `server.files` maps normalized absolute path → `*Program_File`. Each file has
  `nodes` (flat list of every AST node), `declarations` (name → decl), `comments`,
  `global_block`, `imports`/`loads`, and `linked_files` (what's visible from it, computed by
  `analyze_files`).
- **Memory**: each `Program_File` owns an `ast_pool` (reset on re-parse) and an
  `analysis_pool` (reset on re-analysis). Request handlers should `push_allocator(temp)` and
  never keep pointers into temp past the request. Don't store AST pointers across a re-parse
  of that file.
- **Re-parse**: `didOpen`/`didChange` update the memory file, then `parse_file(path, true)` +
  `analyze_files()`. Dependents of a changed file are queued for re-analysis automatically.
  Name lookup order is deterministic: enclosing scopes first, then linked files (the file
  itself, then loads, then imports, sorted by path). `context` resolves to a synthesized struct
  (`get_context_struct`).
- **Diagnostics** run on a separate thread (`diagnostics.jai`). Anything shared with it needs
  the existing locks. `lsp_send` is already guarded by `stdout_lock`. Config fields
  (`roots`, `build_root`, `local_modules`, ...) are written under `server.config_lock`, and the
  thread snapshots them at the start of each run.
- **Project setup** lives in `load_project()` (config + roots + analyze), used by initialize and
  by config reloads.
- **Locations**: `Node.Location` is `{l0, c0, l1, c1, file}`, zero-based, columns in **bytes**.
  LSP columns are UTF-16 units unless `utf-8` was negotiated. Never copy columns across that
  boundary by hand. Use `server/positions.jai`: `lsp_location_to_node_location`,
  `node_location_to_lsp_location`, `lsp_range_from_node`. Off the main thread (diagnostics),
  use `byte_column_to_lsp_column` with the line text instead of `server.files`. Find nodes with
  `get_node_by_location(file, loc, kind_filter)`.
- **Global containers must pin their allocator.** A `Table`/`[..]` takes its allocator from
  `context` on first use, and many handlers run under `push_allocator(temp)`, which is reset
  after every message. Set `.allocator = context.default_allocator` (or push it) for anything
  that outlives the request (see `global_decls_cache`, `reload_project`).
- **Caches holding AST pointers** must be cleared when files are re-parsed:
  `clear_global_decls_cache` runs in `parse_file` and `analyze_files`.
- **Comparing declarations**: use `same_declaration(a, b)`, not `==`. Some lookups synthesize
  a new `Declaration` each time (enum members without values).
- **jaison and `\u` escapes**: surrogate pairs decode to invalid UTF-8 (CESU-8). Text from
  the client that may contain them (document contents) must go through
  `repair_surrogate_pairs`. Tests send raw UTF-8 by default. Use the session option
  `ensure_ascii=True` to test escaped input.
- **Reserved words** like `context` can't be field names. Use another name with
  `@JsonName(context)`.
- **Printing AST**: `ast_print(*builder, node)` from `jai_parser/ast_print.jai`.

## Rules

- **Never write to stdout** except through `lsp_send`. Stdout is the protocol channel, and a
  stray `print` corrupts the stream. Use `log` / `log_error`, which become
  `window/logMessage`.
- **Every request gets a response**, including on parse failure or "nothing found"
  (`lsp_respond(id, null)`, `lsp_respond_error(id, code, msg)`, or `respond_invalid_params`).
  Notifications get none. `handle_request` falls back to replying `null` and logs an error if a
  handler forgets. Don't rely on that.
- jaison serializes enums **by name**. Any enum that must be a number on the wire (error codes,
  `kind`s, severities) needs to be stored as an integer type in the LSP struct.
- Advertise a capability in `LSP_Result_Initialize` only in the same change that implements it.
- Optional LSP fields: jaison writes a null pointer as `null`, it never omits fields. Where the
  spec needs a field left out (e.g. `FoldingRange.kind`), build the response from jaison's
  generic `JSON_Value`/`JSON_Object` (see `folding.jai`).
- New features go in their own `server/<feature>.jai`, `#load`ed from `main.jai`. Reuse the
  resolution helpers in `program.jai` instead of writing new lookups.
- **Don't modify `modules/*` submodules**, except `jai_parser`. jaison, unicode_utils and tracy
  track upstream repos we can't push to. `jai_parser` tracks the fork
  `hgranthorner/jai_parser` (upstream is `SogoCZE/jai_parser`, set as the `upstream` remote).
  Parser changes are committed in the submodule on its `main` and pushed to the fork, then the
  submodule pointer is bumped in the Jails commit that needs them. Push only when the user asks.
- Style: 4-space indent, LF, trailing newline (`.editorconfig`). Match the surrounding code:
  `snake_case` procs, `Title_Case` types, `LSP_` prefix for protocol structs.
- Don't bump `VERSION` in `main.jai` unless asked.

## Git workflow

- Commit **directly to `main`**. No branches or PRs.
- Gate commits on the test runner's exit code (`python3 tests/run.py --slow && git commit ...`),
  never on piped output: `... | tail` swallows the failure.
- One roadmap step per commit (split big steps into a few coherent commits). Each commit must
  build and pass the tests.
- In the same commit: tick the step in `docs/roadmap.md` and update the Features list in
  `readme.md` when user-visible behavior changes.
- Commit message: short imperative summary naming the LSP feature, e.g.
  `Add textDocument/references`.
- Push only when the user asks.
