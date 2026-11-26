# TODO

## 0.3.0
- [x] support for context (Context_Base + every #add_context)
- [x] goto and autocomplete for struct literals (typed and `.{}` inferred from declaration, assignment, argument, return)
- [ ] improve context based autocomplete
- [-] polymorphic types (return types bound by `$T: Type` / `x: $T` arguments are resolved)
- [ ] ...

## 0.2.0
- [x] Array, String completions (data, count)
- [x] Do not autocomplete when the full path was not resolved
- [x] Array Subscript
- [x] Deprecated procedures
- [x] Port stuff from completions to go to definition
- [x] Fix enums completions
- [x] Aliased/prefixed modules (`Math :: #import "Math";`)
- [x] Fix goto and completions for procedure calls inside aliased module (`Math.make_matrix4().`)
- [x] Fix signature help with procedures in aliased module or struct
- [x] Autocomplete `it`, `it_index` in loops
- [x] Autocomplete custom loops values (`for name, name_index: names`)
- [x] Support for infered enum values (Go To Definition and autocomplete)
- [-] Fix the problem with incomplete binary operation joining with content on next line (is this even solvable?)
- [-] Fix broken completions for local variables across some boundaries like if-switch
- [-] Using
    - [-] Structs, Enums, Unions
    - [ ] Global scope
    - [-] Local scope
    - [x] Modifiers (`except`, `only`; `map` is left unfiltered)
    - [x] Unwrap #as
    - [x] Modules (`using Math :: #import "Math";`)
- [x] Make root detection more robust - it should work quite well even without `jails.json` and it also should work with multiple entry points. (Entry file + `build.jai`/`first.jai` as roots; the build program is the build root.)
- [x] Implement basic procedure overload resolution
- [x] Autocomplete deref on pointer (`entity.*`)
- [x] Support for compound declaration (`x,y,z: float;`)
- [x] Autocomplete buildin procedures (`size_of`, `type_of` ...)
- [ ] Mason registry (nvim)
- [ ] Implement "fake" methods completions for types that are taken as the first argument of some procedures
- [ ] Improve Linux and nvim support

