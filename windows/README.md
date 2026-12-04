# Traccar reporter — Windows

Traccar has no official desktop client. This package fills the gap with a
**tray client**: a notification-area host that asks Windows Location
Services for the current position every 5 minutes and POSTs it to a
Traccar server in OsmAnd format.

Laptops/desktops usually have no GPS, so the position comes from Wi-Fi
positioning — expect building-level accuracy at best, and check the
reported `accuracy` value rather than assuming a precise fix.

## Files

| File | Purpose |
|---|---|
| `traccar-tray.ps1` | The tray client — the single reporter path. Tray icon with tooltip/menu showing the last successful post time, Pause / Report now / Exit, reporter loop every ~5 min, logs to `traccar-tray.log`. Refuses to start a second instance (mutex). |
| `traccar-report.ps1` | Standalone one-shot reporter (same Geolocation → OsmAnd POST logic) for manual testing only. Do not schedule it alongside the tray client. |
| `traccar-client.conf.example` | Config template — copy to `traccar-client.conf` and fill in your server URL + device id. |
| `install.ps1` | One-step install: writes the config, removes any legacy "Traccar Reporter" task, registers the "Traccar Tray Client" Scheduled Task at logon, starts the tray. |
| `uninstall.ps1` | Removes the tray task (and any legacy reporter task) and stops the tray process. |
| `traccar-report-task.xml` | Legacy Scheduled Task XML template for the one-shot reporter (alternative to `install.ps1` for the tray). |

## Install

1. In Traccar, create a device and note its **uniqueId**.
2. On the Windows machine, turn on location for desktop apps:
   **Settings → Privacy & security → Location** — *Location services* ON and
   *Allow desktop apps to access your location* ON. Without this the
   reporter logs `LOCATION_ACCESS_DENIED`.
3. From an elevated PowerShell in this folder:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1 `
       -ServerUrl 'https://traccar.example.com' -DeviceId 'your-device-id'
   ```

4. Confirm the tray icon appears (tooltip shows the last post time) and
   the device shows a fresh position in the Traccar web UI.

## Configuration

First match wins per setting: environment variables `TRACCAR_URL` /
`TRACCAR_DEVICE_ID`, then `traccar-client.conf` next to the script.
Real values belong only in the local `traccar-client.conf` on the target
machine — never commit them.

## Notes

- The task runs as the interactive user (not SYSTEM) so the per-user
  Location consent applies, and the tray icon lives in that session.
- Exactly one reporter path: the tray host. `install.ps1` removes the
  legacy per-run "Traccar Reporter" task if one exists.
- **PowerShell 5.1 quirk:** these scripts deliberately omit
  `[CmdletBinding()]`. With it, `$PSScriptRoot` used in `param()` defaults
  is unavailable when the script is run via `powershell -File` from Task
  Scheduler, and the process exits with code 1 before any code runs
  (verified empirically; the same script works when invoked nested).
- Every report appends one line to `traccar-tray.log` next to the script.
