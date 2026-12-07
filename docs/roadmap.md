# LSP Feature Roadmap

Plan for filling in the missing LSP functionality, one piece at a time. Each step is
sized to be a single commit (or a small handful) straight to `main`, and each step must
leave the server building, the tests passing, and the editor experience no worse than before.

Mark steps `[x]` as they land. If a step turns out to need re-scoping, edit this file in the
same commit.

## Ground rules for every step

1. Implement the handler in its own file under `server/` (e.g. `server/references.jai`) and
   `#load` it from `server/main.jai`.
2. Add the request/response structs to `server/lsp_interface.jai`.
3. Advertise the capability in `LSP_Result_Initialize` **in the same commit** as the handler.
   Never advertise a capability that isn't implemented.
4. Add the `case "..."` to `handle_request` in `server/main.jai`.
5. Every request **must** get a response, even on failure (`lsp_respond(id, null)` or
   `lsp_respond_with_error`). Silent `return` leaves the client hanging.
6. Add at least one test under `tests/` exercising the happy path and one "nothing here" path.
7. Update the Features list in `readme.md`.

---

## Phase 0 — Foundations

### [x] 0.1 Test harness
There are no tests today; every later step depends on this.
- `tests/run.py`: Python 3, standard library only. Spawns `bin/jails`, speaks JSON-RPC over
  stdio (`Content-Length` framing), sends `initialize` with `rootUri` pointing at a fixture
  project, opens files with `didOpen`, issues requests, and compares results.
- `tests/fixtures/<name>/` small Jai projects (with their own `jails.json` where needed).
- `tests/cases/*.json` (or Python test functions) describing request + expected result.
  Positions in fixtures are marked with a `/*|*/`-style cursor marker the harness strips and
  converts into an LSP position, so tests don't hard-code line/column numbers.
- Log messages (`window/logMessage`) are collected and printed on failure.
- Cover the existing features first (definition, completion, signatureHelp, documentSymbol,
  workspace/symbol) so regressions are caught from now on.
- Diagnostics tests are optional here (they invoke the real compiler and are slow); gate them
  behind a flag.

Landed as `tests/lsp.py` (client, fixtures, `/*|name*/` markers), `tests/run.py` (runner) and
`tests/test_existing.py`. Fixtures are copied to a temp dir with markers stripped, so disk and
editor buffer agree. Found while writing it:
- ~~Inferred-enum completion (`x = .`) only works when nothing is typed after the `.`; with a
  partial name (`.GR|`) it falls back to the generic list.~~ Fixed.
- ~~Go to definition on inferred enum values works in assignments but returns null in typed
  declarations (`c: Color = .BLUE`) and `case .RED`.~~ Fixed before 1.5.
- ~~`didOpen` doesn't re-parse a file already parsed from disk (non-forced `parse_file`), so an
  editor buffer that differs from disk at open time is ignored until the first change.~~ Fixed.
  Fixing it exposed a jaison bug: it decodes `\uD83D\uDE00` surrogate pairs as two CESU-8
  sequences, which then leaked into responses as invalid UTF-8. `repair_surrogate_pairs`
  (positions.jai) fixes document text on didOpen/didChange. Worth reporting upstream.
- A clean build publishes no diagnostics at all (fine for the client, worth knowing in tests).

### [x] 0.2 Protocol robustness
- Respond with `MethodNotFound` (-32601) to unknown *requests* (have an `id`); ignore unknown
  *notifications*.
- Every `json_parse_string` failure path in `handle_request` responds with `InvalidParams`
  (-32602) instead of silently returning.
