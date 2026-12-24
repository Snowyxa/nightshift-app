"""Runs the real server with a pretend Qwen and a pretend Claude. No AI, no internet: python3 -m unittest."""

import http.client, io, json, os, stat, sys, tempfile, threading, time, unittest, uuid, zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
TMP = Path(tempfile.mkdtemp(prefix="nightapp-test-"))
ASKED = []          # what the pretend Qwen was asked
QWEN = {"up": True}


class FakeQwen(BaseHTTPRequestHandler):
    def log_message(self, *_): pass

    def do_GET(self):
        self.send_response(200 if QWEN["up"] else 503); self.end_headers()

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        ASKED.append(body)
        text = body["messages"][-1]["content"]
        self.send_response(200); self.end_headers()
        if not body.get("stream"):
            judge = "A or B?" in text
            answer = ("B" if "HARD" in text else "A") if judge else "Nice Name"
            return self.wfile.write(json.dumps({"choices": [{"message": {"content": answer}}]}).encode())
        def send(**delta): self.wfile.write(b"data: " + json.dumps({"choices": [{"delta": delta}]}).encode() + b"\n\n"); self.wfile.flush()
        if "TOOL" in text:
            send(tool_calls=[{"index": 0, "id": "1", "function": {"name": "web_fetch", "arguments": '{"url": "http://127'}}])
            send(tool_calls=[{"index": 0, "function": {"arguments": '.0.0.1/"}'}}])
        elif "SLOW" in text:
            try:
                for n in range(100): send(content=f"{n} "); time.sleep(0.05)
            except OSError: pass
        elif body["messages"][-1]["role"] == "tool": send(content="page: " + text)
        else: send(content="qwen "); send(content="héllo 🌙")
        self.wfile.write(b"data: [DONE]\n\n")


FAKE_CLAUDE = f"""#!{sys.executable}
import json, sys, os
a = sys.argv; m = json.loads(sys.stdin.readline())["message"]["content"]
json.dump({{"args": a, "content": m}}, open({str(TMP / 'claude.json')!r}, "w"))
t = " ".join(b.get("text", "[" + b["type"] + "]") for b in m)
def out(x): print(json.dumps(x), flush=True)
def end(**k): out({{"type": "result", **k}}); sys.exit()
if "--resume" in a and os.path.exists({str(TMP / 'lost')!r}): end(subtype="error_during_execution", is_error=True, errors=["No conversation found with session ID"])
if "LIMIT" in t: end(subtype="success", is_error=True, result="You've hit your limit")
out({{"type": "stream_event", "event": {{"type": "content_block_delta", "delta": {{"type": "text_delta", "text": "claude says hi"}}}}}})
end(subtype="success", is_error=False, result="claude says hi")
"""


def setUpModule():
    global SERVER, KEY
    qwen = ThreadingHTTPServer(("127.0.0.1", 0), FakeQwen); qwen.daemon_threads = True
    threading.Thread(target=qwen.serve_forever, daemon=True).start()
    fake = TMP / "claude"; fake.write_text(FAKE_CLAUDE); fake.chmod(fake.stat().st_mode | stat.S_IXUSR)
    os.environ.update(NIGHTAPP_QWEN=f"http://127.0.0.1:{qwen.server_port}", NIGHTAPP_CLAUDE=str(fake),
                      NIGHTAPP_WAKE="", NIGHTAPP_STATE=str(TMP / "state"), TALK_SOCKET=str(TMP / "talk.sock"))
    sys.path.insert(0, str(HERE.parent))
    from nightapp import __main__ as app
    os.environ["NIGHTAPP_WAKE"] = ""
    from nightapp import brain; brain.WAKE = ""
    SERVER = app.make(0); KEY = app.token()
    threading.Thread(target=SERVER.serve_forever, daemon=True).start()


def call(method, path, data=None, key=None, headers=None):
    c = http.client.HTTPConnection("127.0.0.1", SERVER.server_port, timeout=20)
    body = data if isinstance(data, bytes) else json.dumps(data).encode() if data is not None else None
    c.request(method, "/api" + path, body, {"Authorization": f"Bearer {KEY if key is None else key}", **(headers or {})})
    r = c.getresponse(); raw = r.read(); c.close()
    try: return r.status, json.loads(raw)
    except ValueError: return r.status, raw


