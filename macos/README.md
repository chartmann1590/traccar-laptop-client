# Traccar reporter client for macOS

A tiny, config-driven location reporter for a self-hosted
[Traccar](https://www.traccar.org) server. Traccar ships official
clients for iOS and Android only; this fills the gap for Mac laptops
and desktops using the same OsmAnd protocol.

## Pieces

- `traccar-loc.swift` — CoreLocation command-line helper. Prints
  `lat,lon,accuracyMeters` and exits. Build it with
  `swiftc -O -o traccar-loc traccar-loc.swift` (Xcode Command Line
  Tools are enough).
- `traccar-report.sh` — wrapper: reads the config, gets a fix from
  the helper, POSTs it to the server, logs every run to
  `traccar-client.log` next to the script.
- `traccar-client.conf.example` — copy to `traccar-client.conf` and
  set your server URL and this device's Traccar `uniqueId`. No
  personal values live in the code.
- `com.traccar.macos-client.plist` — LaunchAgent template: runs the
  wrapper at login and every 300 seconds.

## Install

```sh
mkdir -p ~/Library/TraccarClient
cp traccar-loc.swift traccar-report.sh ~/Library/TraccarClient/
cd ~/Library/TraccarClient
swiftc -O -o traccar-loc traccar-loc.swift
chmod +x traccar-report.sh
cp /path/to/traccar-client.conf.example traccar-client.conf
# edit traccar-client.conf with your values
./traccar-report.sh && tail traccar-client.log
```

Then install the LaunchAgent (replace `__INSTALL_DIR__` in the plist
with the install directory first):

```sh
cp com.traccar.macos-client.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.traccar.macos-client.plist
```

## Location permission (TCC)

macOS gates CoreLocation behind Location Services. The first run of
`traccar-loc` may prompt; if it returns an authorization error or
times out, allow the `traccar-loc` binary under
**System Settings → Privacy & Security → Location Services**.
Location Services must be enabled globally as well.