- Handle the `exit` notification (quit; exit code 0 if `shutdown` was received, else 1).
- Requests received after `shutdown` get `InvalidRequest`.
- Accept and ignore `$/cancelRequest` and `$/setTrace` (requests are handled synchronously, so
  there's nothing to cancel yet).
- Handle `initialized` explicitly (no-op) so it doesn't log as unknown.

Landed with a safety net in `handle_request`: if a handler returns without responding to a
request, it responds `null` and logs an error. Also rejects requests before `initialize`
(`ServerNotInitialized`), answers malformed JSON with `ParseError`, and fixes error codes being
serialized as enum names (jaison writes enums by name, so codes are stored as `s32`).

### [x] 0.3 Position encoding audit
LSP defaults to UTF-16 code-unit columns; `Node.Location` columns come from the lexer (bytes).
- Confirm what `lsp_location_to_node_location` / `node_location_to_lsp_location` and
  `apply_change` in `memory_files.jai` assume.
- Negotiate `positionEncoding: "utf-8"` in `initialize` when the client offers it
  (`general.positionEncodings`); otherwise convert. Add a fixture with non-ASCII text.
- This prevents every later range-returning feature from being subtly wrong.

Landed as `server/positions.jai`. The lexer and compiler both count bytes; the server now
negotiates `utf-8` when offered and otherwise converts with each file's text (kept on
`Program_File.content` / `line_starts`). Edits (`memory_files.jai`), definition ranges and
compiler diagnostics all convert. New code must build LSP ranges with `lsp_range_from_node` /
`node_location_to_lsp_location` and read cursors with `lsp_location_to_node_location`.

---

## Phase 1 — Hover and references (highest value)

### [x] 1.1 Hover (`textDocument/hover`)
`server/hover.jai` is a fully commented-out prototype; `hoverProvider` is commented out.
- Resolve the identifier under the cursor (reuse the logic from `handle_goto`, including dot
  paths via `goto_dot_path_member`/`get_dot_path`, enum inferred values, procedure args).
- Show the declaration's signature using `ast_print` (from `jai_parser/ast_print.jai`) in a
  ```` ```jai ```` code block (MarkupKind markdown).
- For `x := expr` show the resolved type from `get_node_type`.
- Append doc comments: comments in `file.comments` that end on the line(s) directly above the
  declaration (and trailing same-line comments).
- Return `range` covering the hovered identifier.

Landed in `server/hover.jai`, built on `resolve.jai`. Shows the declaration's own source text
(procedure header only; struct/enum bodies capped at 30 lines), `name: Type` for inferred
declarations, and doc comments: contiguous line comments directly above a declaration that
starts its line, or a trailing comment on the same line. Also works on a declaration's name.

### [x] 1.2 Shared "symbol at position" helper
Hover, definition, references, rename and highlight all need "which declaration does the
cursor refer to". Extract this from `goto.jai` into one function, e.g.
`resolve_declaration_at(file, position) -> *Declaration, *Node`, and switch goto + hover to it.
Pure refactor; tests from 0.1 must stay green.

Landed (ahead of 1.1) as `server/resolve.jai`: `resolve_at_position(file, position)` returns
the cursor node, identifier and target declarations; `resolve_identifier(ident)` for an AST
identifier. Go to definition now always returns an array of locations.

### [x] 1.3 Find references (`textDocument/references`)
- Target = `resolve_declaration_at`. If the cursor is on a declaration's name, the target is
  that declaration.
- Candidate files: the target's file plus `get_files_that_use` / `get_files_that_load`
  transitively (for globals), or just the enclosing procedure block (for locals — check with
  `get_node_nearest_block`).
- Walk `file.nodes` for `.IDENTIFIER` nodes whose `name` matches (cheap prefilter), resolve each
  with `get_identifier_decls` / the dot-path resolver, keep those resolving to the target
  pointer.
- Honor `context.includeDeclaration`.
- Restrict to files under `server.project_root` + local modules by default (don't scan the
  whole standard library).
- Add a perf sanity test on a larger fixture (e.g. Jails itself); log timing.

Landed in `server/references.jai` (`find_references`, `reference_search_files`, reused by
highlight/rename). Declarations are compared by name + position because enum members without
values get a fresh synthesized `Declaration` on every lookup. Measured on Jails itself:
`server` (112 refs) in ~4ms, `get_node_type` (21 refs) in ~12ms. Inferred enum values in
typed declarations and `case` were fixed in the resolver before 1.5.

### [x] 1.4 Document highlight (`textDocument/documentHighlight`)
References restricted to the current file. Mark the declaration as `Write` (kind 3), others
`Read` (kind 2). Small step once 1.3 exists.

Landed in `references.jai`. Assignment targets (`x = `, `x += `, `a.b.x = `) are also `Write`.
Found an upstream jai_parser bug: `convert_operator_to_level` has empty `case`s that don't fall
through in Jai, so only `<<<=` gets assignment precedence. We use our own
`is_assignment_operator`. Worth reporting upstream.

### [x] 1.5 Rename (`textDocument/prepareRename`, `textDocument/rename`)
- `prepareRename`: return the identifier range, or an error if the symbol is outside the
  project (standard library / module files) or not a renameable identifier.
- `rename`: references (including declaration) → `WorkspaceEdit` with `changes` keyed by URI.
- Validate the new name is a legal Jai identifier.
- Refuse (error) when any reference is inside a non-project file.

Landed in `server/rename.jai`. Returns `documentChanges` (text edits only); fixed the unused,
non-serializable `LSP_Workspace_Edit`/`LSP_Text_Document_Edit` structs in `lsp_interface.jai`.
`tests/test_rename.py` applies the edits and compiles the renamed fixture (`--slow`). Only as
good as find references: a use the resolver misses keeps the old name.

### [x] 1.6 Go to type definition (`textDocument/typeDefinition`)
Resolve the identifier, run `get_node_type`, unwrap pointers/arrays (`unwrap_pointer`), jump
to the declaration of the resulting struct/enum/union.

Landed in `server/type_definition.jai` (`type_declaration_of`). Enum members don't jump to their
enum yet: unvalued members are synthesized declarations with no parent.

---

## Phase 2 — Cheap AST-only features

### [x] 2.1 Folding ranges (`textDocument/foldingRange`)
Client capability struct already exists (`LSP_Folding_Range_Client_Capabilities`).
- Fold every `Block` spanning more than one line (procedures, structs, enums, if/for/while,
  `#if`, `#run` blocks).
