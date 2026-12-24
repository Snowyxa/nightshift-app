"""Night Shift for the iPhone: a small private server for chats. Listens only on this computer; Tailscale
brings it to the phone, encrypted.

  python3 -m nightapp serve        run it
  python3 -m nightapp pair         let a new phone connect, for 15 minutes
"""

from __future__ import annotations

import hmac
import json
import os
import re
import secrets
import socket
import subprocess
import sys
import threading
import time
import traceback
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, quote, unquote, urlsplit

from . import brain as minds
from . import docs
from .brain import MODES, Brain, Live
from .store import Store

STATE = Path(os.environ.get("NIGHTAPP_STATE") or Path.home() / ".local/state/nightshift-app")
PORT = int(os.environ.get("NIGHTAPP_PORT") or 8425)
SPEECH = os.environ.get("TALK_SOCKET") or f"{os.environ.get('XDG_RUNTIME_DIR') or f'/run/user/{os.getuid()}'}/homelab-talk.sock"
MAX_JSON, MAX_FILE, MAX_AUDIO = 1_000_000, 25_000_000, 16000 * 2 * 60 * 15
CHAT = r"([0-9a-fA-F-]{36})"


class Problem(Exception):
    def __init__(self, status: int, text: str) -> None:
        self.status, self.text = status, text


def token() -> str:
    path = STATE / "token"
    STATE.mkdir(parents=True, exist_ok=True)
    os.chmod(STATE, 0o700)
    if not path.exists():
        handle = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(handle, "w") as file:
            file.write(secrets.token_urlsafe(32))
    return path.read_text().strip()


PAIRING = 15 * 60


def open_door() -> None:
    (STATE / "pairing").write_text(str(time.time() + PAIRING))
    os.chmod(STATE / "pairing", 0o600)


def door_open() -> bool:
    try:
        return time.time() < float((STATE / "pairing").read_text())
    except (OSError, ValueError):
        return False


def owner() -> str:
    """Who this server belongs to in Tailscale."""
    if name := os.environ.get("NIGHTAPP_OWNER"):
        return name
    try:
        status = json.loads(subprocess.run(["tailscale", "status", "--json"], capture_output=True, timeout=10).stdout)
        return str(status["User"][str(status["Self"]["UserID"])]["LoginName"])
    except (OSError, ValueError, KeyError, subprocess.TimeoutExpired):
        return ""


PAGE = """<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Night Shift</title><style>:root{color-scheme:light dark}body{font:19px/1.5 system-ui;max-width:24em;margin:18vh auto;
padding:0 24px;text-align:center;background:light-dark(#faf9f6,#12151f)}a{display:block;margin:32px 0;padding:16px;border-radius:16px;
background:#f2c14e;color:#18203a;font-weight:600;text-decoration:none}b{font-size:56px;color:#f2c14e}</style>
<b>&#9790;</b><h1>Night Shift</h1>%s</html>"""


