# Night Shift

A calm chat app for the iPhone that talks to your own server.

- **Easy questions** go to a free model on the server (Qwen, llama.cpp). **Hard ones** go to Claude, by itself.
- Photos, PDFs, Word, Excel, PowerPoint, text and sound recordings.
- Dictate, or have a spoken conversation. The server turns speech into text; nothing goes to a speech company.
- Looks things up on the web, with the source.
- An answer keeps going when you lock your phone.

| Folder | What |
|---|---|
| `App/` | The iPhone app (SwiftUI, iOS 17) |
| `NightKit/` | Its logic, with tests. Also runs on Linux: `swift test --package-path NightKit` |
| `server/` | The server (Python, no dependencies). `bash server/install.sh` |

The server needs [Nightshift](server/nightapp/brain.py) in `~/nightshift` (it uses its judge), `llama-server` on port 8090,
Claude Code logged in, SearXNG on port 8888, and Tailscale. It only listens on the server itself, and Tailscale brings
it to your own devices, encrypted. Every request also needs the key.

What Claude answers goes to Anthropic: that message, its files, and the chat before it. The rest stays home.