- Fold consecutive line comments and multi-line block comments (`kind: "comment"`).
- Fold runs of consecutive `#import`/`#load` lines (`kind: "imports"`).

Landed in `server/folding.jai`. Built with jaison's generic `JSON_Value` so `kind` can be omitted
for code (a null pointer would serialize as `"kind": null`).

### [x] 2.2 Selection range (`textDocument/selectionRange`)
Struct already exists (`LSP_Selection_Range_Client_Capabilities`). For each position, node at
location → chain of `parent` ranges, deduplicating identical ranges.

### [x] 2.3 Document links (`textDocument/documentLink`)
Make `#import "X"` and `#load "file.jai"` strings clickable, reusing
`get_module_import_path` and the load resolution from `goto.jai`.

### [x] 2.4 Semantic tokens (`textDocument/semanticTokens/full`)
Stub is commented out in the capabilities.
- Legend: namespace (module alias), type, struct, enum, enumMember, parameter, variable,
  property, function, macro (`#expand`), keyword; modifiers: declaration, readonly (constants
  `::`), deprecated, defaultLibrary (from jai install path).
- Walk identifiers, classify by resolved declaration's expression kind. Identifiers that don't
  resolve get no token (TextMate fallback).
- Delta-encoded output; implement `full` only first, `range` later if it's slow.

Landed in `server/semantic_tokens.jai`. ~0.1s for the 1.9k-line `program.jai` and 0.07s for
the 3.8k-line `jai_parser/parser.jai`, so `range`/`delta` aren't needed yet.

---

## Phase 3 — Diagnostics quality

### [x] 3.1 Severity and related information
`diagnostics.jai:190` hard-codes ERROR.
- Inspect what `metaprogram/jails_diagnostics.jai` receives from the compiler (`Message_Error`
  and friends) and forward warnings as WARNING.
- Forward secondary locations ("...here is the previous declaration") as
  `relatedInformation`.
