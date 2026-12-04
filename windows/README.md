# Traccar reporter — Windows

Traccar has no official desktop client. This small PowerShell reporter fills
the gap: it asks Windows Location Services for the current position and POSTs
it to a Traccar server in OsmAnd format, on a Scheduled Task.

Laptops usually have no GPS, so the position comes from Wi-Fi positioning —
expect building-level accuracy at best, and check the reported `accuracy`
value rather than assuming a precise fix.

## Files

| File | Purpose |
|---|---|
| `traccar-report.ps1` | The reporter. Reads config, gets a Geoposition, POSTs it, logs to `traccar-report.log`. |
| `traccar-client.conf.example` | Config template — copy to `traccar-client.conf` and fill in your server URL + device id. |
| `install.ps1` | One-step install: writes the config, registers the Scheduled Task (logon + every 5 min), runs once. |
| `uninstall.ps1` | Removes the Scheduled Task. |
| `traccar-report-task.xml` | Task Scheduler XML template (alternative to `install.ps1`). |

## Install

1. In Traccar, create a device and note its **uniqueId**.
2. On the Windows machine, turn on location for desktop apps:
   **Settings → Privacy & security → Location** — *Location services* ON and
   *Allow desktop apps to access your location* ON. Without this the reporter
   exits with code 2 and logs `LOCATION_ACCESS_DENIED`.
3. From an elevated PowerShell in this folder:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1 `
       -ServerUrl 'https://traccar.example.com' -DeviceId 'your-device-id'
   ```

4. Confirm the device shows a fresh position in the Traccar web UI.

## Configuration

First match wins per setting: environment variables `TRACCAR_URL` /
`TRACCAR_DEVICE_ID`, then `traccar-client.conf` next to the script.
Real values belong only in the local `traccar-client.conf` on the target
machine — never commit them.

## Exit codes

`0` reported (HTTP 200) · `2` location access denied · `3` no position ·
`4` HTTP/network failure · `5` not configured (placeholders still set)

## Notes

- The task runs as the interactive user (not SYSTEM) so the per-user
  Location consent applies.
- Every run appends one line to `traccar-report.log` next to the script.
