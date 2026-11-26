#!/usr/bin/env python3
"""Smoke-test Jails against a real project: open every .jai file and fire every request type
at random positions. Reports crashes, error logs and slow requests.

Usage:
    python3 tests/smoke.py <project_dir> [--positions N] [--seed S] [--slow-ms MS]

It doesn't modify the project, but the server's diagnostics build runs the project's build
program, so point it at a copy if that build writes files.
"""

import argparse
import glob
import os
import random
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import lsp  # noqa: E402

POSITION_REQUESTS = [
    "textDocument/definition", "textDocument/hover", "textDocument/typeDefinition",
    "textDocument/documentHighlight", "textDocument/completion", "textDocument/signatureHelp",
    "textDocument/prepareRename", "textDocument/prepareCallHierarchy",
]
DOCUMENT_REQUESTS = [
    "textDocument/semanticTokens/full", "textDocument/foldingRange",
    "textDocument/documentSymbol", "textDocument/documentLink",
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("project")
    ap.add_argument("--positions", type=int, default=25, help="random positions per file")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--slow-ms", type=int, default=500)
    args = ap.parse_args()

    random.seed(args.seed)
    root = os.path.realpath(args.project)
    client = lsp.Client(root)
    client.request("initialize", {"processId": os.getpid(), "rootUri": "file://" + root, "capabilities": {}}, timeout=120)
    client.notify("initialized", {})

    slow = []
    count = 0
    start = time.time()

    def timed(method, params, raw=False):
        nonlocal count
        t = time.time()
        (client.request_raw if raw else client.request)(method, params, timeout=120)
        count += 1
        elapsed = (time.time() - t) * 1000
        if elapsed > args.slow_ms:
            slow.append((method, params.get("textDocument", {}).get("uri", ""), params.get("position"), int(elapsed)))

    files = sorted(glob.glob(os.path.join(root, "**", "*.jai"), recursive=True))
    for path in files:
        text = open(path, encoding="utf-8", errors="replace").read()
        uri = "file://" + path
        client.notify("textDocument/didOpen", {"textDocument": {"uri": uri, "languageId": "jai", "version": 1, "text": text}})
        client.request("workspace/symbol", {"query": "a"}, timeout=120)  # Let the open finish first.

        for method in DOCUMENT_REQUESTS:
            timed(method, {"textDocument": {"uri": uri}})
        lines = text.split("\n")
        timed("textDocument/inlayHint", {"textDocument": {"uri": uri},
              "range": {"start": {"line": 0, "character": 0}, "end": {"line": len(lines), "character": 0}}})

        for _ in range(args.positions):
            line_number = random.randrange(len(lines))
            line = lines[line_number]
            if not line:
                continue
            position = {"line": line_number, "character": random.randrange(len(line) + 1)}
            params = {"textDocument": {"uri": uri}, "position": position}
            for method in POSITION_REQUESTS:
                timed(method, params, raw=True)
            timed("textDocument/references", dict(params, context={"includeDeclaration": True}))
            timed("textDocument/selectionRange", {"textDocument": {"uri": uri}, "positions": [position]})

    alive = client.proc.poll() is None
    errors = client.errors_logged()
    client.close()

    print("%d files, %d requests in %.1fs, server alive: %s" % (len(files), count, time.time() - start, alive))
    print("errors logged: %d" % len(errors))
    for e in errors[:10]:
        print("  " + e)
    print("slow requests (> %d ms): %d" % (args.slow_ms, len(slow)))
    for s in slow[:10]:
        print("  %s %s %s %dms" % s)
    sys.exit(0 if alive and not errors and not slow else 1)


if __name__ == "__main__":
    main()
