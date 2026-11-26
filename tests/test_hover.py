"""textDocument/hover (roadmap 1.1)."""

from run import test


def hover(s, marker, rel="main.jai"):
    return s.request("textDocument/hover", s.at(rel, marker))


def code_and_doc(result):
    """Split hover markdown into (code inside the jai fence, trailing doc text)."""
    assert result is not None, "expected a hover"
    assert result["contents"]["kind"] == "markdown", result
    value = result["contents"]["value"]
    assert value.startswith("```jai\n"), value
    code, _, rest = value[len("```jai\n"):].partition("\n```")
    return code, rest.strip()


@test("basic")
def hover_capability_is_advertised(s):
    assert s.capabilities.get("hoverProvider") is True


@test("basic")
def hover_procedure_shows_header_and_multiline_doc(s):
    r = hover(s, "use_area")
    code, doc = code_and_doc(r)
    assert code == "area :: (r: Rect) -> float", code
    assert doc == "Area of a rectangle.\nWidth times height.", doc
    assert s.text_at("main.jai", r["range"]) == "area"


@test("basic")
def hover_inferred_local_shows_type(s):
    assert code_and_doc(hover(s, "local"))[0] == "player: Player"
    assert code_and_doc(hover(s, "use_rect"))[0] == "rect: Rect"


@test("basic")
def hover_inferred_literal_parameter_shows_base_type(s):
    code, doc = code_and_doc(hover(s, "named_arg"))
    assert code == "health: int", code
    assert doc == "", "parameter must not inherit the procedure's doc comment: %r" % doc


@test("basic")
def hover_member_shows_trailing_comment(s):
    code, doc = code_and_doc(hover(s, "member"))
    assert code == "health: int", code
    assert doc == "Hit points.", doc


@test("basic")
def hover_struct_and_enum_show_body(s):
    code, _ = code_and_doc(hover(s, "hover_struct"))
    assert code.startswith("Player :: struct {\n    name: string;"), code
    assert code.endswith("}"), code
    code, _ = code_and_doc(hover(s, "hover_enum"))
    assert code == "Color :: enum {\n    RED;\n    GREEN;\n    BLUE;\n}", code


@test("basic")
def hover_declaration_name(s):
    r = hover(s, "hover_decl_name")
    code, doc = code_and_doc(r)
    assert code == "make_player :: (name: string, health := 100) -> Player", code
    assert doc == "Creates a player with the given name.", doc
    assert s.text_at("main.jai", r["range"]) == "make_player"


@test("basic")
def hover_module_alias_and_enum_value(s):
    assert code_and_doc(hover(s, "module_alias"))[0] == 'Math :: #import "Math"'
    assert code_and_doc(hover(s, "enum_assign"))[0] == "GREEN"


@test("basic")
def hover_standard_library_procedure(s):
    code, _ = code_and_doc(hover(s, "hover_print"))
    assert code.startswith("print :: ("), code


@test("basic")
def hover_on_literal_returns_null(s):
    assert hover(s, "sig_first") is None


@test("unicode")
def hover_range_after_non_ascii(s):
    r = hover(s, "call")
    assert code_and_doc(r)[0] == "greet :: (name: string) -> string"
    assert s.text_at("main.jai", r["range"]) == "greet"


@test("basic")
def hover_lists_all_candidate_overloads(s):
    code, _ = code_and_doc(hover(s, "overload_unknown"))
    assert code.split("\n") == ["describe :: (x: int) -> string", "describe :: (x: string) -> string",
                                "describe :: (x: float) -> string"], code
    code, _ = code_and_doc(hover(s, "overload_int"))
    assert code == "describe :: (x: int) -> string", code
