"""Who answers, and how. Qwen runs on this server and is free; Claude takes what is too hard for it."""

from __future__ import annotations

import base64
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.request
import uuid
from datetime import datetime
from pathlib import Path
from typing import IO, Any

from . import docs, web
from .store import Store

sys.path.append(os.environ.get("NIGHTSHIFT_HOME") or str(Path.home() / "nightshift"))
from nightshift import route  # noqa: E402  the same judge the terminal uses

QWEN = os.environ.get("NIGHTAPP_QWEN", "http://127.0.0.1:8090")
WAKE = os.environ.get("NIGHTAPP_WAKE", str(Path.home() / "server/ai/wake.sh"))
CLAUDE = os.environ.get("NIGHTAPP_CLAUDE", str(Path.home() / ".local/bin/claude"))
MODELS = {"claude": "sonnet", "opus": "opus", "haiku": "haiku"}
MODES = ("auto", "qwen", "claude", "opus")
FIRST_WORD = 25         # seconds; when Qwen is busy with a job, Claude answers
QWEN_HISTORY = 24_000   # characters; reading more takes the graphics card too long
QWEN_FILES = 8_000
TOOL_ROUNDS = 4
CLAUDE_QUIET = 240      # seconds without a sign of life

STYLE = """You are Night Shift, a friendly assistant in an app on the user's iPhone.
- Answer first, then only what is needed. Short sentences, plain words. The user is dyslexic: no walls of text.
- Use Markdown when it helps: short lists, **bold** for the key thing, code blocks for code.
- Messages are often dictated, so expect odd words and guess what was meant.
- Reply in the language of the message.
- You can search the web and open pages. Do that for anything recent, local or uncertain, and name the source \
as a Markdown link. Never say that you can't look something up."""


class Stopped(Exception):
    pass


class Failed(Exception):
    pass


class Live:
    """One answer while it is being written. A phone can leave and come back without missing a word."""

    def __init__(self, chat: str, message: int) -> None:
        self.chat, self.message = chat, message
        self.text = self.engine = self.note = self.error = ""
        self.done = self.stopped = False
        self.changed = threading.Condition()
        self._process: subprocess.Popen | None = None

    def set(self, **values: Any) -> None:
        with self.changed:
            for name, value in values.items():
                setattr(self, name, value)
            self.changed.notify_all()

    def write(self, text: str) -> None:
        if self.stopped:
            raise Stopped
        with self.changed:
            self.text += text
            self.note = ""
            self.changed.notify_all()

    def hold(self, process: subprocess.Popen | None = None) -> None:
        with self.changed:
            self._process = process
            if self.stopped and process:
                process.terminate()

    def stop(self) -> None:
        with self.changed:
            self.stopped = True
            if self._process:
                self._process.terminate()
            self.changed.notify_all()


def _today() -> str:
    return datetime.now().astimezone().strftime("[Clock, only for when the time matters: %A %d %B %Y, %H:%M %Z]")


