# traccar-laptop-client

Small, config-driven location reporters that post a laptop's real OS location
to a [Traccar](https://www.traccar.org/) server using the OsmAnd protocol.
Traccar ships official clients for Android and iOS only — these fill the
desktop gap for Linux, macOS, and Windows.

Each reporter:

1. Reads its configuration from a local `traccar-client.conf` (or the
   `TRACCAR_URL` / `TRACCAR_DEVICE_ID` environment variables) — **no server
   address or device ID is ever hardcoded in the code**.
2. Asks the operating system's location service for a fix:
   - **Linux:** GeoClue2 (D-Bus)
   - **macOS:** CoreLocation (small Swift helper, best deployed inside a
     signed app bundle so Location Services can grant it permission)
   - **Windows:** `Windows.Devices.Geolocation.Geolocator`
3. POSTs the fix to your Traccar server in OsmAnd format
   (`id`, `lat`, `lon`, `timestamp`, `accuracy`), e.g.
   `POST https://traccar.example.com/?id=your-device-id&lat=…&lon=…&timestamp=…&accuracy=…`
4. Runs automatically every 5 minutes (systemd timer / LaunchAgent /
   Scheduled Task) and logs every run locally.

## Accuracy — read this first

Laptop location is **Wi-Fi/network positioning, not GPS**. Expect accuracy
from tens of metres (good Wi-Fi positioning coverage) to none at all.
The Linux reporter deliberately **rejects GeoClue's IP-geolocation fallback
fix** (accuracy ≈ 25 km, and flat-out wrong behind a VPN) instead of posting
a misleading position. If your area's access points aren't in the Wi-Fi
positioning database (BeaconDB by default; Mozilla Location Service was
retired), you may get no fix until coverage exists or you configure a
different geolocation backend in `geoclue.conf`.

## Setup (all platforms)

1. In your Traccar server, create one device per laptop and note its
   unique ID.
2. Copy the folder for your OS, copy `traccar-client.conf.example` to
   `traccar-client.conf`, and fill in your own server URL and device ID.
   `traccar-client.conf` is git-ignored — never commit a real one.
3. Follow the per-OS README for install and the auto-run mechanism:
   - [linux/README.md](linux/README.md)
   - [macos/README.md](macos/README.md)
   - [windows/README.md](windows/README.md)

Platform notes that bite:

- **Linux:** GeoClue only authorizes clients through the desktop user's
  session agent — run the reporter as the desktop user, and whitelist it in
  `geoclue.conf` with `allowed=true` (see the Linux README).
- **macOS:** a bare command-line binary can register with locationd but
  can't receive a durable Location Services grant; wrap the helper in an
  app bundle with `NSLocationWhenInUseUsageDescription` and approve it once
  in System Settings → Privacy & Security → Location Services.
- **Windows:** Location consent for desktop apps must be on, or the
  reporter exits with a distinct `LOCATION_ACCESS_DENIED` code.

## License

MIT — see [LICENSE](LICENSE).