def follow(answer, start=0):
    status, raw = call("GET", f"/answers/{answer}?from={start}")
    lines = [raw] if isinstance(raw, dict) else [json.loads(l) for l in raw.decode().splitlines()]
    return "".join(l.get("add", "") for l in lines), lines[-1]["message"]


def ask(chat, text, **more):
    status, d = call("POST", f"/chats/{chat}/messages", {"text": text, **more})
    assert status == 200, d
    return d["question"], follow(d["answer"]["id"])[1]


def claude(): return json.loads((TMP / "claude.json").read_text())
def said(): return " ".join(b.get("text", "") for b in claude()["content"])
def upload(name, data): return call("POST", "/files", data, headers={"X-Name": name})


class Tests(unittest.TestCase):
    def setUp(self):
        self.chat = str(uuid.uuid4()); QWEN["up"] = True; (TMP / "lost").unlink(missing_ok=True)

    def test_key_is_needed(self):
        for key in ("", "wrong", "é"):
            self.assertEqual(call("GET", "/hello", key=key.encode().decode("latin-1"))[0], 401)
        self.assertEqual(call("GET", "/hello")[0], 200)

    def test_connecting_a_phone(self):
        from nightapp import __main__ as app
        os.environ["NIGHTAPP_OWNER"] = "me@example.com"
        me, other = {"Tailscale-User-Login": "me@example.com"}, {"Tailscale-User-Login": "you@example.com"}
        pair = lambda who: call("GET", "/pair", key="", headers=who)
        self.assertEqual(pair(me)[0], 403)      # nobody asked for it on the server
        app.open_door()
        self.assertEqual(pair(me), (200, {"key": KEY}))
        self.assertEqual((pair(other)[0], pair({})[0]), (403, 403))
        def welcome(who):
            c = http.client.HTTPConnection("127.0.0.1", SERVER.server_port); c.request("GET", "/", headers=who); return c.getresponse().read().decode()
        self.assertIn("nightshift://pair", welcome(me)); self.assertNotIn(KEY, welcome(other))
        (app.STATE / "pairing").write_text("1"); self.assertNotIn(KEY, welcome(me))

    def test_status(self):
        ask(self.chat, "hi"); s = call("GET", "/status")[1]
        self.assertTrue(s["qwen"] and s["claude"] and not s["speech"] and s["week_qwen"] > 0)

    def test_easy_goes_to_qwen_hard_to_claude(self):
        self.assertEqual([ask(self.chat, "hi")[1][k] for k in ("engine", "text", "status")], ["qwen", "qwen héllo 🌙", "done"])
        self.assertEqual(ask(self.chat, "HARD one")[1]["engine"], "claude")
        self.assertIn("qwen héllo", said())     # Claude hears what it missed
        ask(self.chat, "HARD two")
        self.assertIn("--resume", claude()["args"]); self.assertNotIn("qwen héllo", said())

    def test_said_out_loud(self):
        self.assertEqual(ask(self.chat, "ask Claude to say hi")[1]["engine"], "claude")
        self.assertEqual(ask(self.chat, "HARD", mode="qwen")[1]["engine"], "qwen")

    def test_lost_session_starts_over(self):
        ask(self.chat, "HARD first"); (TMP / "lost").touch()
        self.assertEqual(ask(self.chat, "HARD second")[1]["status"], "done")
        self.assertIn("--session-id", claude()["args"]); self.assertIn("HARD first", said())

    def test_fallbacks(self):
        self.assertEqual(ask(self.chat, "HARD LIMIT")[1]["engine"], "qwen")
        QWEN["up"] = False
        self.assertEqual(ask(str(uuid.uuid4()), "hi")[1]["engine"], "claude")

    def test_private_pages_stay_private(self):
        self.assertIn("private addresses", ask(self.chat, "TOOL")[1]["text"])

    def test_stop_and_come_back(self):
        d = call("POST", f"/chats/{self.chat}/messages", {"text": "SLOW", "mode": "qwen"})[1]
        self.assertEqual(call("POST", f"/chats/{self.chat}/messages", {"text": "x"})[0], 409)
        time.sleep(0.6); call("POST", f"/answers/{d['answer']['id']}/stop")
        text, message = follow(d["answer"]["id"], 4)
        self.assertEqual(message["status"], "stopped"); self.assertTrue(message["text"].startswith("0 1 2"))

    def test_from_continues_exactly(self):
        d = call("POST", f"/chats/{self.chat}/messages", {"text": "SLOW", "mode": "qwen"})[1]
        time.sleep(0.5); text, message = follow(d["answer"]["id"], 6)
        self.assertEqual(("0 1 2 " + text).strip(), message["text"])

    def test_edit_replaces_the_rest(self):
        q, _ = ask(self.chat, "HARD old words"); ask(self.chat, "HARD later")
        ask(self.chat, "HARD new words", replace=q["id"])
        texts = [m["text"] for m in call("GET", f"/chats/{self.chat}")[1]["messages"]]
        self.assertEqual(texts, ["HARD new words", "claude says hi"]); self.assertNotIn("old words", said())

    def test_files(self):
        png = b"\x89PNG\r\n\x1a\n" + b"0" * 20
        s, f = upload("caf%C3%A9.png", png); self.assertEqual((s, f["name"], f["kind"]), (200, "café.png", "image/png"))
        self.assertEqual(ask(self.chat, "what is it", files=[f["id"]])[1]["engine"], "claude")
        self.assertEqual(claude()["content"][0]["type"], "image")
        self.assertEqual(call("GET", f"/files/{f['id']}")[1], png)
        call("DELETE", f"/chats/{self.chat}"); self.assertEqual(call("GET", f"/files/{f['id']}")[0], 404)
        self.assertEqual(upload("x.bin", b"\0\1\2")[0], 415)

    def test_office(self):
        def pack(**files):
            b = io.BytesIO()
            with zipfile.ZipFile(b, "w") as z:
                for n, t in files.items(): z.writestr(n.replace("__", "/").replace("_xml", ".xml"), t)
            return b.getvalue()
        w = pack(word__document_xml='<w:d xmlns:w="w"><w:p><w:r><w:t>Hello</w:t></w:r><w:r><w:t> Word</w:t></w:r></w:p></w:d>')
        x = pack(xl__workbook_xml='<w><sheets><sheet name="Costs"/></sheets></w>', xl__sharedStrings_xml="<s><si><t>Rent</t></si></s>",
                 xl__worksheets__sheet1_xml='<w><row><c r="A1" t="s"><v>0</v></c><c r="C1"><v>5</v></c></row></w>')
        for name, data, want in (("a.docx", w, "Hello Word"), ("b.xlsx", x, "Costs\nRent\t\t5")):
            s, f = upload(name, data); self.assertEqual(s, 200, f)
            ask(self.chat, "read", files=[f["id"]], mode="claude"); self.assertIn(want, said())
        self.assertEqual(upload("c.docx", b"PK\x03\x04broken")[0], 415)
        self.assertEqual(upload("d.docx", pack(word__document_xml='<!DOCTYPE x [<!ENTITY a "b">]><p>&a;</p>'))[0], 415)

    def test_chat_list(self):
        ask(self.chat, "bananas are 100% yellow"); time.sleep(0.3)
        find = lambda s: [c["id"] for c in call("GET", "/chats?search=" + s)[1]["chats"]]
        self.assertIn(self.chat, find("100%25")); self.assertNotIn(self.chat, find("zebra"))
        call("PATCH", f"/chats/{self.chat}", {"title": "Zebra"}); self.assertIn(self.chat, find("zebra"))
        call("DELETE", f"/chats/{self.chat}"); self.assertEqual(call("GET", f"/chats/{self.chat}")[0], 404)

    def test_speech_missing_is_said(self):
        self.assertEqual(call("POST", "/speech", b"\0" * 3200)[0], 503)

    def test_bad_requests(self):
        for data in ({"text": ""}, {"text": "x", "mode": "gpt"}, {"text": "x", "files": ["nope"]}, {"text": "x", "replace": 99999}):
            self.assertEqual(call("POST", f"/chats/{self.chat}/messages", data)[0], 400, data)


if __name__ == "__main__":
    unittest.main()
