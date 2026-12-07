# Jails
Jails is an experimental language server for the Jai programming language.

> **This is a fork of [SogoCZE/Jails](https://github.com/SogoCZE/Jails).** All of the changes in
> this fork since commit `42fa76c` were written by an AI (Claude, via Claude Code), at the
> direction of the fork's maintainer. The original authors have not reviewed them. For the
> original project, its releases and its VS Code Marketplace extension, see the upstream repository.

## Features
From the original project:
- Go to definition
- Autocomplete for available symbols (types, procedures etc)
- Signature help for procedure calls
- Error reporting from the compiler

Added in this fork:
- Hover with declaration signatures, inferred types and doc comments
- Find references
- Document highlight (read/write occurrences of the symbol under the cursor)
- Rename (project symbols only)
- Go to type definition
- Folding ranges (blocks, comments, imports)
- Selection range (expand/shrink selection)
- Clickable `#import` / `#load` links
- Semantic highlighting (types, procedures, parameters, members, enum values, modules)
- Inlay hints with inferred types for `x := ...` (and optional parameter names)
- Call hierarchy (incoming / outgoing calls)
- Quick fix: add the missing `#import` for an undeclared identifier
- Polymorphic structs: members typed with a struct parameter resolve to the instantiation's
  argument (`pair.second` on `Pair(string, Entity)`, nested structs, aliases, `for table` over a
  `Hash_Table`, `table_find_pointer` returning `*Value_Type`), polymorphic procedures
  (`array_add(*a) -> *T`, `peek`, `(p: *Pool($T)) -> *T`, `-> Pool(T)`), and hover shows
  instances with their arguments (`Pool(Entity)`)
- Jai beta 0.3.002: `return,macro_constant`, and `using Macro();` brings the names the macro
  binds into its returned Scope into the caller
- Jai beta 0.3.001 scopes: the `#scope_*` directives, `#scope_bind`, `defer,scope(...)`,
  `push_context,defer_pop(...)` and `return,invoker` parse, and loop variables of
  `for_expansion`s are typed from what they bind (`#scope_bind(iterators)(it, it_index)` or
  backticked `` `it ``)
- Picks up file changes made outside the editor and reloads `jails.json` when it changes
- Richer completion: signatures and docs, named arguments, struct literal members, `context`,
  method-style calls (`x.foo` → `foo(x, …)`), and filtering of very large result lists
- All compiler errors are reported (not just the first), with related locations, plus progress
  while the compiler runs
- Works without a `jails.json` by detecting the project's roots and build metaprogram

Other changes in this fork:
- Protocol fixes: every request gets a response, and columns are converted correctly between
  bytes and UTF-16 (or UTF-8 when the editor supports it), so non-ASCII text lines up
- Name resolution fixes: locals shadow globals, lookups are deterministic, polymorphic return
  types, struct constants, `using` with `only`/`except`, untyped struct literals
- Imports and loads in `#if OS == ...` / `#if CPU == ...` branches that can't be taken on the
  current machine are skipped
- Memory and performance: leak fixes, compact JSON responses, cached name lookups (see
  [`docs/roadmap.md`](docs/roadmap.md))
- A test suite (`tests/`) and a smoke test for real projects
- Bugs found in the submodules are written up in [`docs/upstream_issues.md`](docs/upstream_issues.md)

In the future, the language server will support all other basic stuff you would get from any other LSP. Also, the plan is to support some specific Jai features from an editor support perspective like for example macro evaluation inside the editor etc.


## Usage
Be aware that this language server is still pretty much unstable... Nonetheless, it can be quite useful even in this early stage of development.

### Requirements
- You need to have a **Jai compiler in your path**. The language server searches for the compiler with `whereis` on Mac, Linux and `where` on Windows. You can also specify the path to your jai installation with a command line argument to Jails e.g. `-jai_path /path/to/jai`. Note that this is the path to the root of the installation, the actual compiler binary should be in `bin/` at that location.
- Without a [`jails.json` config file](#config-file), Jails uses the file with `main ::` (preferring `main.jai`) and a `build.jai`/`first.jai` metaprogram at the project root as roots, and builds through the metaprogram for diagnostics. Add a config if your project needs something else.

### When using a custom Build program
By default, Jails does not generate any output files, however, when using a custom build program it will output whatever your build program is set to. In that case, you should disable the output on your own, by combining `JAILS_DIAGNOSTICS_BUILD` with `#exists` to detect if it is build by the LSP.
```odin
#if #exists(JAILS_DIAGNOSTICS_BUILD) options.output_type = .NO_OUTPUT;
```

If you happen to have more than one layer of meta programms triggering, you can do the following:

```odin
default_metaprogram_command_lind := get_build_options(1).compile_time_command_line;
found, index := array_find(default_metaprogram_command_lind, "jails_diagnostics");
if found  child_options.output_type = .NO_OUTPUT;
```

### Cloning
This repo uses git submodules. Clone it using `git clone --recurse-submodules`.

### Building
Compile the release version of the server with `jai build.jai - -release`. The binary is written to `dist/` (debug builds, `jai build.jai`, go to `bin/`, so rebuilding or running the tests never replaces the release binary your editor uses).

### VS Code
Jails for VS Code can be downloaded from [VS Code Marketplace](https://marketplace.visualstudio.com/items?itemName=ApparentlyStudio.jails) or you can build it yourself. The Marketplace extension ships the original upstream server, not this fork; build it yourself to get the changes here. The prebuilt version supports x64 Windows and ARM64 MacOS at the moment.

#### Manual build

1. Make sure this repo is your working directory (e.g. `cd Jails`).
2. Run `npm install --global @vscode/vsce` to install the Visual Studio Code Extension Manager.
3. Run `jai build.jai - -release` to build the binary (into `dist/`, which the pack scripts copy from).
4. Run `cd vscode_extension` to enter the subdirectory `vscode_extension`.
5. Run `npm install` to install npm dependencies.
6. Run `npm run compile` to generate an extension bundle.
7. Run `npm run pack:<platform>` (mac, linux, windows) to pack the bundle into a file called something like `jails-x.x.x.vsix`.
8. Run `code --install-extension jails-x.x.x.vsix` to install the extension in VS Code.

### Config file
You can create a config file `jails.json` inside your project root to specify:
- `roots` (`main.jai`, `build.jai`) - this is used to set up files that are being parsed on init - you don't need to set this but it will improve your experience.
- `local modules` (`modules`) - this tells the language server to also search for modules in these folders.
- `build_root` - entry file for compiling (currently used for running compiler diagnostics - errors in the editor)
- `intermediate_path` - path where the compiler will store intermediate files (like added strings etc) while running trough Jails diagnostics (error reporting). Usually you can leave this empty and it will default to the compiler default `.build`.
- `auto_insert_parentheses` - whether to insert parentheses after procedure autocompletion.
- `use_symbols_from_local_modules` - whether to use symbols from local modules in workspace symbol search.
- `inlay_hints_parameter_names` - show parameter names before literal arguments in calls (off by default).

```json
{
    "local_modules": [
        "modules"
    ],
    "roots": [
        "server/main.jai",
        "build.jai"
    ],
    "build_root": "build.jai",
    "intermediate_path": ".build",
    "auto_insert_parentheses": true,
    "use_symbols_from_local_modules": true,
    "inlay_hints_parameter_names": false
}
```

## Run (dev)
Compile server with `jai build.jai` or compile and run test VSCode with preinstalled LSP with `jai build.jai - -vscode`.

## Dependencies
- [jai_parser](https://github.com/hgranthorner/jai_parser) (fork of [SogoCZE/jai_parser](https://github.com/SogoCZE/jai_parser))
- [Jaison](https://github.com/rluba/jaison)
- [Jai unicode](https://github.com/rluba/jai-unicode)
- [Tracy](https://github.com/rluba/jai-tracy) (profiling)

## Tests
Run `python3 tests/run.py` (Python 3, no dependencies). It builds the server and runs LSP requests against the fixture projects in `tests/fixtures/`. Add `--slow` to include the compiler diagnostics tests.
