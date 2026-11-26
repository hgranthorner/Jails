"""Minimal LSP test client and fixture helpers for Jails (Python 3 stdlib only)."""

import json
import os
import queue
import re
import shutil
import subprocess
import tempfile
import threading
import time

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FIXTURES_DIR = os.path.join(REPO_ROOT, "tests", "fixtures")
SERVER_BIN = os.path.join(REPO_ROOT, "bin", "jails")
DEFAULT_JAI_PATH = os.path.expanduser("~/.local/opt/jai")

DEFAULT_TIMEOUT = 10.0

# Cursor markers in fixture files: /*|*/ (anonymous) or /*|name*/.
# They are stripped from the copied fixture and recorded as LSP positions.
MARKER_RE = re.compile(r"/\*\|([A-Za-z0-9_]*)\*/")


class LspError(Exception):
    pass


class Timeout(Exception):
    pass


def utf16_len(s):
    return len(s.encode("utf-16-le")) // 2


def path_to_uri(path):
    return "file://" + path


def uri_to_path(uri):
    assert uri.startswith("file://"), uri
    return uri[len("file://"):]


class Doc:
    """A fixture file after marker stripping.

    Markers are stored as (line, code point index); pos()/text_at() convert to and from the
    session's position encoding ("utf-16" by default, or "utf-8")."""

    def __init__(self, path, rel, text, markers):
        self.path = path
        self.rel = rel
        self.text = text
        self.markers = markers  # name -> (line, code point column)
        self.uri = path_to_uri(path)
        self.encoding = "utf-16"

    def pos(self, name=""):
        if name not in self.markers:
            raise KeyError("No marker /*|%s*/ in %s (have: %s)" % (name, self.rel, sorted(self.markers)))
        line, col = self.markers[name]
        return {"line": line, "character": encode_column(self.line(line), col, self.encoding)}

    def text_at(self, rng):
        """Return the text covered by an LSP range."""
        lines = self.text.split("\n")
        start, end = rng["start"], rng["end"]
        out = []
        for ln in range(start["line"], end["line"] + 1):
            line = lines[ln]
            s = decode_column(line, start["character"], self.encoding) if ln == start["line"] else 0
            e = decode_column(line, end["character"], self.encoding) if ln == end["line"] else len(line)
            out.append(line[s:e])
        return "\n".join(out)

    def line(self, n):
        return self.text.split("\n")[n]


def unit_len(ch, encoding):
    if encoding == "utf-8":
        return len(ch.encode("utf-8"))
    return utf16_len(ch)


def encode_column(line, index, encoding="utf-16"):
    """Code point index -> LSP column."""
    return sum(unit_len(ch, encoding) for ch in line[:index])


def decode_column(line, units, encoding="utf-16"):
    """LSP column -> code point index."""
    count = 0
    for i, ch in enumerate(line):
        if count >= units:
            return i
        count += unit_len(ch, encoding)
    return len(line)


def _utf16_to_index(line, units):
    return decode_column(line, units, "utf-16")


def strip_markers(text):
    """Remove /*|name*/ markers. Returns (text, {name: (line, code point column)})."""
    markers = {}
    out = []
    for m in MARKER_RE.finditer(text):
        pass
    last = 0
    for m in MARKER_RE.finditer(text):
        out.append(text[last:m.start()])
        so_far = "".join(out)
        line = so_far.count("\n")
        col = len(so_far) - (so_far.rfind("\n") + 1)
        name = m.group(1)
        if name in markers:
            raise ValueError("Duplicate marker /*|%s*/" % name)
        markers[name] = (line, col)
        last = m.end()
    out.append(text[last:])
    return "".join(out), markers


