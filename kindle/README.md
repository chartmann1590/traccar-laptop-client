# Traccar client for Kindle (KOReader plugin)

A KOReader plugin that reports a Kindle e-reader's location to a
Traccar server. Built for a jailbroken Kindle Touch running KOReader
(legacy "kindle" package family), but it should work on any KOReader
device that has `iwlist`/`iwconfig` and Wi-Fi.

## The GUI

KOReader main menu → **Tools → Traccar**:

- **Status** — last post time and result, auto-post state and interval,
  next post due time.
- **Last post: …** — at a glance, without opening the status page.
- **Post location now** — one immediate fix + post.
- **Auto-post every 1 hour (3600s): on/off** — the toggle. The interval
  is shown in the menu itself and in the status page.

## Auto-post behaviour

While KOReader is running, the plugin posts shortly after startup,
again whenever the network (re)connects and the last post is stale,
and then every `interval_s` seconds from `config.lua`. The Kindle
default is **3600 s (1 hour)** — e-ink battery life matters more than
a 5-minute cadence (the laptop/desktop clients in this repo use
~5 min; the Kindle is deliberately different).

## Location source (no GPS)

Kindles have no GPS. The plugin scans nearby Wi-Fi BSSIDs
(`iwlist wlan0 scan`, falling back to the connected AP from
`iwconfig`) and queries **Apple WLOC** for the known locations of
those exact BSSIDs, then computes a signal-weighted centroid with
>1 km outlier rejection — the same method as the Linux client in
`../linux/`. Posted accuracy is derived from Apple's per-AP accuracy
plus the spread of the returned locations (typically ~90 m at home).

If WLOC knows none of the scanned BSSIDs, **nothing is posted** —
there is deliberately no IP-geolocation fallback, because an egress-IP
fix would be a precise-looking false location.

## Install

1. Copy `traccar.koplugin/` into KOReader's `plugins/` folder
   (on a Kindle: `/mnt/us/koreader/plugins/traccar.koplugin/`).
2. Edit the plugin's `config.lua`: your Traccar server URL and the
   device ID you created on the server. Real values live only in the
   on-device copy — never commit them.
3. Restart KOReader. The plugin logs to `traccar.log` in its own
   folder and keeps its last-post state in `traccar-state.lua`.

Posts use the OsmAnd protocol (HTTP POST to the server root with
`id`/`lat`/`lon`/`timestamp`/`accuracy` parameters), with a
non-default User-Agent (some CDNs reject the stock LuaSocket one).

## Files

- `_meta.lua` — plugin name/description for KOReader's plugin list.
- `main.lua` — menu, scheduling, status, toggle (KOReader glue).
- `traccar_core.lua` — scan → WLOC → post logic, with no KOReader UI
  dependencies, so it can also be run headless under KOReader's own
  `luajit` for testing.
- `config.lua` — per-device config (placeholders in this repo).