def speech(audio: bytes) -> str:
    """The speech service of this server writes it down; the sound never leaves the house."""
    try:
        with socket.socket(socket.AF_UNIX) as line:
            line.settimeout(120)
            line.connect(SPEECH)
            line.sendall(json.dumps({"do": "text", "bytes": len(audio)}).encode() + b"\n" + audio)
            answer = b""
            while part := line.recv(65536):
                answer += part
        return str(json.loads(answer)["text"])
    except (OSError, ValueError, KeyError) as error:
        raise Problem(503, "Speech is not available right now.") from error


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 90
    store: Store
    brain: Brain
    key: str

    def log_message(self, *_: Any) -> None:
        pass    # paths and searches are private

    def _handle(self) -> None:
        self.sent = False
        try:
            url = urlsplit(self.path)
            if self.command == "GET" and url.path == "/":
                return self._welcome()
            if self.command == "GET" and url.path == "/api/pair":
                return self._send(200, {"key": self._new_phone()})
            given = self.headers.get("Authorization", "").removeprefix("Bearer ").encode()
            if not hmac.compare_digest(given, self.key.encode()):
                raise Problem(401, "This phone is not connected. Scan the code again.")
            for method, pattern, action in ROUTES:
                if method == self.command and (match := re.fullmatch(pattern, url.path)):
                    query = {name: values[0] for name, values in parse_qs(url.query).items()}
                    result = action(self, *match.groups(), **({"query": query} if action in WITH_QUERY else {}))
                    if not self.sent:
                        self._send(200, result if result is not None else {})
                    return
            raise Problem(404, "Not found.")
        except Problem as problem:
            self._send(problem.status, {"error": problem.text})
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            self.close_connection = True
        except Exception:
            traceback.print_exc()
            if not self.sent:
                self._send(500, {"error": "Something went wrong on the server."})

    do_GET = do_POST = do_PATCH = do_DELETE = _handle

    def _new_phone(self) -> str:
        """Gives the key to your own devices only, and only just after you asked for it on the server.
        Tailscale says who it is, and removes such a header when somebody else sends it."""
        who = self.headers.get("Tailscale-User-Login", "")
        if not door_open():
            raise Problem(403, "On your server, type: nightapp. Then try again within 15 minutes.")
        if not who or who != owner():
            raise Problem(403, "This only works from your own devices, with Tailscale on.")
        return self.key

    def _welcome(self) -> None:
        try:
            key = self._new_phone()
            link = f"nightshift://pair?url={quote('https://' + self.headers.get('Host', ''), safe='')}&key={quote(key, safe='')}"
            text = f'<p>Install the app first. Then tap:</p><a href="{link}">Connect this iPhone</a>'
        except Problem as problem:
            text = f"<p>{problem.text}</p>"
        body = (PAGE % text).encode()
        self.sent = True
        self.send_response(200)
        for name, value in (("Content-Type", "text/html; charset=utf-8"), ("Content-Length", str(len(body))),
                            ("Cache-Control", "no-store"), ("X-Frame-Options", "DENY"), ("Referrer-Policy", "no-referrer"),
                            ("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'")):
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def _send(self, status: int, data: Any) -> None:
        body = json.dumps(data, ensure_ascii=False).encode()
        self.sent = True
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        if status >= 400:       # part of the request may not have been read
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        self.wfile.write(body)

    def _body(self, limit: int) -> bytes:
        try:
            size = int(self.headers["Content-Length"])
        except (TypeError, ValueError):
            raise Problem(411, "The request has no length.") from None
        if not 0 <= size <= limit:
            raise Problem(413, "This is too big.")
        data = self.rfile.read(size)
        if len(data) != size:
            raise Problem(400, "The upload was cut off.")
        return data

    def _json(self) -> dict[str, Any]:
        try:
            data = json.loads(self._body(MAX_JSON) or b"{}")
        except ValueError:
            raise Problem(400, "I don't understand this request.") from None
        if not isinstance(data, dict):
            raise Problem(400, "I don't understand this request.")
        return data

    def _chat(self, chat: str) -> dict[str, Any]:
        found = self.store.chat(chat.lower())
        if not found:
            raise Problem(404, "This chat no longer exists.")
        return found

    # What the app can ask

    def hello(self) -> dict:
        return {"name": "Night Shift", "version": 1, "modes": MODES}

    def status(self) -> dict:
        """For the settings screen: what works right now. Wakes nothing up."""
        try:
            with urllib.request.urlopen(minds.QWEN + "/health", timeout=2) as response:
                qwen = response.status == 200
        except OSError:
            qwen = False
        count = self.store.one("SELECT count(*) AS n FROM chats") or {"n": 0}
        week = self.store.all("SELECT engine, count(*) AS n FROM messages WHERE role = 'assistant' AND created > ? "
                              "GROUP BY engine", time.time() - 7 * 86400)
        by = {row["engine"]: row["n"] for row in week}
        return {"server": socket.gethostname(), "qwen": qwen, "claude": os.access(minds.CLAUDE, os.X_OK),
                "speech": os.path.exists(SPEECH), "chats": count["n"], "week_qwen": by.get("qwen", 0),
                "week_claude": sum(by.get(name, 0) for name in minds.MODELS)}

    def delete_all(self) -> None:
        for chat in self.store.all("SELECT id FROM chats"):
            self.delete(chat["id"])

    def chats(self, query: dict) -> dict:
        return {"chats": self.store.chats(query.get("search", "")[:200])}

    def chat(self, chat: str) -> dict:
        row = self._chat(chat)
        return {"id": row["id"], "title": row["title"], "messages": [public(m) for m in self.store.messages(row["id"])]}

    def rename(self, chat: str) -> None:
        title = " ".join(str(self._json().get("title", "")).split())[:80]
        if not title:
            raise Problem(400, "A name can't be empty.")
        self.store.run("UPDATE chats SET title = ? WHERE id = ?", title, self._chat(chat)["id"])

    def delete(self, chat: str) -> None:
        if live := self.brain.busy(chat.lower()):
            live.stop()
        self.store.delete_chat(chat.lower())

    def ask(self, chat: str) -> dict:
        """The phone picks the id of a new chat, so a message that is sent twice can't make two chats."""
        data, chat = self._json(), chat.lower()
        text, mode, files = str(data.get("text", "")).strip(), data.get("mode", "auto"), data.get("files") or []
        if mode not in MODES or not isinstance(files, list) or len(files) > 10:
            raise Problem(400, "I don't understand this request.")
        if any(not isinstance(f, str) or not self.store.file(f) for f in files):
            raise Problem(400, "A file is gone. Add it again.")
        with ASKING:
            if self.brain.busy(chat):
                raise Problem(409, "I'm still answering your last message.")
            replace = data.get("replace")       # edit or try again: this message and the rest make place
            if replace is not None:
                old = self.store.message(int(replace))
                if not old or old["chat"] != chat or old["role"] != "user":
                    raise Problem(400, "This message no longer exists.")
                text, files = text or old["text"], files or [f["id"] for f in old["files"]]
                self.store.cut(chat, old["id"])
            if not text and not files:
                raise Problem(400, "Your message is empty.")
            self.store.new_chat(chat)
            question = self.store.add(chat, "user", text, files)
            live = self.brain.start(chat, question, mode)
        return {"question": public(self.store.message(question)), "answer": public(self.store.message(live.message))}

    def follow(self, message: str, query: dict) -> None:
        """Sends the answer piece by piece, one JSON object per line."""
        row = self.store.message(int(message))
        if not row:
            raise Problem(404, "This answer no longer exists.")
        try:
            place = max(int(query.get("from", 0)), 0)
        except ValueError:
            place = 0
        live = self.brain.live.get(int(message))
        self.sent = True
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Accel-Buffering", "no")
        self.send_header("Connection", "close")
        self.close_connection = True
        self.end_headers()

        def send(**data: Any) -> None:
            # Plain ASCII: the iPhone also splits lines at rare Unicode line breaks inside a text.
            self.wfile.write(json.dumps(data).encode() + b"\n")
            self.wfile.flush()

        before: tuple = ()
        while live:
            with live.changed:
                state = (live.engine, live.note)
                if len(live.text) <= place and state == before and not live.done:
                    if not live.changed.wait(15):
                        state = ()      # nothing new: send a sign of life
                    if len(live.text) <= place and (live.engine, live.note) == before and not live.done and state:
                        continue
                add, place = live.text[place:], max(place, len(live.text))
                before, done = (live.engine, live.note), live.done
            if done:
                break
            send(add=add, at=place, engine=before[0], note=before[1])
        row = self.store.message(int(message))
        if row:
            send(message=public(row), title=(self.store.chat(row["chat"]) or {}).get("title", ""))

    def stop(self, message: str) -> None:
        live: Live | None = self.brain.live.get(int(message))
        if live:
            live.stop()

    def upload(self) -> dict:
        data = self._body(MAX_FILE)
        name = Path(unquote(self.headers.get("X-Name", ""))).name or "file"
        if not data:
            raise Problem(400, "This file is empty.")
        try:
            kind = docs.sniff(data, name)
            file = self.store.add_file(name, kind, data)
            if not kind.startswith(("image/", "application/pdf")):
                if not docs.text_of(self.store.path(file["id"]), kind):
                    raise docs.Unreadable("I found no text in this file.")
        except docs.Unreadable as problem:
            raise Problem(415, str(problem)) from problem
        return file

    def file(self, key: str) -> None:
        file = self.store.file(key)
        if not file:
            raise Problem(404, "This file no longer exists.")
        data = self.store.path(key).read_bytes()
        self.sent = True
        self.send_response(200)
        self.send_header("Content-Type", file["kind"] if file["kind"].startswith("image/") else "application/octet-stream")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(data)

    def listen(self) -> dict:
        """Sound (16 kHz, 16 bit, one channel, no header) in, text out."""
        audio = self._body(MAX_AUDIO)
        return {"text": speech(audio[:len(audio) // 2 * 2])}


ASKING = threading.Lock()
ROUTES = [
    ("GET", "/api/hello", Handler.hello),
    ("GET", "/api/status", Handler.status),
    ("GET", "/api/chats", Handler.chats),
    ("DELETE", "/api/chats", Handler.delete_all),
    ("GET", f"/api/chats/{CHAT}", Handler.chat),
    ("PATCH", f"/api/chats/{CHAT}", Handler.rename),
    ("DELETE", f"/api/chats/{CHAT}", Handler.delete),
    ("POST", f"/api/chats/{CHAT}/messages", Handler.ask),
    ("GET", r"/api/answers/(\d{1,15})", Handler.follow),
    ("POST", r"/api/answers/(\d{1,15})/stop", Handler.stop),
    ("POST", "/api/files", Handler.upload),
    ("GET", "/api/files/([0-9a-f]{32})", Handler.file),
    ("POST", "/api/speech", Handler.listen),
]
WITH_QUERY = (Handler.chats, Handler.follow)


def public(message: dict[str, Any] | None) -> dict[str, Any]:
    keys = ("id", "role", "text", "files", "engine", "status", "error", "created")
    return {key: message[key] for key in keys} if message else {}


class Server(ThreadingHTTPServer):
    daemon_threads = True


def make(port: int = PORT) -> Server:
    Handler.key, Handler.store = token(), Store(STATE)
    Handler.brain = Brain(Handler.store, STATE)
    return Server(("127.0.0.1", port), Handler)


def main() -> None:
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command == "serve":
        server = make()

        def tidy() -> None:
            while True:
                Handler.store.tidy()
                time.sleep(3600 * 6)
        threading.Thread(target=tidy, daemon=True).start()
        server.serve_forever()
    elif command == "pair":
        token()
        open_door()
    else:
        print(__doc__)


if __name__ == "__main__":
    main()
