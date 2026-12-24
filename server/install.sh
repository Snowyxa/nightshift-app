#!/usr/bin/env bash
# Installs or updates the Night Shift server on this computer. Run it again after a change.
#   bash server/install.sh            install, start, and show how to connect your iPhone
#   bash server/install.sh --remove   stop it (your chats stay)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
place=$HOME/.local/share/nightshift-app
unit=$HOME/.config/systemd/user/nightshift-app.service
door=8444       # the address for your iPhone; 8443 is Elysium
ts() { tailscale "$@" 2>/dev/null || sudo tailscale "$@"; }

if [ "${1:-}" = --remove ]; then
  systemctl --user disable --now nightshift-app 2>/dev/null || true
  ts serve --https=$door off || true
  rm -f "$unit"
  echo "Stopped. Your chats are still in ~/.local/state/nightshift-app"
  exit
fi

(cd "$here" && python3 -m unittest -q tests/test_server.py 2>/dev/null) || { echo "The tests failed, so nothing was changed."; exit 1; }

# The speech service learns one new thing: sound in, text back. A copy of the old file is kept.
talk=$HOME/server/talk/talk.py
if [ -f "$talk" ] && ! grep -q '"do") == "text"' "$talk"; then
  cp -p "$talk" "$talk.before-app"
  python3 - "$talk" "$here/talk_text.py.part" <<'PY'
import ast, sys
path, part = sys.argv[1:]
text, mark = open(path).read(), '        elif first.get("do") == "agent":'
if text.count(mark) != 1:
    sys.exit("talk.py looks different than expected; speech is not connected.")
new = text.replace(mark, open(part).read() + mark)
ast.parse(new)
open(path, "w").write(new)
PY
  systemctl --user restart homelab-talk
fi

mkdir -p "$place" "$(dirname "$unit")"
rm -rf "$place/nightapp"
cp -r "$here/nightapp" "$place/"
cat > "$unit" <<UNIT
[Unit]
Description=Night Shift for the iPhone

[Service]
WorkingDirectory=$place
ExecStart=/usr/bin/python3 -m nightapp serve
Restart=always
RestartSec=5
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
Environment=PYTHONUNBUFFERED=1 MALLOC_ARENA_MAX=2
NoNewPrivileges=yes

[Install]
WantedBy=default.target
UNIT
systemctl --user daemon-reload
systemctl --user enable -q nightshift-app
systemctl --user restart nightshift-app
sleep 1
systemctl --user is-active -q nightshift-app || { journalctl --user -u nightshift-app -n 20 --no-pager; exit 1; }

# "nightapp" lets a new iPhone connect.
mkdir -p "$HOME/.local/bin"
cat > "$HOME/.local/bin/nightapp" <<'RUN'
#!/bin/sh
cd "$HOME/.local/share/nightshift-app" && python3 -m nightapp pair || exit 1
name=$(tailscale status --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))')
echo "On your iPhone, with Tailscale on, open this in Safari within 15 minutes:"
echo
echo "   https://$name:8444"
echo
if command -v qrencode >/dev/null; then qrencode -t ANSIUTF8 "https://$name:8444"; fi
RUN
chmod +x "$HOME/.local/bin/nightapp"

# Only your own devices in Tailscale can open this.
if ! tailscale serve status 2>/dev/null | grep -q "127.0.0.1:8425"; then
  ts serve --bg --https=$door http://127.0.0.1:8425 >/dev/null || {
    echo "One thing needs your password. Type this:"
    echo "  sudo tailscale serve --bg --https=$door http://127.0.0.1:8425"
    exit 1
  }
fi
"$HOME/.local/bin/nightapp"
