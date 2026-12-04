# Traccar client for macOS — GUI app (reporter of record)

A config-driven location reporter for a self-hosted
[Traccar](https://www.traccar.org) server. Traccar ships official
clients for iOS and Android only; this fills the gap for Mac laptops
and desktops using the same OsmAnd protocol.

**Current design (2026-12-04, supersedes the script reporter +
status-only menu-bar app):** ONE GUI app does everything. There are
**no background command-line jobs** — no reporter script agent, no
separate menu-bar agent. The single autostart entry on the machine
is the GUI app's own LaunchAgent.

## Pieces

- `traccar-gui.swift` — the GUI app: **TraccarClientGUI.app**.
  Settings/status window (Server URL, Device ID, interval, Save,
  Start/Pause, Post Now, live status), menu-bar item
  (Open Settings… / Pause-Start / Quit), owns the reporting timer.
  **Starts minimized by default**: it runs as an accessory app with
  the window ordered out — menu-bar icon only, no window at login.
  The window opens only via the menu-bar item, a `--show-window`
  launch argument, or the `~/Library/TraccarClient/.show-window`
  trigger file (polled every 2 s, used for remote screenshots).
  Minimized start is explicit in two places:
  `TRACCAR_START_MINIMIZED=1` in the conf file (saved setting,
  written back by the app's Save button) and in the autostart
  LaunchAgent's `EnvironmentVariables` (wins over the conf when set).
- `TraccarClientGUI-Info.plist` — the app bundle's Info.plist
  (install as `Contents/Info.plist`). Bundle id is
  `com.local.traccar-loc`, the same id as the location helper app.
- `com.local.traccar-client.gui.plist` — the ONLY LaunchAgent:
  RunAtLoad + KeepAlive, launches the app itself (not a script).
- `traccar-loc.swift` — CoreLocation helper. It is built once into
  its own app bundle, **TraccarLoc.app**, and authorized in Location
  Services. The GUI **never calls CoreLocation itself** — every fix
  comes from running the helper executable inside TraccarLoc.app as
  a subprocess. **Never modify, rebuild or re-sign the helper
  binary/bundle after it is authorized**: its locationd entry keys
  on the executable's cdhash, and touching it can void the grant.
- `traccar-client.conf.example` — copy to
  `~/Library/TraccarClient/traccar-client.conf` and set your server
  URL and this device's Traccar `uniqueId`. No personal values live
  in the code. Log: `~/Library/TraccarClient/traccar-client.log`
  (GUI lines are marked `GUI`).

## Install (fresh machine)

```sh
# 1. Location helper app (authorized once, then left untouched)
swiftc -O -o traccar-loc traccar-loc.swift
mkdir -p ~/Applications/TraccarLoc.app/Contents/MacOS
cp traccar-loc ~/Applications/TraccarLoc.app/Contents/MacOS/
# write TraccarLoc.app/Contents/Info.plist with
# CFBundleIdentifier = com.local.traccar-loc, then:
codesign --force --sign - --identifier com.local.traccar-loc ~/Applications/TraccarLoc.app
# Run the helper once and grant Location Services when prompted
# (or toggle it ON in System Settings → Privacy & Security →
# Location Services). Wi-Fi must be ON — a Mac has no GPS and
# CoreLocation fixes come from Wi-Fi AP scanning.

# 2. Config
mkdir -p ~/Library/TraccarClient
cp traccar-client.conf.example ~/Library/TraccarClient/traccar-client.conf
# edit traccar-client.conf with your values

# 3. GUI app
swiftc -O -o TraccarClientGUI traccar-gui.swift
mkdir -p ~/Applications/TraccarClientGUI.app/Contents/MacOS
cp TraccarClientGUI ~/Applications/TraccarClientGUI.app/Contents/MacOS/
cp TraccarClientGUI-Info.plist ~/Applications/TraccarClientGUI.app/Contents/Info.plist
codesign --force --sign - --identifier com.local.traccar-loc ~/Applications/TraccarClientGUI.app

# 4. The one and only autostart entry
sed "s|__HOME__|$HOME|g" com.local.traccar-client.gui.plist > ~/Library/LaunchAgents/com.local.traccar-client.gui.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.local.traccar-client.gui.plist
```

Verify: the app process is running, the menu-bar item is present,
no window is open, a `GUI … OK … http=200` line lands in
`traccar-client.log`, and the position is stored on the server.

## Retiring the old design

Machines that ran the earlier design must have BOTH old agents
removed (only after the GUI is verified posting):

```sh
launchctl bootout gui/$(id -u)/com.traccar.macos-client        # reporter script agent
launchctl bootout gui/$(id -u)/com.local.traccar-loc.menubar   # status-only menu-bar agent
rm ~/Library/LaunchAgents/com.traccar.macos-client.plist \
   ~/Library/LaunchAgents/com.local.traccar-loc.menubar.plist
```

TraccarLoc.app itself stays — it is the GUI's location engine (an
app bundle, with no LaunchAgent of its own), not a background job.
`traccar-menu.swift` / `com.local.traccar-loc.menubar.plist` remain
in this folder only as history of the retired design; do not
install them.

## Location permission (TCC)

macOS gates CoreLocation behind Location Services. The authorization
belongs to TraccarLoc.app; if fixes start failing with an
authorization error, check that the helper app is still toggled ON
under **System Settings → Privacy & Security → Location Services**
(and that Location Services is enabled globally, and Wi-Fi is on).
Do not re-sign or replace the helper to "fix" it — check the toggle
first.