class Brain:
    def __init__(self, store: Store, folder: Path) -> None:
        self.store = store
        self.cwd = folder / "claude"    # an empty folder: Claude's own copies of the chats are kept apart
        self.cwd.mkdir(parents=True, exist_ok=True)
        self.live: dict[int, Live] = {}
        self._lock = threading.Lock()

    # From the web server

    def start(self, chat: str, question: int, mode: str) -> Live:
        with self._lock:
            answer = self.store.add(chat, "assistant", status="busy")
            live = self.live[answer] = Live(chat, answer)
        threading.Thread(target=self._work, args=(live, question, mode), daemon=True).start()
        return live

    def busy(self, chat: str) -> Live | None:
        with self._lock:
            return next((one for one in self.live.values() if one.chat == chat and not one.done), None)

    def _work(self, live: Live, question: int, mode: str) -> None:
        status, error = "done", ""
        try:
            self._answer(live, question, mode)
            if not live.text.strip():
                raise Failed("I got an empty answer. Try again.")
        except Stopped:
            status = "stopped"
        except Failed as problem:
            status, error = "failed", str(problem)
        except Exception as problem:
            print("answer failed:", repr(problem), file=sys.stderr, flush=True)
            status, error = "failed", "Something went wrong on the server. Try again."
        if live.stopped:
            status, error = "stopped", ""
        self.store.run("UPDATE messages SET text = ?, engine = ?, status = ?, error = ? WHERE id = ?",
                       live.text.strip(), live.engine, status, error, live.message)
        self._name(live.chat)
        live.set(done=True, error=error, note="")
        time.sleep(60)      # a phone that comes back late can still read the end here
        with self._lock:
            self.live.pop(live.message, None)

    def _name(self, chat: str) -> None:
        """A first name at once; a better one later, when the local model has time."""
        row = self.store.chat(chat)
        if not row or row["title"]:
            return
        first = next((m for m in self.store.messages(chat) if m["role"] == "user"), None)
        if not first:
            return
        words = first["text"] or (first["files"][0]["name"] if first["files"] else "")
        quick = route.short_title(words) or "New chat"
        self.store.run("UPDATE chats SET title = ? WHERE id = ?", quick, chat)

        def better() -> None:
            name = route.title(QWEN, "", words) if first["text"] and self._awake() else ""
            if name:
                self.store.run("UPDATE chats SET title = ? WHERE id = ? AND title = ?", name, chat, quick)
        threading.Thread(target=better, daemon=True).start()

    # Choosing

    def _answer(self, live: Live, question: int, mode: str) -> None:
        history = [m for m in self.store.messages(live.chat) if m["id"] <= question]
        now = history[-1]
        engine = self._choose(live, history, now, mode)
        if engine == "qwen":
            try:
                return self._qwen(live, history)
            except Failed:
                if live.text or mode == "qwen":
                    raise
                engine = "haiku"        # a small question: the cheapest Claude is good enough
        try:
            self._claude(live, history, engine)
        except Failed:
            # Claude is at its limit or offline. Better a simple answer than none.
            if live.text or any(self._only_claude(f) for m in history for f in m["files"]):
                raise
            live.set(note="Claude can't right now, asking Qwen")
            self._qwen(live, history)

    def _choose(self, live: Live, history: list[dict], now: dict, mode: str) -> str:
        if any(self._only_claude(f) for m in history for f in m["files"]):
            return mode if mode == "opus" else "claude"
        if mode != "auto":
            return mode
        if asked := route.asked_for(now["text"]):
            return asked
        if sum(f["size"] for f in now["files"]) > QWEN_FILES:
            return "claude"
        live.set(note="Thinking")
        if not self._wake():
            return "claude"
        last = next((m["text"] for m in reversed(history[:-1]) if m["role"] == "assistant"), "")
        hard = route.is_hard(QWEN, "", now["text"] or "Look at this file.", last)
        return "qwen" if hard is False else "claude"

    @staticmethod
    def _only_claude(file: dict) -> bool:
        return file["kind"].startswith(("image/", "application/pdf"))

    # Qwen

    def _awake(self) -> bool:
        try:
            with urllib.request.urlopen(QWEN + "/health", timeout=2) as response:
                return response.status == 200
        except OSError:
            return False

    def _wake(self) -> bool:
        if self._awake():
            return True
        if not WAKE:
            return False
        try:
            subprocess.run([WAKE], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=40)
        except (OSError, subprocess.TimeoutExpired):
            return False
        return self._awake()

    def _with_files(self, message: dict, limit: int) -> str:
        parts = [message["text"]]
        for file in message["files"]:
            if self._only_claude(file):
                parts.append(f"[The user sent {file['name']}]")
                continue
            try:
                text = docs.text_of(self.store.path(file["id"]), file["kind"])
            except docs.Unreadable as problem:
                raise Failed(f"{file['name']}: {problem}") from problem
            cut = "\n[cut off]" if len(text) > limit else ""
            parts.append(f"<file name={json.dumps(file['name'])}>\n{text[:limit]}{cut}\n</file>")
        return "\n\n".join(p for p in parts if p)

    def _qwen(self, live: Live, history: list[dict]) -> None:
        if not self._wake():
            raise Failed("Qwen is not available right now.")
        live.set(engine="qwen", note="Thinking")
        talk: list[dict[str, Any]] = []
        size = 0
        for message in reversed(history):
            text = self._with_files(message, QWEN_FILES)
            size += len(text)
            if talk and size > QWEN_HISTORY:
                break
            if text:
                talk.insert(0, {"role": message["role"], "content": text})
        while talk[0]["role"] != "user":
            talk.pop(0)
        # The time is at the end, so the start stays the same and is read only once.
        talk[-1] = {**talk[-1], "content": f"{talk[-1]['content']}\n\n{_today()}"}
        messages = [{"role": "system", "content": STYLE}, *talk]
        for turn in range(TOOL_ROUNDS + 1):
            calls = self._qwen_turn(live, messages, tools=turn < TOOL_ROUNDS)
            if not calls:
                return
            messages.append({"role": "assistant", "content": "", "tool_calls": calls})
            for call in calls:
                name, arguments = call["function"]["name"], call["function"]["arguments"]
                live.set(note="Reading a page" if name == "web_fetch" else "Searching the web")
                messages.append({"role": "tool", "tool_call_id": call["id"], "content": web.use(name, arguments)})
                if live.stopped:
                    raise Stopped

    def _qwen_turn(self, live: Live, messages: list[dict], tools: bool) -> list[dict]:
        body = {"messages": messages, "stream": True, "max_tokens": 2500, "temperature": 0.6, "cache_prompt": True,
                "chat_template_kwargs": {"enable_thinking": False}, **({"tools": web.TOOLS} if tools else {})}
        request = urllib.request.Request(QWEN + "/v1/chat/completions", json.dumps(body).encode(),
                                         {"Content-Type": "application/json"})
        calls: dict[int, dict] = {}
        begun = bool(live.text)
        try:
            # The timeout counts between two pieces. The first one takes longest.
            with urllib.request.urlopen(request, timeout=FIRST_WORD if not begun and len(messages) < 12 else 60) as response:
                for raw in response:
                    if live.stopped:
                        raise Stopped       # closing the connection stops the model too
                    line = raw.decode("utf-8", "replace").strip()
                    if not line.startswith("data:") or line.endswith("[DONE]"):
                        continue
                    data = json.loads(line[5:])
                    if data.get("error"):
                        raise Failed("Qwen stopped with an error.")
                    for choice in data.get("choices") or []:
                        delta = choice.get("delta") or {}
                        for part in delta.get("tool_calls") or []:
                            call = calls.setdefault(part.get("index", 0), {
                                "id": part.get("id") or uuid.uuid4().hex, "type": "function",
                                "function": {"name": "", "arguments": ""}})
                            function = part.get("function") or {}
                            call["function"]["name"] += function.get("name") or ""
                            call["function"]["arguments"] += function.get("arguments") or ""
                        if text := delta.get("content"):
                            live.write(text)
        except (OSError, ValueError) as problem:
            raise Failed("Qwen is busy or did not answer.") from problem
        return [calls[index] for index in sorted(calls)]

    # Claude

    def _blocks(self, message: dict) -> list[dict]:
        """A message with its pictures and PDFs, the way Claude wants them."""
        blocks: list[dict] = []
        for file in message["files"]:
            if self._only_claude(file):
                blocks.append({"type": "document" if file["kind"] == "application/pdf" else "image", "source": {
                    "type": "base64", "media_type": file["kind"],
                    "data": base64.b64encode(self.store.path(file["id"]).read_bytes()).decode()}})
        text = self._with_files({**message, "files": [f for f in message["files"] if not self._only_claude(f)]},
                                docs.MAX_TEXT)
        return [*blocks, {"type": "text", "text": text or "Look at this."}]

    def _claude(self, live: Live, history: list[dict], engine: str) -> None:
        chat, model = self.store.chat(live.chat) or {}, MODELS[engine]
        now = history[-1]
        # Another model can't use what the first one remembered cheaply, so it starts its own copy.
        session = chat.get("session", "") if chat.get("session_model") == model else ""
        live.set(engine=engine, note="Thinking")
        try:
            self._claude_turn(live, history, now, model, session, chat.get("seen", 0) if session else 0)
        except LostSession:
            self._claude_turn(live, history, now, model, "", 0)

    def _claude_turn(self, live: Live, history: list[dict], now: dict, model: str, session: str, seen: int) -> None:
        blocks: list[dict] = []
        missed = [m for m in history[:-1] if m["id"] > seen and (m["text"] or m["files"])]
        if missed:
            blocks.append({"type": "text", "text": "<earlier_messages>"})
            for message in missed:
                who = "User" if message["role"] == "user" else "Assistant"
                if message["role"] == "user" and message["files"]:
                    blocks += [{"type": "text", "text": f"{who}:"}, *self._blocks(message)]
                else:
                    blocks.append({"type": "text", "text": f"{who}: {message['text']}"})
            blocks.append({"type": "text", "text": "</earlier_messages>\nThe user's new message:"})
        blocks += [*self._blocks(now), {"type": "text", "text": _today()}]
        name = session or str(uuid.uuid4())
        command = [
            CLAUDE, "-p", "--model", model, "--input-format", "stream-json", "--output-format", "stream-json",
            "--verbose", "--include-partial-messages", "--strict-mcp-config", "--disable-slash-commands",
            "--setting-sources=", "--tools", "WebSearch,WebFetch", "--allowedTools", "WebSearch,WebFetch",
            "--system-prompt", STYLE, "--resume" if session else "--session-id", name,
        ]
        keep = {k: v for k, v in os.environ.items() if not k.startswith(("ANTHROPIC_", "CLAUDE"))}
        process = subprocess.Popen(command, cwd=self.cwd, env=keep, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, text=True, encoding="utf-8", errors="replace")
        live.hold(process)
        self._forget(live.chat)     # until this answer is complete, that copy can't be trusted
        problems: list[str] = []
        reader = threading.Thread(target=self._collect, args=(process.stderr, problems), daemon=True)
        reader.start()
        quiet = Quiet(process, CLAUDE_QUIET)
        result: dict[str, Any] = {}
        try:
            try:
                process.stdin.write(json.dumps({"type": "user", "message": {"role": "user", "content": blocks}}) + "\n")
                process.stdin.close()
            except BrokenPipeError:
                pass
            for line in process.stdout:
                quiet.alive()
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                if event.get("type") == "stream_event":
                    self._claude_event(live, event["event"])
                elif event.get("type") == "result":
                    result = event
            process.wait(timeout=20)
        finally:
            quiet.done()
            live.hold(None)
            if process.poll() is None:
                process.kill()
                process.wait()
            reader.join(2)
            process.stdout.close()
        if live.stopped:
            raise Stopped
        said = f"{result.get('result') or ''} {' '.join(map(str, result.get('errors') or []))} {''.join(problems)}"
        if result.get("subtype") != "success" or result.get("is_error"):
            if session and "No conversation found" in said:
                raise LostSession
            print("claude failed:", said[:500], file=sys.stderr, flush=True)
            if re.search(r"limit", said, re.IGNORECASE):
                raise Failed("Claude is at its limit for now.")
            if re.search(r"log ?in|authenticat|oauth", said, re.IGNORECASE):
                raise Failed("Claude is logged out on the server. Run: claude")
            raise Failed("Claude did not answer. Try again.")
        self.store.run("UPDATE chats SET session = ?, session_model = ?, seen = ? WHERE id = ?",
                       name, model, live.message, live.chat)

    @staticmethod
    def _collect(stream: IO[str], lines: list[str]) -> None:
        with stream:
            lines.extend(stream)

    def _forget(self, chat: str) -> None:
        self.store.run("UPDATE chats SET session = '', seen = 0 WHERE id = ?", chat)

    @staticmethod
    def _claude_event(live: Live, event: dict) -> None:
        if event.get("type") == "content_block_start":
            block = event.get("content_block") or {}
            if block.get("type") == "tool_use":
                live.set(note="Reading a page" if block.get("name") == "WebFetch" else "Searching the web")
            elif block.get("type") == "text" and live.text and not live.text.endswith("\n"):
                live.write("\n\n")
        elif event.get("type") == "content_block_delta":
            delta = event.get("delta") or {}
            if delta.get("type") == "text_delta":
                live.write(delta.get("text", ""))


class LostSession(Exception):
    pass


class Quiet:
    """Ends a program that says nothing for too long."""

    def __init__(self, process: subprocess.Popen, limit: float) -> None:
        self._last, self._end = time.monotonic(), threading.Event()

        def watch() -> None:
            while not self._end.wait(5):
                if time.monotonic() - self._last > limit:
                    process.kill()
                    return
        threading.Thread(target=watch, daemon=True).start()

    def alive(self) -> None:
        self._last = time.monotonic()

    def done(self) -> None:
        self._end.set()
