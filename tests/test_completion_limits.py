"""Large completion lists are filtered on the server (POSIX alone brings ~10k names)."""

from run import test


def complete(s, marker):
    return s.request("textDocument/completion", s.at("main.jai", marker))


@test("big_import")
def large_lists_are_filtered_and_incomplete(s):
    r = complete(s, "typed")
    assert isinstance(r, dict) and r["isIncomplete"] is True, type(r)
    labels = [i["label"] for i in r["items"]]
    assert 0 < len(labels) <= 500, len(labels)
    assert labels[0] == "my_local_helper", labels[:5]  # prefix matches first
    assert all(all(c in l.lower() for c in "mylo") for l in labels), [l for l in labels if not all(c in l.lower() for c in "mylo")][:5]


@test("big_import")
def locals_survive_filtering(s):
    r = complete(s, "local")
    labels = [i["label"] for i in r["items"]]
    assert "value" in labels, labels[:10]


@test("basic")
def small_lists_are_sent_complete(s):
    r = s.request("textDocument/completion", s.at("main.jai", "local"))
    assert isinstance(r, list) and len(r) > 100, type(r)
