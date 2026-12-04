# Traccar Client — Windows (GUI app)

Traccar has no official desktop client. This package is a **real GUI
application** (Windows Forms, PowerShell): a window with editable
Server URL / Device ID / reporting interval, a Start/Pause tracking
toggle, live status (running state, last successful post, last
coordinates/accuracy, last error) and a scrolling log. The GUI app
**is** the reporter — it runs the Geolocation → OsmAnd POST loop itself
on its own timer. There is no separate background command-line reporter.

A notification-area icon reflects the running status; double-clicking it
(or **Open** in its menu) shows the window, and its menu offers
Open / Pause / Quit. Closing the window minimizes to the tray.

Desktops/laptops usually have no GPS, so the position comes from Wi-Fi
positioning — expect building-level accuracy at best, and check the
reported `accuracy` value rather than assuming a precise fix.

## Files

| File | Purpose |
|---|---|
| `traccar-gui.ps1` | The GUI application and its internal reporting engine. Single-instance (mutex). Logs to `traccar-client.log`. |
| `traccar-client.conf.example` | Config template — copy to `traccar-client.conf`. The app reads/writes this same file from its window (Save button). |
| `install.ps1` | One-step install: writes the config, removes any legacy reporter tasks, registers the single "Traccar Client" logon task (GUI minimized to tray, tracking ON), creates a Desktop shortcut, starts the app. |
| `uninstall.ps1` | Removes the autostart task (and any legacy reporter tasks), the shortcut, and stops the app. |

## Install

1. In Traccar, create a device and note its **uniqueId**.
2. On the Windows machine, turn on location for desktop apps:
   **Settings → Privacy & security → Location** — *Location services* ON and
   *Allow desktop apps to access your location* ON. Without this the app
   logs a location-access-denied error in its status pane.
3. From an elevated PowerShell in this folder:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1 `
       -ServerUrl 'https://traccar.example.com' -DeviceId 'your-device-id'
   ```

4. Open the app from the tray icon or the Desktop shortcut and confirm
   the status pane shows a successful post; check the device in Traccar.

## Configuration

`traccar-client.conf` next to the script, `KEY=VALUE` lines:
`TRACCAR_URL`, `TRACCAR_DEVICE_ID`, `TRACCAR_INTERVAL_SECONDS`.
Environment variables of the same names override the file at startup.
Real values belong only in the local `traccar-client.conf` on the target
machine — never commit them.

## Notes

- **Exactly one autostart entry:** the "Traccar Client" logon task,
  launching the GUI app only (with `-Minimized`). `install.ps1` removes
  the legacy "Traccar Reporter" / "Traccar Tray Client" tasks if present.
- The task runs as the interactive user (not SYSTEM) so the per-user
  Location consent applies and the tray icon lives in that session.
- **PowerShell 5.1 quirk:** these scripts deliberately omit
  `[CmdletBinding()]`. With it, `$PSScriptRoot` used in `param()` defaults
  is unavailable when the script is run via `powershell -File` from Task
  Scheduler, and the process exits with code 1 before any code runs
  (verified empirically; the same script works when invoked nested).
- The posted timestamp comes from `DateTimeOffset.ToUnixTimeSeconds()`;
  deriving it from wall-clock local time shifts fixes by the UTC offset
  (verified live).
