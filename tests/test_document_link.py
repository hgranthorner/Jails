"""textDocument/documentLink (roadmap 2.3)."""

import os

from run import test


def links(s, rel):
    d = s.open(rel)
    return [(s.text_at(rel, l["range"]), l["target"]) for l in
            s.request("textDocument/documentLink", {"textDocument": {"uri": d.uri}})]


@test("basic")
def document_link_capability_is_advertised(s):
    assert s.capabilities.get("documentLinkProvider") == {"resolveProvider": False}


@test("basic")
def document_links_for_imports_and_loads(s):
    got = dict(links(s, "main.jai"))
    assert set(got) == {"Basic", "Math", "shapes.jai"}, got
    assert got["Basic"].endswith("/modules/Basic/module.jai"), got
    assert got["Math"].endswith("/modules/Math/module.jai"), got
    assert got["shapes.jai"] == "file://" + os.path.join(s.fixture.root, "shapes.jai"), got
    for target in got.values():
        assert os.path.exists(target[len("file://"):]), target


@test("basic")
def document_links_none_without_directives(s):
    assert links(s, "shapes.jai") == []
