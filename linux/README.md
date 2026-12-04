# Traccar reporter client for Linux laptops

A small GeoClue2-based reporter: it asks the system GeoClue2 service for a
real location fix (Wi-Fi positioning on most laptops) and POSTs it to a
Traccar server in OsmAnd format. There is no official Traccar desktop client
for Linux; this fills that gap.

## Install

```sh
sudo apt install geoclue-2.0 gir1.2-geoclue-2.0 python3-gi curl
# Whitelist this client as a system app in /etc/geoclue/geoclue.conf so the
# systemd service (running as root, outside any desktop session) is not
# blocked waiting for a desktop agent prompt:
#   [traccar-client]
#   allowed=true
#   system=true
#   users=
# Mozilla Location Service (GeoClue's default Wi-Fi geolocation backend)
# has been retired and returns 404 ("Query location SOUP error: Not Found"
# in the geoclue journal). Point the [wifi] section at a live
# Ichnaea-compatible geolocation service instead, e.g. BeaconDB:
#   [wifi]
#   enable=true
#   url=https://api.beacondb.net/v1/geolocate
sudo systemctl restart geoclue.service   # D-Bus activated; enable is not applicable
sudo install -m 0755 traccar-report /usr/local/bin/traccar-report
sudo install -m 0600 traccar-client.conf.example /etc/traccar-client.conf
sudo editor /etc/traccar-client.conf   # set TRACCAR_URL and TRACCAR_DEVICE_ID
sudo install -m 0644 traccar-client.service /etc/systemd/system/
sudo editor /etc/systemd/system/traccar-client.service  # set User= to the desktop user:
# GeoClue2 authorizes clients via the agent of the desktop session, so the
# service must run as the logged-in desktop user, not root.
sudo install -m 0644 traccar-client.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now traccar-client.timer
sudo /usr/local/bin/traccar-report     # one manual run; check /var/log/traccar-client.log
```

Config lives only in `/etc/traccar-client.conf`; the script contains no
server hostname or device id. If GeoClue returns no fix, the run logs the
exact error and exits non-zero — no location is ever fabricated.
GeoClue's "ipf fallback" results (IP geolocation of the public egress
address, badly wrong behind a VPN) are likewise rejected and logged, never
posted. Logs go to stdout (journal) and
`~/.local/state/traccar-client/traccar-client.log` for the service user.
