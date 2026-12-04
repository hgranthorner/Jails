// textDocument/semanticTokens/full: classify identifiers by what they resolve to.
// Unresolved identifiers get no token, so the editor's TextMate grammar still colors them.

SEMANTIC_TOKEN_TYPES :: string.[
    "namespace", "type", "struct", "enum", "enumMember",
    "parameter", "variable", "property", "function", "macro",
];

SEMANTIC_TOKEN_MODIFIERS :: string.["declaration", "readonly", "deprecated", "defaultLibrary"];

Semantic_Token_Type :: enum u32 {
    NAMESPACE   :: 0;
    TYPE        :: 1;
    STRUCT      :: 2;
    ENUM        :: 3;
    ENUM_MEMBER :: 4;
    PARAMETER   :: 5;
    VARIABLE    :: 6;
    PROPERTY    :: 7;
    FUNCTION    :: 8;
    MACRO       :: 9;
}

Semantic_Token_Modifier :: enum_flags u32 {
    DECLARATION     :: 0x1;
    READONLY        :: 0x2;
    DEPRECATED      :: 0x4;
    DEFAULT_LIBRARY :: 0x8;
}

LSP_Request_Message_Semantic_Tokens :: struct {
    using request: LSP_Request_Message;
    params: struct {
        textDocument: LSP_Text_Document_Identifier;
    };
}

LSP_Semantic_Tokens :: struct {
    data: []u32;
}

handle_semantic_tokens_full :: (request: LSP_Request_Message_Semantic_Tokens) {
    push_allocator(temp);

    file := get_file(normalize_path(request.params.textDocument.uri));
    if !file {
        lsp_respond(request.id, null);
        return;
    }

    tokens: [..]Semantic_Token;

    for node: file.nodes {
        if node.kind == .IDENTIFIER {
            ident := cast(*Identifier) node;
            if !span_matches(file, ident.location, ident.name) continue;

            // Member names in an enum body: `RED;`.
            if ident.parent && ident.parent.kind == .BLOCK && ident.parent.parent && ident.parent.parent.kind == .ENUM {
                modifiers := Semantic_Token_Modifier.DECLARATION | .READONLY;
                if !is_project_file(file.path) modifiers |= .DEFAULT_LIBRARY;
                array_add(*tokens, .{ident.location.l0, ident.location.c0, ident.location.c1, .ENUM_MEMBER, modifiers});
                continue;
            }

            targets := resolve_identifier(ident);
            if targets.count > 0 && targets[0].kind == .DECLARATION {
                type, modifiers, ok := classify(cast(*Declaration) targets[0]);
                if ok array_add(*tokens, .{ident.location.l0, ident.location.c0, ident.location.c1, type, modifiers});
            } else if is_builtin_type_name(ident.name) {
                array_add(*tokens, .{ident.location.l0, ident.location.c0, ident.location.c1, .TYPE, .DEFAULT_LIBRARY});
            }
        } else if node.kind == .DECLARATION {
            decl := cast(*Declaration) node;
            location := declaration_name_location(decl);
            if !span_matches(file, location, decl.name) continue;

            type, modifiers, ok := classify(decl);
            if ok array_add(*tokens, .{location.l0, location.c0, location.c1, type, modifiers | .DECLARATION});
        }
    }

    quick_sort(tokens, (a: Semantic_Token, b: Semantic_Token) -> int {
        if a.line != b.line return a.line - b.line;
        return a.c0 - b.c0;
    });

    // Delta encoding: [deltaLine, deltaStart, length, type, modifiers] per token.
    data: [..]u32;
    previous_line := 0;
    previous_start := 0;
    last_line := -1;
    last_c0 := -1;

    for tokens {
        if it.line == last_line && it.c0 == last_c0 continue; // Duplicate (e.g. declaration + identifier).
        last_line = it.line;
        last_c0 = it.c0;

        line_text := get_line_text(file.content, file.line_starts, it.line);
        start := byte_column_to_lsp_column(line_text, it.c0);
        end := byte_column_to_lsp_column(line_text, it.c1);
        if end <= start continue;

        delta_line := it.line - previous_line;
        delta_start := ifx delta_line == 0 then start - previous_start else start;

        array_add(*data, cast(u32) delta_line, cast(u32) delta_start, cast(u32) (end - start), cast(u32) it.type, cast(u32) it.modifiers);

        previous_line = it.line;
        previous_start = start;
    }

    lsp_respond(request.id, LSP_Semantic_Tokens.{data = data});
}

#scope_file

Semantic_Token :: struct {
    line: int;
    c0: int;
    c1: int;
    type: Semantic_Token_Type;
    modifiers: Semantic_Token_Modifier;
}

// Only emit tokens whose location is exactly the name on one line (skips backticks, odd spans).
span_matches :: (file: *Program_File, location: Node.Location, name: string) -> bool {
    if location.l0 != location.l1 || location.file != file.path || name.count == 0 return false;
    line := get_line_text(file.content, file.line_starts, location.l0);
    if location.c0 < 0 || location.c1 > line.count || location.c1 - location.c0 != name.count return false;
    return slice(line, location.c0, name.count) == name;
}

classify :: (decl: *Declaration) -> Semantic_Token_Type, Semantic_Token_Modifier, bool {
    modifiers: Semantic_Token_Modifier;
    if !is_project_file(decl.location.file) modifiers |= .DEFAULT_LIBRARY;

    expression := decl.expression;

    // Enum members written without a value are synthesized with this expression.
    if expression == *empty_identifier return .ENUM_MEMBER, modifiers | .READONLY, true;

    if expression {
        if expression.kind == {
            case .PROCEDURE;
                procedure := cast(*Procedure) expression;
                if procedure.flags & .DEPRECATED modifiers |= .DEPRECATED;
                if procedure.flags & .MACRO return .MACRO, modifiers, true;
                return .FUNCTION, modifiers, true;
            case .STRUCT;           return .STRUCT, modifiers, true;
            case .ENUM;             return .ENUM, modifiers, true;
            case .UNION;            return .TYPE, modifiers, true;
            case .DIRECTIVE_IMPORT; return .NAMESPACE, modifiers, true;
        }
    }

    parent := decl.parent;
    if parent && parent.kind == .POLYMORPHIC_CONSTANT parent = parent.parent;

    if parent {
        if parent.kind == .PROCEDURE return .PARAMETER, modifiers, true;

        if parent.kind == .BLOCK && parent.parent {
            if parent.parent.kind == .ENUM return .ENUM_MEMBER, modifiers | .READONLY, true;
            if parent.parent.kind == .STRUCT || parent.parent.kind == .UNION {
                if decl.const modifiers |= .READONLY;
                return .PROPERTY, modifiers, true;
            }
        }
    }

    if decl.const modifiers |= .READONLY;
    return .VARIABLE, modifiers, true;
}

BUILTIN_TYPE_NAMES :: string.[
    "int", "s8", "s16", "s32", "s64", "u8", "u16", "u32", "u64",
    "float", "float32", "float64", "bool", "string", "void", "Type", "Any", "Code", "Scope",
];

is_builtin_type_name :: (name: string) -> bool {
    for BUILTIN_TYPE_NAMES if it == name return true;
    return false;
}