class Fixture:
    """Copies tests/fixtures/<name> to a temp dir with markers stripped."""

    def __init__(self, name):
        self.name = name
        src = os.path.join(FIXTURES_DIR, name)
        if not os.path.isdir(src):
            raise FileNotFoundError(src)
        self.tmp = os.path.realpath(tempfile.mkdtemp(prefix="jails-test-%s-" % name))
        self.root = os.path.join(self.tmp, name)
        self.docs = {}
        for dirpath, _, filenames in os.walk(src):
            rel_dir = os.path.relpath(dirpath, src)
            dst_dir = os.path.normpath(os.path.join(self.root, rel_dir))
            os.makedirs(dst_dir, exist_ok=True)
            for fn in filenames:
                s = os.path.join(dirpath, fn)
                d = os.path.join(dst_dir, fn)
                rel = os.path.normpath(os.path.join(rel_dir, fn))
                if fn.endswith(".jai"):
                    with open(s, encoding="utf-8") as f:
                        text, markers = strip_markers(f.read())
                    with open(d, "w", encoding="utf-8") as f:
                        f.write(text)
                    self.docs[rel] = Doc(d, rel, text, markers)
                else:
                    shutil.copyfile(s, d)

    def doc(self, rel):
        return self.docs[os.path.normpath(rel)]

    def rel(self, path_or_uri):
        path = uri_to_path(path_or_uri) if path_or_uri.startswith("file://") else path_or_uri
        return os.path.relpath(path, self.root)

    def cleanup(self):
        shutil.rmtree(self.tmp, ignore_errors=True)


