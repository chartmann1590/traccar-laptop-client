# Traccar reporter client for Linux laptops

A small reporter that POSTs the laptop's location to a Traccar server in
OsmAnd format. There is no official Traccar desktop client for Linux;
this fills that gap.

Location sources, in order:

1. **Apple WLOC (primary)** — scans nearby Wi-Fi BSSIDs with `nmcli`,
   queries the public Apple WLOC endpoint
   (`https://gs-loc.apple.com/clls/wloc`, ARPC/protobuf, pure-Python
   implementation, no extra dependencies) for the known locations of
   those exact BSSIDs, and computes a signal-weighted centroid with
   >1 km outlier rejection. This is a genuine Wi-Fi fix: it depends only
   on BSSIDs heard locally, never on the machine's public IP, so a VPN
   egress cannot move it.
2. **GeoClue2 (fallback)** — a non-IP-fallback GeoClue fix.

GeoClue's "ipf fallback" results (IP geolocation of the public egress
address, badly wrong behind a VPN) are rejected and logged, never
posted — unless `TRACCAR_ALLOW_IP_FALLBACK=1` is set in the config, in
which case they are posted with accuracy forced to at least 25000 m.
No location is ever fabricated; failures log the exact error and exit
non-zero.

The OsmAnd POST carries a `traccar-laptop-client` User-Agent: some
proxies (e.g. Cloudflare) ban the stock Python-urllib signature
(error 1010) on sight.

## Install

```sh
sudo apt install network-manager geoclue-2.0 gir1.2-geoclue-2.0 python3-gi
sudo install -m 0755 traccar-report /usr/local/bin/traccar-report
sudo install -m 0600 traccar-client.conf.example /etc/traccar-client.conf
sudo editor /etc/traccar-client.conf   # set TRACCAR_URL and TRACCAR_DEVICE_ID
sudo install -m 0644 traccar-client.service /etc/systemd/system/
sudo editor /etc/systemd/system/traccar-client.service  # set User= to the desktop user
sudo install -m 0644 traccar-client.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now traccar-client.timer
sudo systemctl start traccar-client.service   # one manual run; check the journal
```

Config lives only in `/etc/traccar-client.conf`; the script contains no
server hostname or device id. Logs go to stdout (journal) and
`~/.local/state/traccar-client/traccar-client.log` for the service user.
