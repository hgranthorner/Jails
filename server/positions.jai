// Conversions between parser locations and LSP positions.
//
// The lexer (and the Jai compiler) count columns in bytes. LSP counts them in the negotiated
// position encoding: UTF-16 code units by default, or UTF-8 bytes when the client offers
// "utf-8" in general.positionEncodings. Everything that crosses that boundary must go through
// the procedures here.

Position_Encoding :: enum u8 {
    UTF16;
    UTF8;
}

position_encoding_name :: (encoding: Position_Encoding) -> string {
    if encoding == .UTF8 return "utf-8";
    return "utf-16";
}

utf8_sequence_length :: inline (byte: u8) -> int {
    if byte >= 0xF0 return 4;
    if byte >= 0xE0 return 3;
    if byte >= 0xC0 return 2;
    return 1;
}

// Byte column within `line` -> LSP column.
byte_column_to_lsp_column :: (line: string, byte_column: int) -> int {
    if server.position_encoding == .UTF8 || byte_column <= 0 return max(byte_column, 0);

    units := 0;
    i := 0;
    while i < byte_column && i < line.count {
        length := utf8_sequence_length(line[i]);
        units += ifx length == 4 then 2 else 1;
        i += length;
    }

    // Past the end of the line: keep the overshoot (e.g. the position just after the last char).
    if byte_column > i units += byte_column - i;
    return units;
}

// LSP column within `line` -> byte column.
lsp_column_to_byte_column :: (line: string, column: int) -> int {
    if server.position_encoding == .UTF8 || column <= 0 return max(column, 0);

    units := 0;
    i := 0;
    while i < line.count && units < column {
        byte := line[i];
        if byte == #char "\n" || byte == #char "\r" break;
        length := utf8_sequence_length(byte);
        units += ifx length == 4 then 2 else 1;
        i += length;
    }

    if i > line.count i = line.count;
    if units < column i += column - units;
    return i;
}

// Byte offsets of the start of each line in `content`.
compute_line_starts :: (content: string) -> [..]int {
    starts: [..]int;
    array_add(*starts, 0);
    for 0..content.count-1 {
        if content[it] == #char "\n" array_add(*starts, it + 1);
    }
    return starts;
}

// The text of a line (without the newline), or "" if out of range.
get_line_text :: (content: string, line_starts: []int, line: int) -> string {
    if line < 0 || line >= line_starts.count return "";
    start := line_starts[line];
    end := ifx line + 1 < line_starts.count then line_starts[line + 1] - 1 else content.count;
    if end > start && content[end - 1] == #char "\r" end -= 1;
    return slice(content, start, end - start);
}

get_line_text :: (content: string, line: int) -> string {
    current := 0;
    start := 0;
    while current < line {
        index := find_index_from_left(content, #char "\n", start);
        if index < 0 return "";
        start = index + 1;
        current += 1;
    }
    end := find_index_from_left(content, #char "\n", start);
    if end < 0 end = content.count;
    if end > start && content[end - 1] == #char "\r" end -= 1;
    return slice(content, start, end - start);
}

// Line text of a parsed file. Only safe on the main thread.
file_line_text :: (path: string, line: int) -> string {
    file := get_file(path);
    if !file return "";
    return get_line_text(file.content, file.line_starts, line);
}

lsp_position_from_node :: (path: string, line: int, byte_column: int) -> LSP_Position {
    position: LSP_Position;
    position.line = xx max(line, 0);
    position.character = xx byte_column_to_lsp_column(file_line_text(path, line), byte_column);
    return position;
}

lsp_range_from_node :: (path: string, l0: int, c0: int, l1: int, c1: int) -> LSP_Range {
    range: LSP_Range;
    range.start = lsp_position_from_node(path, l0, c0);
    range.end = lsp_position_from_node(path, l1, c1);
    return range;
}

lsp_location_to_node_location :: (location: LSP_Position, file := "") -> Node.Location {
    column := lsp_column_to_byte_column(file_line_text(file, xx location.line), xx location.character);

    node_location: Node.Location;
    node_location.file = file;
    node_location.l0 = location.line;
    node_location.c0 = column;
    node_location.l1 = location.line;
    node_location.c1 = column;
    return node_location;
}

node_location_to_lsp_location :: (location: Node.Location) -> LSP_Location {
    lsp_location: LSP_Location;
    lsp_location.uri = path_to_lsp_path(location.file);
    lsp_location.range = lsp_range_from_node(location.file, location.l0, location.c0, location.l1, location.c1);
    return lsp_location;
}

// Line comments include their newline, so they "end" at column 0 of the next line.
comment_end_line :: (comment: Comment_Token) -> int {
    if comment.l1 > comment.l0 && comment.c1 == 0 return comment.l1 - 1;
    return comment.l1;
}

// jaison decodes a JSON surrogate pair ("\ud83d\ude00") as two separate 3-byte sequences
// (CESU-8) instead of one 4-byte UTF-8 character. Rewrite such pairs in place; the result is
// never longer than the input. Only matters for clients that escape non-ASCII text.
repair_surrogate_pairs :: (text: *string) {
    s := text.*;
    if s.count < 6 return;

    is_high :: (s: string, i: int) -> bool { return s[i] == 0xED && s[i+1] >= 0xA0 && s[i+1] <= 0xAF; }
    is_low  :: (s: string, i: int) -> bool { return s[i] == 0xED && s[i+1] >= 0xB0 && s[i+1] <= 0xBF; }

    // Fast path: nothing to do for text without 0xED bytes.
    found := false;
    for 0..s.count-1 if s[it] == 0xED { found = true; break; }
    if !found return;

    read := 0;
    write := 0;
    while read < s.count {
        if read + 5 < s.count && is_high(s, read) && is_low(s, read + 3) {
            high := (cast(u32) (s[read+1] & 0x0F) << 6) | (cast(u32) (s[read+2] & 0x3F)); // low 10 bits of 0xD800..
            low  := (cast(u32) (s[read+4] & 0x0F) << 6) | (cast(u32) (s[read+5] & 0x3F));
            code_point := 0x10000 + (high << 10) + low;

            s[write]   = xx (0xF0 | (code_point >> 18));
            s[write+1] = xx (0x80 | ((code_point >> 12) & 0x3F));
            s[write+2] = xx (0x80 | ((code_point >> 6) & 0x3F));
            s[write+3] = xx (0x80 | (code_point & 0x3F));
            write += 4;
            read += 6;
            continue;
        }

        s[write] = s[read];
        write += 1;
        read += 1;
    }

    text.count = write;
}
