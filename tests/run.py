#!/usr/bin/env python3
"""Jails test runner.

Usage:
    python3 tests/run.py                 # build (debug) and run all fast tests
    python3 tests/run.py -k hover        # only tests whose name contains "hover"
    python3 tests/run.py --slow          # also run slow tests (compiler diagnostics)
    python3 tests/run.py --no-build      # skip `jai build.jai`
    python3 tests/run.py -v              # print server logs for every test
    python3 tests/run.py -j 1            # run serially

Tests live in tests/test_*.py and are plain functions decorated with @test("<fixture>").
Each receives a Session (see lsp.py) for that fixture. Tests sharing a fixture share one
server process unless they pass fresh=True (use that for tests that edit documents).
"""

import argparse
import concurrent.futures
import importlib.util
import threading
import os
import subprocess
import sys
import time
import traceback

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import lsp  # noqa: E402

REGISTRY = []


def test(fixture, slow=False, fresh=False, **session_options):
    """Register a test. Passing session_options (e.g. position_encodings=[...]) implies fresh."""
    def deco(fn):
        REGISTRY.append({
            "name": "%s.%s" % (fn.__module__, fn.__name__),
            "fn": fn, "fixture": fixture, "slow": slow,
            "fresh": fresh or bool(session_options), "options": session_options,
        })
        return fn
    return deco


# Make `from run import test` and `from __main__ import test` resolve to the same registry.
sys.modules.setdefault("run", sys.modules[__name__])


def discover():
    here = os.path.dirname(os.path.abspath(__file__))
    for fn in sorted(os.listdir(here)):
        if fn.startswith("test_") and fn.endswith(".py"):
            name = fn[:-3]
            spec = importlib.util.spec_from_file_location(name, os.path.join(here, fn))
            mod = importlib.util.module_from_spec(spec)
            sys.modules[name] = mod
            spec.loader.exec_module(mod)


def build():
    print("Building server...", flush=True)
    r = subprocess.run(["jai", "build.jai"], cwd=lsp.REPO_ROOT, capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stdout)
        print(r.stderr)
        print("BUILD FAILED")
        sys.exit(2)


def dump_logs(session):
    if not session:
        return
    for l in session.client.logs:
        print("    [log %s] %s" % (l.get("type"), l.get("message")))
    for l in session.client.stderr_lines:
        print("    [stderr] %s" % l)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-k", dest="filter", default="")
    ap.add_argument("--slow", action="store_true")
    ap.add_argument("--no-build", action="store_true")
    ap.add_argument("-v", "--verbose", action="store_true")
    ap.add_argument("-j", "--jobs", type=int, default=max(2, (os.cpu_count() or 4) // 2),
                    help="parallel test groups (default: half the CPUs)")
    args = ap.parse_args()

    if not args.no_build:
        build()
    if not os.path.exists(lsp.SERVER_BIN):
        print("Server binary not found: %s" % lsp.SERVER_BIN)
        sys.exit(2)

    discover()
    tests = [t for t in REGISTRY if args.filter in t["name"] and (args.slow or not t["slow"])]
    skipped = len(REGISTRY) - len(tests)

    # Tests sharing a fixture's session run in order as one group; fresh-session tests are
    # independent. Groups run in parallel.
    groups = {}
    for t_ in tests:
        key = ("fresh", t_["name"]) if t_["fresh"] else ("shared", t_["fixture"])
        groups.setdefault(key, []).append(t_)

    lock = threading.Lock()
    passed, failed = [0], []
    start = time.time()

    def logs_text(session):
        if not session:
            return ""
        lines = ["    [log %s] %s" % (l.get("type"), l.get("message")) for l in session.client.logs]
        lines += ["    [stderr] %s" % l for l in session.client.stderr_lines]
        return "\n".join(lines)

    def run_group(group):
        session = None
        try:
            for t_ in group:
                out = []
                t0 = time.time()
                try:
                    if session is None or session.client.proc.poll() is not None:
                        if session is not None:
                            session.close()
                        session = lsp.Session(t_["fixture"], **t_["options"])
                    t_["fn"](session)
                    ok = True
                    out.append("PASS %s (%.2fs)" % (t_["name"], time.time() - t0))
                    if args.verbose:
                        out.append(logs_text(session))
                except Exception:
                    ok = False
                    out.append("FAIL %s" % t_["name"])
                    out.append(traceback.format_exc().rstrip())
                    out.append(logs_text(session))
                with lock:
                    if ok:
                        passed[0] += 1
                    else:
                        failed.append(t_["name"])
                    print("\n".join(x for x in out if x), flush=True)
        finally:
            if session is not None:
                session.close()

    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
        for future in [pool.submit(run_group, g) for g in groups.values()]:
            future.result()

    passed = passed[0]

    print()
    print("%d passed, %d failed, %d skipped in %.2fs" % (passed, len(failed), skipped, time.time() - start))
    for name in failed:
        print("  failed: %s" % name)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
