# Upstream issues

Bugs found in the submodules while working on Jails. We don't modify `modules/*` (they track
upstream repos), so these are written up to file upstream. Each has a workaround in Jails.

---

## jai_parser (`SogoCZE/jai_parser`): the lexer retains 55–75 bytes per byte of source

**Impact:** most of Jails' memory. A project that only imports `Basic` and `Math` uses about
237MB, because the language server keeps every parsed file's AST (and with it, everything the
lexer allocated) for the whole session.

**Measured** (lexing and parsing one file with a counting allocator):

| File | Source | Lexer allocations | Lex + parse total |
|---|---|---|---|
| `Basic/Print.jai` | 43 KB | 1.9 MB in 67k allocations | 2.4 MB (54× source) |
| `jai_parser/parser.jai` | 114 KB | 7.4 MB in 202k allocations | 8.8 MB (76× source) |

About 80% of the memory, and roughly 11 allocations per token, come from the lexer:

1. **Keyword detection allocates for every identifier.** In `lexer.jai` (around line 598), each
   identifier loops over `enum_names(Token.Kind)` and calls `to_lower_copy` on every `KEYWORD_*`
   name before comparing. That's dozens of allocations per identifier. A table built at compile
   time (`#run`), or a `switch` on the identifier, would remove them.
2. **Identifiers and numbers are copied one character at a time.** `next_while` and the
   identifier path append each character to a `String_Builder`, then call `builder_to_string`.
   Slicing the source (`slice(buffer, start, length)`) would avoid an allocation per token, as
   long as the caller keeps the source alive (Jails does now).
3. **All tokens are kept until parsing ends.** `create_lexer` stores every token (96 bytes each)
   in a growing `[..]Token`. Under a pool allocator, every time the array grows, the old copy is
   never freed. Lexing on demand, or letting callers pass a separate scratch allocator for
   tokens, would let them be thrown away after parsing.

## jai_parser: `convert_operator_to_level` drops most assignment operators

In `parser.jai` (around line 611) the assignment operators are listed as empty `case`s, meant to
fall through to `return 4`:

```jai
case .ASSIGN;
case .BITWISE_AND_ASSIGNMENT;
...
case .UNSIGNED_LEFT_SHIFT_ASSIGNMENT;
    return 4;
```

Jai `case`s don't fall through without `#through`, so only `.UNSIGNED_LEFT_SHIFT_ASSIGNMENT`
returns 4. Every other assignment operator falls out of the `if` and returns 0.

**Workaround in Jails:** `is_assignment_operator` in `server/references.jai`.

## jaison (`rluba/jaison`): `\u` surrogate pairs decode to invalid UTF-8

`parse_string` in `module.jai` (around line 220) decodes each `\uXXXX` escape on its own with
`encode_utf8`. A character outside the BMP is sent in JSON as a surrogate pair
(`"😀"` for 😀), so it comes out as two 3-byte sequences (CESU-8) instead of one 4-byte
UTF-8 sequence. When that text is written back out, the result is invalid UTF-8. Combine a high
surrogate (`D800–DBFF`) followed by `\u` and a low surrogate (`DC00–DFFF`) into one code point
before encoding.

**Workaround in Jails:** `repair_surrogate_pairs` in `server/positions.jai`, applied to document
text from `didOpen` and `didChange`.