class Client:
    """JSON-RPC over stdio to a jails process."""

    def __init__(self, cwd, jai_path=None, extra_args=(), auto_respond=False, ensure_ascii=False):
        jai_path = jai_path or os.environ.get("JAI_PATH") or DEFAULT_JAI_PATH
        args = [SERVER_BIN, "-jai_path", jai_path, *extra_args]
        self.proc = subprocess.Popen(
            args, cwd=cwd,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        self.auto_respond = auto_respond  # Answer server->client requests with a null result.
        self.write_lock = threading.Lock()
        self.ensure_ascii = ensure_ascii  # True: send non-ASCII as \u escapes (surrogate pairs).
        self.next_id = 1
        self.responses = {}
        self.notifications = []
        self.server_requests = []
        self.logs = []
        self.cond = threading.Condition()
        self.closed = False
        self.reader = threading.Thread(target=self._read_loop, daemon=True)
        self.reader.start()
        self.stderr_lines = []
        threading.Thread(target=self._stderr_loop, daemon=True).start()

    # --- transport -------------------------------------------------------

    def _read_exact(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.proc.stdout.read(n - len(buf))
            if not chunk:
                return None
            buf += chunk
        return buf

    def _read_loop(self):
        try:
            while True:
                headers = {}
                while True:
                    line = self.proc.stdout.readline()
                    if not line:
                        return
                    line = line.decode("ascii", "replace").strip()
                    if not line:
                        break
                    k, _, v = line.partition(":")
                    headers[k.strip().lower()] = v.strip()
                n = int(headers.get("content-length", "0"))
                body = self._read_exact(n)
                if body is None:
                    return
                msg = json.loads(body.decode("utf-8"))
                self._dispatch(msg)
        finally:
            with self.cond:
                self.closed = True
                self.cond.notify_all()

    def _stderr_loop(self):
        for line in self.proc.stderr:
            self.stderr_lines.append(line.decode("utf-8", "replace").rstrip())

    def _dispatch(self, msg):
        with self.cond:
            if "id" in msg and "method" not in msg:
                self.responses[msg["id"]] = msg
            elif "method" in msg and "id" in msg:
                self.server_requests.append(msg)
                if self.auto_respond:
                    self._send({"jsonrpc": "2.0", "id": msg["id"], "result": None})
            elif msg.get("method") == "window/logMessage":
                self.logs.append(msg["params"])
            else:
                self.notifications.append(msg)
            self.cond.notify_all()

    def _send(self, msg):
        self.send_body(json.dumps(msg, ensure_ascii=self.ensure_ascii).encode("utf-8"))

    def send_body(self, body):
        """Send a raw (possibly malformed) message body with framing."""
        with self.write_lock:
            self.proc.stdin.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
            self.proc.stdin.flush()

    def wait_for_response(self, rid, timeout=DEFAULT_TIMEOUT):
        deadline = time.time() + timeout
        with self.cond:
            while rid not in self.responses:
                if self.closed:
                    raise LspError("Server exited while waiting for response %r" % rid)
                left = deadline - time.time()
                if left <= 0:
                    raise Timeout("No response %r within %.1fs" % (rid, timeout))
                self.cond.wait(left)
            return self.responses.pop(rid)

    def wait_exit(self, timeout=5.0):
        return self.proc.wait(timeout=timeout)

    # --- API -------------------------------------------------------------

    def notify(self, method, params=None):
        msg = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            msg["params"] = params
        self._send(msg)

    def request_raw(self, method, params=None, timeout=DEFAULT_TIMEOUT):
        """Send a request, return the full response message (result or error)."""
        rid = self.next_id
        self.next_id += 1
        msg = {"jsonrpc": "2.0", "id": rid, "method": method}
        if params is not None:
            msg["params"] = params
        self._send(msg)
        try:
            return self.wait_for_response(rid, timeout)
        except (LspError, Timeout) as e:
            raise type(e)("%s: %s (exit code %s)" % (method, e, self.proc.poll()))

    def request(self, method, params=None, timeout=DEFAULT_TIMEOUT):
        resp = self.request_raw(method, params, timeout)
        if "error" in resp:
            raise LspError("%s failed: %s" % (method, resp["error"]))
        return resp.get("result")

    def wait_for_notification(self, predicate, timeout=DEFAULT_TIMEOUT):
        deadline = time.time() + timeout
        with self.cond:
            while True:
                for i, n in enumerate(self.notifications):
                    if predicate(n):
                        return self.notifications.pop(i)
                if self.closed:
                    raise LspError("Server exited while waiting for notification")
                left = deadline - time.time()
                if left <= 0:
                    raise Timeout("Notification not received within %.1fs" % timeout)
                self.cond.wait(left)

    def errors_logged(self):
        return [l["message"] for l in self.logs if l.get("type") == 1]

    def close(self, timeout=5.0):
        if self.proc.poll() is None:
            try:
                self.request("shutdown", timeout=timeout)
                self.notify("exit")
            except Exception:
                pass
            try:
                self.proc.stdin.close()
            except Exception:
                pass
            try:
                self.proc.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait()


class Session:
    """A running server initialized on a fixture project."""

    def __init__(self, fixture_name, position_encodings=None, workspace_capabilities=None, window_capabilities=None, **client_kwargs):
        self.fixture = Fixture(fixture_name)
        self.client = Client(self.fixture.root, **client_kwargs)
        self.opened = set()
        general = {}
        if position_encodings is not None:
            general["positionEncodings"] = position_encodings
        self.init_result = self.client.request("initialize", {
            "processId": os.getpid(),
            "rootUri": path_to_uri(self.fixture.root),
            "rootPath": self.fixture.root,
            "workspaceFolders": [{"uri": path_to_uri(self.fixture.root), "name": fixture_name}],
            "capabilities": {
                "general": general,
                "workspace": workspace_capabilities or {},
                "window": window_capabilities or {},
                "textDocument": {
                    "hover": {"contentFormat": ["markdown", "plaintext"]},
                    "completion": {"completionItem": {"snippetSupport": True}},
                    "documentSymbol": {"hierarchicalDocumentSymbolSupport": True},
                },
            },
        }, timeout=30.0)
        self.client.notify("initialized", {})
        self.encoding = self.init_result["capabilities"].get("positionEncoding", "utf-16")
        for d in self.fixture.docs.values():
            d.encoding = self.encoding

    @property
    def capabilities(self):
        return self.init_result["capabilities"]

    def doc(self, rel):
        return self.fixture.doc(rel)

    def open(self, rel):
        d = self.doc(rel)
        if d.rel not in self.opened:
            self.client.notify("textDocument/didOpen", {
                "textDocument": {"uri": d.uri, "languageId": "jai", "version": 1, "text": d.text},
            })
            self.opened.add(d.rel)
        return d

    def at(self, rel, marker=""):
        """Open a doc and return TextDocumentPositionParams for a marker."""
        d = self.open(rel)
        return {"textDocument": {"uri": d.uri}, "position": d.pos(marker)}

    def edit(self, rel, start, end, text):
        """Apply an incremental didChange replacing [start, end) with text.

        Updates the Doc's text too. Marker positions after the edit point become stale,
        so tests that edit should use @test(..., fresh=True)."""
        d = self.open(rel)
        lines = d.text.split("\n")
        s_idx = sum(len(l) + 1 for l in lines[:start["line"]]) + decode_column(lines[start["line"]], start["character"], self.encoding)
        e_idx = sum(len(l) + 1 for l in lines[:end["line"]]) + decode_column(lines[end["line"]], end["character"], self.encoding)
        d.text = d.text[:s_idx] + text + d.text[e_idx:]
        d.version = getattr(d, "version", 1) + 1
        self.client.notify("textDocument/didChange", {
            "textDocument": {"uri": d.uri, "version": d.version},
            "contentChanges": [{"range": {"start": start, "end": end}, "text": text}],
        })

    def definitions(self, params):
        """textDocument/definition normalized to a list of (rel_path, range)."""
        r = self.request("textDocument/definition", params)
        if r is None:
            return []
        if isinstance(r, dict):
            r = [r]
        out = []
        for loc in r:
            uri = loc.get("uri") or loc.get("targetUri")
            rng = loc.get("range") or loc.get("targetSelectionRange") or loc.get("targetRange")
            out.append((self.fixture.rel(uri), rng))
        return out

    def text_at(self, rel, rng):
        return self.doc(rel).text_at(rng)

    def apply_workspace_edit(self, edit, write=False):
        """Apply a WorkspaceEdit (documentChanges or changes) to the fixture texts.

        Returns {rel: new_text}. With write=True also updates the files on disk (and the Docs),
        e.g. to compile the result."""
        per_file = {}
        for change in edit.get("documentChanges") or []:
            per_file.setdefault(change["textDocument"]["uri"], []).extend(change["edits"])
        for uri, edits in (edit.get("changes") or {}).items():
            per_file.setdefault(uri, []).extend(edits)

        result = {}
        for uri, edits in per_file.items():
            rel = self.fixture.rel(uri)
            d = self.doc(rel)
            lines = d.text.split("\n")

            def offset(pos):
                return sum(len(l) + 1 for l in lines[:pos["line"]]) + decode_column(lines[pos["line"]], pos["character"], self.encoding)

            text = d.text
            for e in sorted(edits, key=lambda e: (e["range"]["start"]["line"], e["range"]["start"]["character"]), reverse=True):
                text = text[:offset(e["range"]["start"])] + e["newText"] + text[offset(e["range"]["end"]):]
            result[rel] = text
            if write:
                with open(d.path, "w", encoding="utf-8") as f:
                    f.write(text)
                d.text = text
        return result

    def semantic_tokens(self, rel):
        """textDocument/semanticTokens/full decoded to [(line, text, type, [modifiers])]."""
        d = self.open(rel)
        legend = self.capabilities["semanticTokensProvider"]["legend"]
        data = self.request("textDocument/semanticTokens/full", {"textDocument": {"uri": d.uri}})["data"]
        out = []
        line = start = 0
        for i in range(0, len(data), 5):
            dl, ds, length, typ, mods = data[i:i + 5]
            line += dl
            start = start + ds if dl == 0 else ds
            text = d.text_at({"start": {"line": line, "character": start}, "end": {"line": line, "character": start + length}})
            names = [m for b, m in enumerate(legend["tokenModifiers"]) if mods & (1 << b)]
            out.append((line, text, legend["tokenTypes"][typ], names))
        return out

    def request(self, method, params=None, **kw):
        return self.client.request(method, params, **kw)

    def close(self):
        self.client.close()
        self.fixture.cleanup()
