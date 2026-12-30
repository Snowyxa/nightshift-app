# Night Shift for iPhone

Your own Night Shift, full screen on the iPhone. The app shows the same pages as the Windows app, straight from
your server, so it changes when the server does.

1. Install it with Elysium: Sources, Add, `Snowyxa/nightshift-app`.
2. Turn on Tailscale on the iPhone.
3. On the server, type `nightpair`.
4. Open the app and scan the code. You do this once.

The app only connects to an address inside your Tailscale (`.ts.net`) and asks first. It has no alerts: iOS only
gives those to a web page added to the Home Screen.

| Folder | What |
|---|---|
| `App/` | The iPhone app (SwiftUI and a web view, iOS 17) |
| `NightKit/` | Reading the code and the address, with tests |
| `server/` | The server of the first app. The app no longer uses it |
