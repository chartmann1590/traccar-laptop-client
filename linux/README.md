# Traccar client for Linux laptops — GUI app (the only reporter)

A proper desktop GUI (Python + GTK 3) that is the **only** Traccar
thing on the machine. There are no background command-line jobs: no
systemd timer/service, no cron entry, no separate reporter script,
and no separate tray applet.

## What it does

- Real window: Server URL, Device ID, reporting interval
  (seconds), Start/Pause tracking, Report now, Save settings, and
  live status (tracking state, last successful post time, last
  coordinates/accuracy, last error).
- Tray indicator owned by the same app: icon reflects state
  (OK / paused / failed); menu offers Open / Pause-or-Resume / Quit.
  Closing the window hides it to the tray; reporting continues.
- The GUI itself performs the timed reporting. The reporting engine
  is embedded in `traccar-gui.py` (the same code that used to be the
  command-line `traccar-report`): Apple WLOC Wi-Fi fix primary
  (nmcli BSSID scan → Apple WLOC, signal-weighted centroid, >1 km
  outlier rejection), GeoClue2 non-IP fallback, OsmAnd POST.
  GeoClue IP-fallback fixes are rejected unless
  `TRACCAR_ALLOW_IP_FALLBACK=1` (then posted with accuracy ≥ 25000 m).
  No location is ever fabricated.
- **Always starts minimised to the tray.** The app setting
  `TRACCAR_START_MINIMIZED` defaults to `1` (true), and the autostart
  entry also passes `--minimized`. No window pops up at login; the
  window appears only via the tray's Open item or by launching the
  app again while it runs (single-instance activation).
- Auto-start: `~/.config/autostart/traccar-gui.desktop` at login,
  tracking ON by default. Because the reporter lives in the GUI,
  positions post only while the desktop user is logged in —
  boot-before-login posting is the one behaviour given up versus the
  old systemd timer (which must be removed; see below).

## Settings

Same `/etc/traccar-client.conf` (KEY=VALUE) the command-line client
used — no format break:

```
TRACCAR_URL=https://traccar.example.com
TRACCAR_DEVICE_ID=your-device-id
TRACCAR_INTERVAL_SECONDS=300
TRACCAR_START_MINIMIZED=1
#TRACCAR_ALLOW_IP_FALLBACK=0
```

The file is owned by the desktop user (mode 0600) so the GUI can
save settings without elevation. `write_config` preserves comments
and unrelated keys; if the config directory is not writable by the
user it writes the file in place instead of via a temp file.

Logs: `~/.local/state/traccar-client/traccar-client.log` (same file
the old reporter used). A small `gui-state.json` next to it records
pid/tracking/interval/last-post for external health checks.

## Install

```sh
sudo apt install network-manager geoclue-2.0 python3-gi gir1.2-ayatanaappindicator3-0.1
sudo install -m 0755 traccar-gui.py /usr/local/bin/traccar-gui.py
sudo install -m 0600 traccar-client.conf.example /etc/traccar-client.conf
sudo editor /etc/traccar-client.conf   # set URL + device id
sudo chown <desktop-user>:<desktop-user> /etc/traccar-client.conf
mkdir -p ~/.config/autostart
cp traccar-gui.desktop ~/.config/autostart/
python3 /usr/local/bin/traccar-gui.py --minimized &   # or log in again
```

## Removing the old command-line client (required consolidation)

Once the GUI is proven posting, remove every background piece so
exactly one reporter exists:

```sh
systemctl disable --now traccar-client.timer
systemctl stop traccar-client.service
rm -f /etc/systemd/system/traccar-client.service /etc/systemd/system/traccar-client.timer
rm -f /usr/local/bin/traccar-report /usr/local/bin/traccar-tray.py
rm -f ~/.config/autostart/traccar-tray.desktop
systemctl daemon-reload
# verify: no traccar entries in `systemctl list-timers --all`,
# no traccar cron entries, exactly one autostart .desktop (the GUI),
# exactly one traccar process (the GUI).
```