- Clear diagnostics for files that no longer have errors (verify current behavior around
  `previously_errored_file` handles multiple files).

Landed: the compiler output is parsed in full (`parse_compiler_diagnostics`). Every
`Error`/`Warning` becomes a diagnostic (duplicates merged), and `Info` blocks become
`relatedInformation`. Diagnostics are grouped per file, and files that no longer have errors
are cleared after the build instead of before it, so the editor no longer flickers. Warnings
are parsed, but no test produces one yet.

### [x] 3.2 Watched files and config reload
- Register for `workspace/didChangeWatchedFiles` on `**/*.jai` and `jails.json`
  (dynamic registration via `client/registerCapability` if the client supports it).
- Re-parse changed `.jai` files not open in the editor (memory files take precedence).
- On `jails.json` change, reload config (`load_config_file`), re-parse roots.
- Handle `workspace/didChangeConfiguration` as a trigger for the same reload.

Landed in `server/watched_files.jai` plus `load_project()` in `main.jai`, which initialize now
uses too. Config fields are guarded by `server.config_lock`, and the diagnostics thread works
from a snapshot. Responses to our own requests (no `method`) are ignored in `handle_request`.
Newly created files that nothing loads yet are left alone until a loader changes.

### [x] 3.3 Progress reporting
Use `window/workDoneProgress/create` + `$/progress` around the initial parse/analyze in
`initialize` (or right after) and around each diagnostics build, if the client supports
`window.workDoneProgress`.

Landed for diagnostics builds only (`begin_progress`/`end_progress` in `diagnostics.jai`). The
diagnostics thread creates a fresh token per build and waits up to 2s for the client to
acknowledge it before reporting. The initial parse happens inside `initialize`, before the
server is allowed to send requests, so it has no progress.

### [-] 3.4 Diagnostics while typing (deferred)
Syntax errors on `didChange` need the parser in `modules/jai_parser` to collect errors instead
of calling `log_error`. The submodule now tracks the fork `hgranthorner/jai_parser`, so this is
unblocked.

---

## Phase 4 — Richer intelligence

### [x] 4.1 Inlay hints (`textDocument/inlayHint`)
- Type hints after `name :=` declarations whose type isn't spelled out (use `get_node_type` +
  `ast_print`; skip when the expression is a literal struct/cast making the type obvious).
- Parameter-name hints at call sites for literal arguments (optional; off by default via
  `jails.json` option `inlay_hints.parameter_names`).
- Only compute for the requested range.

Landed in `server/inlay_hints.jai`: type hints, plus parameter-name hints for literal
arguments behind `inlay_hints_parameter_names` in `jails.json`. Ambiguous overloads are skipped. Added
`inferred_type_name` (in `hover.jai`), because `get_path_type` returns null for members of
builtin type (`other.health` with `health: int`). It's shared with hover.

### [x] 4.2 Multiple definition results / overloads
When an identifier resolves to several procedure declarations, try
`get_best_overload_for_procedure_call`; if it can't decide, return all locations
(array of `Location`) so the editor shows a picker.

Landed in `resolve_procedure_call`: each overload is scored by how many leading argument types
match. A unique best is returned alone, otherwise all tied overloads are returned. Hover lists
every candidate signature. References count an ambiguous call as a use of each candidate.

### [x] 4.3 Completion polish
- [x] Implement `completionItem/resolve` with `detail` (signature via `ast_print`) and
  `documentation` (doc comments, reusing hover's comment lookup). Items carry `data`
  {file, line, column} of the declaration; resolve reuses `hover_code`/`doc_comment_for`.
- [x] Revive the commented-out named-argument completion in `completition.jai`. Offers
  `name = ` for parameters the call hasn't named yet, listed before the regular completions.
- [x] Built-in procedures (`size_of`, `type_of`, `type_info`, `cast`, …) from `todo.md`, plus
  missing keywords (`while`, `defer`, `xx`, `ifx`, `null`, …).

### [x] 4.4 Code actions (`textDocument/codeAction`)
Start with one quick fix: for a compiler "undeclared identifier" diagnostic, search known
modules (`server.files` from the jai install + local modules) for a matching top-level
declaration and offer `#import "Module";` inserted after the last existing import.

Landed in `server/code_action.jai`. Unimported modules aren't parsed, so a name→module index is
built lazily (~0.5s, once) by scanning module files for column-0 `name ::` lines outside
`#scope_file`/`#scope_module`. It's rebuilt after a config reload. Up to 5 suggestions per
diagnostic. The slow test applies the fix and compiles.

### [x] 4.5 Call hierarchy
`textDocument/prepareCallHierarchy`, `callHierarchy/incomingCalls` (references whose parent is
a `Procedure_Call`, grouped by enclosing procedure), `callHierarchy/outgoingCalls`
(`Procedure_Call` nodes within the procedure body).

---

## Resolver fixes found along the way

- [x] **Non-deterministic name lookup.** `linked_files` was built by iterating the `server.files`
  hash table, so when a name had several declarations (e.g. a local `identity` and Math's), the
  pick depended on hash order. That changes with the project path. Linked files are now sorted
  (the file itself, then loads, then imports, by path).
- [x] **Locals didn't shadow globals.** Enclosing-scope declarations were appended after globals,
  and most callers take `decls[0]`. Locals now come first, and resolution returns only the
  nearest local.
- [x] **`skip_using` leak.** `add_decls_from_using` returned early without restoring the global,
  so after one failed `using` lookup that `using` was ignored for the rest of the session.
- [x] **Polymorphic return types.** `New(Entity)` (`($T: Type) -> *T`) and `identity(e)`
  (`(x: $T) -> T`) now resolve to the bound type (`substitute_type_parameter`). Hover and inlay
  hints keep pointers (`*Entity`) via `pointer_depth`.
- [x] Hover on loop variables (`it`, `for name: names`) shows the element type.

## Performance and memory pass

- [x] Compact JSON (`lsp_send`): responses were pretty-printed, 1.3-2.8x larger.
- [x] Completion lists over 500 candidates are filtered on the server by the typed word (prefix,
  then fuzzy) and sent as `isIncomplete`. In this repo: 13k items / 5.8MB -> <=500 / ~150KB.
- [x] Leaks: compiler output per diagnostics run, `parse_file` path per keystroke,
  memory-file keys, module index strings.
- [x] Static `#if` over `OS`/`CPU` (`is_statically_active`): imports/loads in branches that can't
  be taken on this platform aren't parsed or linked. Jails' startup RSS went 295MB -> 237MB, and
  `Windows` declarations no longer show up on macOS. Imports are now parsed after their file
  (`pending_parses`), once enclosing `#if`s are complete.
- [x] Named global lookups are cached until the next parse/analysis (`global_decls_cache`).
  Semantic tokens after an edit: 145 -> 85ms on `program.jai`; repeat requests ~30ms.
- [x] A jails.json reload no longer allocates the config in request temp storage.
- [x] Nested calls were exponential in depth after overload selection and `$T` binding started
  resolving every argument (16 levels of a 3-way overload: 76s). Call types are now cached for
  the rest of the message when resolved without instance/`$T` bindings (`call_type_cache`):
  0.1ms.
- [x] `get_file_links` ran with the file's analysis pool as the allocator, so the search's
  scratch arrays (freed into a pool: no-op) piled up until the next re-analysis. Scratch now
  goes in temp. Steady-state footprint editing `program.jai`: 114 -> 109MB.
- [x] Linked files: `get_file_links` searched once per (file, candidate) pair, and
  `parse_file` searched once per project file for dependents, on every parse. Now a `File_Graph`
  is built once per analysis pass: each starting file is walked once (`reach_from`, cached),
  linked files come out already ordered (files pre-sorted by path, no per-file sort), and
  dependents of everything re-parsed are found by one reverse walk (`get_dependents`, in
  `analyze_files` via `server.files_changed`). Same results as before (verified by running both
  side by side over the tests, smoke runs and a synthetic project). Synthetic project, release
  build:

  | files | load before | load after | module edit before | after |
  |---|---|---|---|---|
  | 386 | 2.7s | 0.04s | 330ms | 3.6ms |
  | 831 | 32s | 0.06s | (minutes) | 8ms |
  | 1661 | (minutes) | 0.11s | (minutes) | 17ms |
- [x] Found on the synthetic project: `#import` completion kept `File_Visit_Info` strings that
  `visit_files` reuses, so with many local modules labels became garbage (invalid UTF-8 that
  broke the client). Copied now.
- Checked (release build, Dec 2026): no growth over 400 edit rounds on a copy of Jails (footprint
  flat after warm-up); smoke run of 26.9k requests with none over 50ms; after an edit,
  re-analysis ~4ms, semantic tokens ~12ms, completion ~2ms on `program.jai`; initialize plus
  parsing Basic/Compiler/Hash_Table/String ~30-120ms.
- [ ] Lexer memory (upstream, see `docs/upstream_issues.md`): ~55-75 bytes retained per source
  byte. This is the bulk of the remaining memory.

## Jai beta 0.3.001 (first-class scopes)

`modules/jai_parser` now points at the fork `hgranthorner/jai_parser`, so parser changes are
possible.

- [x] Parser updated to upstream (dotless array literals, `s32` token positions) plus the 0.3.001
  syntax: `#scope_current/caller/ident/arguments/returns/constants/body/parent/make`
  (`Directive_Get_Scope`), `#scope_bind(s)(names)` (`Directive_Scope_Bind`), `defer,scope(s)`,
  `push_context,defer_pop(s)`, `return,invoker`, and `#compiler "name"`. The stdlib (Basic,
  Hash_Table, ...) parses without errors again.
- [x] Jails' own backticked `defer` (`enter_resolve`) moved to `defer,scope(#scope_caller)`.
- [x] Navigation, hover and references work inside the new syntax (names in `#scope_ident(x)`,
  `#scope_bind(s)(a, b)`, `defer,scope(s)`, `#insert,scope(s)`). `Scope` is a builtin type
  (semantic tokens, completion), and hover prints `#scope_caller` defaults.
- [x] for_expansion loop variables: `for x` over a struct finds the matching `for_expansion` (or
  the `for :name` expander) and types `it`/`it_index` from what it binds, via
  `#scope_bind(iterators)(it, it_index)` or backticked `` `it := ...`` (`find_for_expansion`,
  `get_expansion_iterators`, cleared with `global_decls_cache`). `for *` picks the
  `#if flags & .POINTER` branch that takes an address.
- [x] Along the way: range loop variables (`for i: 0..n`) are `s64`, and hover infers
  `x := list.names[i]` / `names[i]` when the element type is builtin.
- [x] `for table` over `Hash_Table` (`it: Entity`, `it_index: string`, `for *` gives
  `*Entity`), via polymorphic struct instances below.

## Jai beta 0.3.002 (using a Scope)

- [x] Parser: `return,macro_constant x` sets `Return.macro_constant` (it parsed as returning two
  values, `macro_constant` and `x`). The CHANGELOG's one-list `#scope_bind(scope, x)` is a typo;
  the compiler only accepts `#scope_bind(scope)(x)`.
- [x] `using Macro();` where the macro ends in `return,macro_constant scope;` (and `using s;` with
  `s :: #scope_make(...)`) brings in the names bound with `#scope_bind(s)(...)`: definition,
  hover and completion on `state` after Simp's `using CheckInit();`. Unbound macro locals stay
  hidden (`using_scope_declaration`, `get_scope_bound_declarations`).
- [x] Found by a smoke run on Simp: a struct `using` member of an unresolvable type
  (`using specific: Texture_Platform_Specific` without the backend loaded) recursed to the depth
  limit on every sibling lookup and logged errors. Using members being expanded are now skipped
  if reached again (`begin_expanding_using_member`).

## Polymorphic struct parameters

- [x] Members typed with a struct parameter resolve to the instantiation's argument:
  `pair.second` with `pair: Pair(string, Entity)` is an `Entity`. `Table(string, int)` resolves to
  a copy of the `Table` Struct node registered in `struct_instances` with its call; members of an
  instance are resolved with its bindings active (`active_bindings`, `member_type`), and a name
  resolving to a parameter of a bound struct continues with the argument (positional, named, or
  the default). Instances live in temp and are reset after every message.
- [x] Structs nested in a bound struct (`Table.Entry`, `Pool.Slot`) are instances too; nested
  structs can now see the enclosing struct's parameters at all (constants-only lookups used to
  skip struct nodes).
- [x] Aliases (`Entity_Pool :: Pool(Entity)`) and `$T/Table` parameters (via the restriction).
- [x] Return types through a parameter's members: `table_find_pointer` returns
  `*table.Value_Type`, which resolves on the call argument's type (`substitute_parameter_path`).
- [x] Identity checks (`find_for_expansion`, method-style completion) compare `declared_struct`.
- [x] Polymorphic procedures: a call's return type binds the procedure's `$T`s by matching each
  parameter's declared type against the argument's type (`bind_procedure_parameters`,
  `active_params`): `$T: Type`, `x: $T`, `[] $T` / `*[..] $T` (any array kind), and
  `Pool($T)` / `Pair($A, $B)` against instances. Return types `*T`, `[] T`, `[N] T` and `Pool(T)`
  resolve; instances made under bound names remember them. Covers Basic's `array_add`, `peek`,
  `peek_pointer`, `pop`, `array_copy`.
- [x] Type resolution picks the called overload by arity, then leading argument types
  (`select_overload_for_call`), instead of the first declaration; `x[i]` resolves to the
  element; a call at the start of a dot path resolves through the call (`f(x).member`).
- [x] Instances display their arguments: `Pool(Entity)`; aliases keep their name
  (`Entity_Pool`), nested structs theirs (`Slot`); arrays of resolved elements print
  (`[1]Entity`).

## Next candidates

Phases 0–4 are done except 3.4. Possible next steps, roughly by value:

- **Report upstream bugs**: written up, ready to file, in `docs/upstream_issues.md` (lexer
  memory, `convert_operator_to_level`, jaison surrogate pairs).
- **3.4 diagnostics while typing**: needs the parser to collect errors instead of logging them
  (possible now that `jai_parser` is our fork).
- ~~**`using` modifiers**~~ `only`/`except` are done (`apply_using_filter`, `using_hides`); `map` and global-scope `using` remain.
- ~~**Method-style completion**~~ Done: after `x.` on a struct, procedures whose first parameter
  is that struct (or a pointer to it) are offered. Accepting inserts `foo(x, …)` and an
  `additionalTextEdits` entry deletes `x.`, adding `*`/`.*` as needed. Capped at 50 items.
- **Polymorphic gaps**: `x: $T` given `*e` binds `T` without the pointer (get_node_type drops
  pointer levels); `$T` used only inside another parameter's default isn't bound.
- **Pointers in the type model**: `get_node_type` drops pointer levels, so hover/inlay hints
  recompute them with `pointer_depth`. (Completion offers `*` after `ptr.` via `path_is_pointer`.)
- **Performance**: each file still stores its full linked-file list, so a project where every
  file sees every other holds N² entries (1661 files: ~2.7M, ~43MB). Parsing big imports is
  ~100ms in a release build (it was ~1-2s in older notes, likely debug).

## Out of scope for now
- **Formatting** — needs a real Jai formatter; not something to bolt on here.
- **Code lens, type hierarchy, pull diagnostics, multi-root workspaces** — revisit after Phase 4.
- **Language gaps from `todo.md`** (polymorphic types, `context`, struct literals, `using` on
  modules / modifiers, compound declarations) — tracked in `todo.md`; tackle opportunistically
  when a roadmap step's test exposes one.
