#!/usr/bin/env python3
"""Traccar client GUI for Linux laptops — the GUI IS the reporter.

A proper desktop application (GTK 3) that replaces both the old
command-line systemd-timer reporter and the status-only tray applet:

  * A real window with editable Server URL, Device ID and reporting
    interval, a Start/Pause tracking control, a Save button, and live
    status (running/paused, last successful post time, last
    coordinates/accuracy, last error).
  * A tray indicator whose icon reflects the reporting state; its menu
    offers Open / Pause-or-Resume / Quit. Closing the window hides it
    to the tray; the app keeps reporting.
  * The app itself performs the timed reporting with the reporting
    engine embedded in this file (the same code that used to be the
    command-line traccar-report): Apple WLOC Wi-Fi fix primary,
    GeoClue non-IP fallback, OsmAnd POST. It appends to the same log
    file (~/.local/state/traccar-client/traccar-client.log), so log
    history is continuous across the upgrade. There are NO background
    command-line jobs: no systemd timer/service, no cron entry, no
    separate reporter script and no separate tray applet — this GUI
    app is the only Traccar thing on the machine.
  * Settings live in the same /etc/traccar-client.conf (KEY=VALUE)
    the command-line client used — no format break. One optional key
    is added: TRACCAR_INTERVAL_SECONDS (default 300). The file is
    owned by the desktop user so the GUI can save without elevation;
    the old reporter only ever read it.

Single instance: a second launch (e.g. from the applications menu)
re-opens the window of the running instance instead of starting a
second reporter. A PID lock file is a second line of defence.

Auto-start: ~/.config/autostart/traccar-gui.desktop launches the app
at login, minimised to the tray, with tracking ON by default.

IMPORTANT — session requirement: because the reporter lives in
this GUI, positions are posted only while the desktop user is logged
in (autostart at login covers the normal case). Boot-before-login
posting is the one behaviour given up; on a personal laptop the user
logs in at boot. In exchange there is exactly one reporter, owned by
the window the user can see and pause.
"""
import datetime
import json
import math
import os
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

import gi

try:
    gi.require_version("AyatanaAppIndicator3", "0.1")
    from gi.repository import AyatanaAppIndicator3 as AppIndicator
except (ValueError, ImportError):
    gi.require_version("AppIndicator3", "0.1")
    from gi.repository import AppIndicator3 as AppIndicator

gi.require_version("Gtk", "3.0")
from gi.repository import GLib, Gtk

CONFIG = "/etc/traccar-client.conf"
STATE_DIR = os.path.expanduser("~/.local/state/traccar-client")
LOG = os.path.join(STATE_DIR, "traccar-client.log")
STATE_FILE = os.path.join(STATE_DIR, "gui-state.json")
LOCK_FILE = os.path.join(STATE_DIR, "gui.lock")
DEFAULT_INTERVAL = 300

ICON_OK = "network-transmit-receive"
ICON_PAUSED = "media-playback-pause"
ICON_ERROR = "dialog-warning"


# ---------- config ----------

def read_config():
    """Return dict of KEY=VALUE from the shared config file."""
    cfg = {}
    try:
        with open(CONFIG, encoding="utf-8") as fh:
            for raw in fh:
                raw = raw.strip()
                if not raw or raw.startswith("#") or "=" not in raw:
                    continue
                key, value = raw.split("=", 1)
                cfg[key.strip()] = value.strip()
    except OSError:
        pass
    return cfg


def write_config(url, device_id, interval_s):
    """Update URL / device id / interval in place, preserving any other
    keys and comments already in the file. Same KEY=VALUE format."""
    lines = []
    seen = set()
    try:
        with open(CONFIG, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except OSError:
        lines = []
    values = {
        "TRACCAR_URL": url.rstrip("/"),
        "TRACCAR_DEVICE_ID": device_id,
        "TRACCAR_INTERVAL_SECONDS": str(int(interval_s)),
    }
    out = []
    for raw in lines:
        stripped = raw.strip()
        if stripped and not stripped.startswith("#") and "=" in stripped:
            key = stripped.split("=", 1)[0].strip()
            if key in values:
                out.append(f"{key}={values[key]}")
                seen.add(key)
                continue
        out.append(raw)
    for key, value in values.items():
        if key not in seen:
            out.append(f"{key}={value}")
    content = "\n".join(out) + "\n"
    tmp = CONFIG + ".tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as fh:
            fh.write(content)
        os.replace(tmp, CONFIG)
    except OSError:
        # The config directory (e.g. /etc) is root-owned even though
        # the file itself belongs to the desktop user, so creating the
        # temp file next to it fails: write in place instead.
        with open(CONFIG, "w", encoding="utf-8") as fh:
            fh.write(content)


def parse_interval(cfg):
    try:
        val = int(cfg.get("TRACCAR_INTERVAL_SECONDS", "") or DEFAULT_INTERVAL)
    except ValueError:
        val = DEFAULT_INTERVAL
    return max(30, min(86400, val))


# ---------- reporter engine (embedded; formerly traccar-report) ----------
import datetime
import math
import os
import re
import subprocess
import sys
import time
import urllib.parse
import urllib.request

CONFIG = "/etc/traccar-client.conf"
STATE_LOG = os.path.expanduser("~/.local/state/traccar-client/traccar-client.log")
WLOC_URL = "https://gs-loc.apple.com/clls/wloc"


def log(msg):
    line = f"{datetime.datetime.now(datetime.timezone.utc).isoformat()} {msg}"
    print(line, flush=True)
    for path in ("/var/log/traccar-client.log", STATE_LOG):
        try:
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "a", encoding="utf-8") as fh:
                fh.write(line + "\n")
            break
        except OSError:
            continue


def load_config():
    cfg = {}
    with open(CONFIG, encoding="utf-8") as fh:
        for raw in fh:
            raw = raw.strip()
            if not raw or raw.startswith("#") or "=" not in raw:
                continue
            key, value = raw.split("=", 1)
            cfg[key.strip()] = value.strip()
    url = cfg.get("TRACCAR_URL", "").rstrip("/")
    device_id = cfg.get("TRACCAR_DEVICE_ID", "")
    if not url or not device_id:
        raise ValueError(f"TRACCAR_URL and TRACCAR_DEVICE_ID must be set in {CONFIG}")
    allow_ip = cfg.get("TRACCAR_ALLOW_IP_FALLBACK", "0") == "1"
    return url, device_id, allow_ip


# ---------- Wi-Fi scan ----------

BSSID_RE = re.compile(r"^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$")


def scan_bssids(limit=12):
    """Return [(bssid_lower, signal_percent)] strongest first, via nmcli."""
    try:
        subprocess.run(["nmcli", "dev", "wifi", "rescan"],
                       capture_output=True, timeout=30)
    except Exception:
        pass  # a cached scan is still usable
    best = {}
    # A list issued while a rescan is in flight can come back nearly
    # empty; retry a few times and keep the fullest scan seen.
    for _attempt in range(3):
        out = subprocess.run(
            ["nmcli", "-t", "-f", "BSSID,SIGNAL", "dev", "wifi", "list"],
            capture_output=True, text=True, timeout=60,
        ).stdout
        cur = _parse_scan(out)
        if len(cur) > len(best):
            best = cur
        if len(best) >= 5:
            break
        time.sleep(4)
    aps = sorted(best.items(), key=lambda kv: -kv[1])
    return aps[:limit]


def _parse_scan(out):
    best = {}
    for line in out.splitlines():
        # nmcli -t escapes ':' inside fields as '\:'
        parts = line.replace("\\:", "\x00").split(":")
        if len(parts) < 2:
            continue
        bssid = parts[0].replace("\x00", ":").strip().lower()
        if not BSSID_RE.match(bssid) or bssid == "00:00:00:00:00:00":
            continue
        try:
            sig = int(parts[1])
        except ValueError:
            sig = 0
        if bssid not in best or sig > best[bssid]:
            best[bssid] = sig
    return best


# ---------- Apple WLOC (pure-python protobuf) ----------

def _varint(n):
    n &= (1 << 64) - 1
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def _f_var(num, val):
    return _varint((num << 3) | 0) + _varint(val)


def _f_len(num, data):
    if isinstance(data, str):
        data = data.encode()
    return _varint((num << 3) | 2) + _varint(len(data)) + data


def _read_varint(buf, i):
    shift = 0
    result = 0
    while True:
        b = buf[i]
        i += 1
        result |= (b & 0x7F) << shift
        if not (b & 0x80):
            return result, i
        shift += 7


def _parse_fields(buf):
    i = 0
    fields = []
    while i < len(buf):
        key, i = _read_varint(buf, i)
        num, wt = key >> 3, key & 7
        if wt == 0:
            v, i = _read_varint(buf, i)
            fields.append((num, wt, v))
        elif wt == 2:
            ln, i = _read_varint(buf, i)
            fields.append((num, wt, buf[i:i + ln]))
            i += ln
        elif wt == 5:
            fields.append((num, wt, buf[i:i + 4])); i += 4
        elif wt == 1:
            fields.append((num, wt, buf[i:i + 8])); i += 8
        else:
            break
    return fields


def _signed(v):
    return v - (1 << 64) if v >= (1 << 63) else v


def wloc_query(bssids):
    """Return {bssid: (lat, lon, horizontal_accuracy_m)} from Apple WLOC.

    AppleWLoc protobuf (pb/BSSIDApple.proto): wifi_devices=2 (WifiDevice
    {bssid=1, location=2}), num_cell_results=3, num_wifi_results=4;
    Location{latitude=1, longitude=2, horizontal_accuracy=3} as int64
    degrees * 1e8. Wrapped in the classic ARPC header used by locationd.
    """
    payload = b""
    for b in bssids:
        payload += _f_len(2, _f_len(1, b))
    payload += _f_var(3, 0)   # no cell results
    payload += _f_var(4, 0)   # 0 = return nearby results too
    header = (b"\x00\x01\x00\x05en_US\x00\x13com.apple.locationd"
              b"\x00\x0a8.1.12B411\x00\x00\x00\x01"
              + len(payload).to_bytes(4, "big"))
    req = urllib.request.Request(
        WLOC_URL, data=header + payload, method="POST",
        headers={"User-Agent": "locationd/1753.17 CFNetwork/889.9 Darwin/17.2.0",
                 "Content-Type": "application/x-www-form-urlencoded"})
    with urllib.request.urlopen(req, timeout=25) as resp:
        body = resp.read()
    results = {}
    for num, wt, val in _parse_fields(body[10:]):
        if num != 2 or wt != 2:
            continue
        bssid = None
        loc = None
        for n2, w2, v2 in _parse_fields(val):
            if n2 == 1 and w2 == 2:
                bssid = v2.decode(errors="replace").lower()
                # Apple returns BSSIDs without zero-padding on some octets
                bssid = ":".join(o.zfill(2) for o in bssid.split(":"))
            elif n2 == 2 and w2 == 2:
                lat = lon = acc = None
                for n3, w3, v3 in _parse_fields(v2):
                    if w3 != 0:
                        continue
                    if n3 == 1:
                        lat = _signed(v3) * 1e-8
                    elif n3 == 2:
                        lon = _signed(v3) * 1e-8
                    elif n3 == 3:
                        acc = _signed(v3)
                if lat is not None and lon is not None and not (lat == -180 and lon == -180):
                    loc = (lat, lon, acc)
        if bssid and loc:
            results[bssid] = loc
    return results


def get_fix_wloc():
    """Return (lat, lon, accuracy_m, description) from scan + Apple WLOC."""
    aps = scan_bssids()
    if not aps:
        raise RuntimeError("nmcli scan returned no BSSIDs")
    signals = dict(aps)
    found = wloc_query([b for b, _ in aps])
    hits = [(b, found[b], signals[b]) for b, _ in aps if b in found]
    if not hits:
        raise RuntimeError(
            f"WLOC returned no locations for {len(aps)} scanned BSSIDs")
    # Outlier rejection around the median of returned locations.
    lats = sorted(h[1][0] for h in hits)
    lons = sorted(h[1][1] for h in hits)
    mlat, mlon = lats[len(lats) // 2], lons[len(lons) // 2]
    kept = []
    for b, (lat, lon, acc), sig in hits:
        d = math.hypot((lat - mlat) * 111320.0,
                       (lon - mlon) * 111320.0 * math.cos(math.radians(mlat)))
        if d <= 1000.0:
            kept.append((b, lat, lon, acc, sig, d))
    if not kept:
        raise RuntimeError("all WLOC results were >1km outliers")
    tw = wlat = wlon = wacc = 0.0
    for b, lat, lon, acc, sig, d in kept:
        a = float(acc) if acc and acc > 0 else 100.0
        w = (max(sig, 5) / 100.0) ** 2 / max(a, 20.0)
        tw += w
        wlat += lat * w
        wlon += lon * w
        wacc += a * w
    lat, lon = wlat / tw, wlon / tw
    spread = max(math.hypot((k[1] - lat) * 111320.0,
                            (k[2] - lon) * 111320.0 * math.cos(math.radians(lat)))
                 for k in kept) if len(kept) > 1 else 0.0
    accuracy = max(25.0, min(500.0, wacc / tw + min(spread, 200.0) / 2.0))
    desc = f"apple-wloc wifi aps={len(kept)}/{len(aps)}"
    return lat, lon, accuracy, desc


# ---------- GeoClue2 fallback ----------

def get_fix_geoclue(timeout_s=90, allow_ip=False):
    """Return (lat, lon, accuracy_m, description) from GeoClue2.

    Polls until a non-fallback fix appears; an IP-fallback fix is only
    returned when allow_ip is set (accuracy forced to >=25000 m).
    """
    import gi

    gi.require_version("Gio", "2.0")
    from gi.repository import Gio, GLib

    dest = "org.freedesktop.GeoClue2"
    conn = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)

    def call(path, iface, method, params, timeout_ms=120000):
        return conn.call_sync(
            dest, path, iface, method, params, None,
            Gio.DBusCallFlags.NONE, timeout_ms, None,
        )

    def get_prop(path, iface, prop):
        variant = call(
            path, "org.freedesktop.DBus.Properties", "Get",
            GLib.Variant("(ss)", (iface, prop)), 30000,
        )
        return variant.unpack()[0]

    def set_prop(path, iface, prop, value):
        call(
            path, "org.freedesktop.DBus.Properties", "Set",
            GLib.Variant("(ssv)", (iface, prop, value)), 30000,
        )

    client_path = call(
        "/org/freedesktop/GeoClue2/Manager",
        "org.freedesktop.GeoClue2.Manager", "GetClient",
        GLib.Variant("()", ()),
    ).unpack()[0]
    client_iface = "org.freedesktop.GeoClue2.Client"
    set_prop(client_path, client_iface, "DesktopId", GLib.Variant("s", "traccar-client"))
    set_prop(client_path, client_iface, "RequestedAccuracyLevel", GLib.Variant("u", 8))
    set_prop(client_path, client_iface, "DistanceThreshold", GLib.Variant("u", 0))
    set_prop(client_path, client_iface, "TimeThreshold", GLib.Variant("u", 0))
    call(client_path, client_iface, "Start", GLib.Variant("()", ()))
    try:
        deadline = time.time() + timeout_s
        last_seen = None
        while time.time() < deadline:
            location_path = get_prop(client_path, client_iface, "Location")
            if location_path and location_path != "/":
                loc_iface = "org.freedesktop.GeoClue2.Location"
                lat = get_prop(location_path, loc_iface, "Latitude")
                lon = get_prop(location_path, loc_iface, "Longitude")
                acc = get_prop(location_path, loc_iface, "Accuracy")
                desc = get_prop(location_path, loc_iface, "Description") or ""
                last_seen = (lat, lon, acc, desc)
                if lat and lon and not (lat == 0 and lon == 0):
                    if "fallback" not in desc.lower():
                        return float(lat), float(lon), float(acc or 0), desc
                    if allow_ip:
                        return float(lat), float(lon), max(float(acc or 0), 25000.0), desc + " (ip-fallback accepted by config)"
            time.sleep(5)
        raise RuntimeError(
            f"no acceptable GeoClue fix within {timeout_s}s; last seen: {last_seen}"
        )
    finally:
        try:
            call(client_path, client_iface, "Stop", GLib.Variant("()", ()), 10000)
        except Exception:
            pass


def report_once():
    try:
        url, device_id, allow_ip = load_config()
    except Exception as exc:
        log(f"CONFIG_ERROR {exc}")
        return 2
    fix = None
    errors = []
    try:
        fix = get_fix_wloc()
    except Exception as exc:
        errors.append(f"wloc: {type(exc).__name__}: {exc}")
    if fix is None:
        try:
            fix = get_fix_geoclue(allow_ip=allow_ip)
        except Exception as exc:
            errors.append(f"geoclue: {type(exc).__name__}: {exc}")
    if fix is None:
        log(f"NO_FIX device={device_id} error={' | '.join(errors)}")
        return 3
    lat, lon, acc, desc = fix
    ts = int(time.time())
    params = {
        "id": device_id,
        "lat": f"{lat:.7f}",
        "lon": f"{lon:.7f}",
        "timestamp": str(ts),
        "accuracy": f"{acc:.1f}",
        "speed": "0",
    }
    full_url = url + "/?" + urllib.parse.urlencode(params)
    try:
        # A non-default User-Agent is required: Cloudflare in front of
        # some servers bans the stock Python-urllib signature (error 1010).
        req = urllib.request.Request(full_url, data=b"", method="POST",
                                     headers={"User-Agent": "traccar-laptop-client/2.0"})
        with urllib.request.urlopen(req, timeout=30) as resp:
            code = resp.status
            body = resp.read().decode(errors="replace")[:200]
    except urllib.error.HTTPError as exc:
        code = exc.code
        body = exc.read().decode(errors="replace")[:200]
    except Exception as exc:
        log(f"POST_ERROR device={device_id} lat={lat:.7f} lon={lon:.7f} accuracy={acc:.1f} error={exc}")
        return 4
    log(
        f"POST device={device_id} lat={lat:.7f} lon={lon:.7f} accuracy={acc:.1f} "
        f"source={desc!r} timestamp={ts} http={code} body={body!r}"
    )
    return 0 if code == 200 else 4


POST_RE = re.compile(
    r"POST device=\S+ lat=(-?\d+\.\d+) lon=(-?\d+\.\d+) accuracy=(\d+\.\d+).*http=(\d+)")
ERR_RE = re.compile(r"(NO_FIX|POST_ERROR|CONFIG_ERROR) ?(.*)")


def parse_last_log():
    """Return dict describing the newest reporter log line, or None."""
    try:
        with open(LOG, encoding="utf-8", errors="replace") as fh:
            lines = fh.readlines()
    except OSError:
        return None
    for line in reversed(lines):
        parts = line.split(" ", 2)
        if len(parts) < 3:
            continue
        try:
            when = datetime.datetime.fromisoformat(parts[0])
        except ValueError:
            continue
        m = POST_RE.search(line)
        if m:
            return {"when": when, "ok": m.group(4) == "200",
                    "lat": m.group(1), "lon": m.group(2),
                    "acc": m.group(3),
                    "error": "" if m.group(4) == "200" else f"HTTP {m.group(4)}"}
        m = ERR_RE.search(line)
        if m:
            return {"when": when, "ok": False, "lat": "", "lon": "",
                    "acc": "", "error": m.group(2)[:160]}
    return None


# ---------- the app ----------

class TraccarGui(Gtk.Application):
    def __init__(self):
        super().__init__(application_id="com.local.traccar-gui")
        self.window = None
        self.tracking = True
        self.reporting = False
        self.timer_id = None
        cfg = read_config()
        self.interval = parse_interval(cfg)
        # start_minimized is an app setting (TRACCAR_START_MINIMIZED in
        # the shared config), default TRUE: the app always starts in
        # the tray with no window on the desktop — on login autostart
        # and on a manual first launch alike. The window appears only
        # when the user asks for it (tray Open, or launching the app
        # again while it is already running).
        self.start_minimized = (
            START_MINIMIZED
            or cfg.get("TRACCAR_START_MINIMIZED", "1").strip().lower()
            not in ("0", "false", "no", "off"))

    # ----- lifecycle -----

    def do_activate(self):
        first = self.window is None
        if first:
            self.build_window()
            self.build_indicator()
            self.hold()  # keep running when the window is hidden
            self.start_reporting(initial=True)
        self.refresh_status()
        if first and self.start_minimized:
            return  # start in the tray only; reporting is already on
        self.window.show_all()
        self.window.present()

    def build_window(self):
        cfg = read_config()
        win = Gtk.ApplicationWindow(application=self, title="Traccar Client")
        win.set_default_size(460, 380)
        win.set_border_width(12)
        win.connect("delete-event", self.on_window_close)

        grid = Gtk.Grid(column_spacing=10, row_spacing=8)
        win.add(grid)
        row = 0

        def add_field(label, value):
            nonlocal row
            lbl = Gtk.Label(label=label, xalign=0)
            entry = Gtk.Entry()
            entry.set_text(value)
            entry.set_hexpand(True)
            grid.attach(lbl, 0, row, 1, 1)
            grid.attach(entry, 1, row, 2, 1)
            row += 1
            return entry

        self.entry_url = add_field("Server URL:", cfg.get("TRACCAR_URL", ""))
        self.entry_id = add_field("Device ID:", cfg.get("TRACCAR_DEVICE_ID", ""))

        lbl = Gtk.Label(label="Report every (seconds):", xalign=0)
        self.spin_interval = Gtk.SpinButton()
        self.spin_interval.set_range(30, 86400)
        self.spin_interval.set_increments(30, 300)
        self.spin_interval.set_value(self.interval)
        grid.attach(lbl, 0, row, 1, 1)
        grid.attach(self.spin_interval, 1, row, 2, 1)
        row += 1

        btn_box = Gtk.Box(spacing=8)
        self.btn_toggle = Gtk.Button(label="Pause tracking")
        self.btn_toggle.connect("clicked", self.on_toggle)
        btn_box.pack_start(self.btn_toggle, False, False, 0)
        self.btn_now = Gtk.Button(label="Report now")
        self.btn_now.connect("clicked", lambda *_: self.start_reporting())
        btn_box.pack_start(self.btn_now, False, False, 0)
        self.btn_save = Gtk.Button(label="Save settings")
        self.btn_save.connect("clicked", self.on_save)
        btn_box.pack_start(self.btn_save, False, False, 0)
        grid.attach(btn_box, 0, row, 3, 1)
        row += 1

        grid.attach(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL),
                    0, row, 3, 1)
        row += 1

        self.lbl_state = Gtk.Label(xalign=0)
        self.lbl_last = Gtk.Label(xalign=0)
        self.lbl_coords = Gtk.Label(xalign=0)
        self.lbl_error = Gtk.Label(xalign=0)
        self.lbl_error.set_line_wrap(True)
        for lbl in (self.lbl_state, self.lbl_last, self.lbl_coords, self.lbl_error):
            grid.attach(lbl, 0, row, 3, 1)
            row += 1

        self.window = win
        GLib.timeout_add_seconds(15, self.refresh_status)

    def build_indicator(self):
        self.ind = AppIndicator.Indicator.new(
            "traccar-client", ICON_OK,
            AppIndicator.IndicatorCategory.APPLICATION_STATUS)
        self.ind.set_status(AppIndicator.IndicatorStatus.ACTIVE)
        self.ind.set_title("Traccar location reporter")
        menu = Gtk.Menu()
        item_open = Gtk.MenuItem(label="Open Traccar Client")
        item_open.connect("activate", lambda *_: self.do_activate())
        menu.append(item_open)
        self.item_toggle = Gtk.MenuItem(label="Pause tracking")
        self.item_toggle.connect("activate", self.on_toggle)
        menu.append(self.item_toggle)
        menu.append(Gtk.SeparatorMenuItem())
        item_quit = Gtk.MenuItem(label="Quit (stops reporting)")
        item_quit.connect("activate", lambda *_: self.quit())
        menu.append(item_quit)
        menu.show_all()
        self.ind.set_menu(menu)

    # ----- window behaviour -----

    def on_window_close(self, *_args):
        # Close = minimise to tray; reporting continues.
        self.window.hide()
        return True

    # ----- controls -----

    def on_toggle(self, *_args):
        self.tracking = not self.tracking
        if self.tracking:
            self.start_reporting(initial=True)
        self.refresh_status()

    def on_save(self, *_args):
        url = self.entry_url.get_text().strip()
        device_id = self.entry_id.get_text().strip()
        interval = int(self.spin_interval.get_value())
        if not url or not device_id:
            self.lbl_error.set_text("Server URL and Device ID must not be empty.")
            return
        try:
            write_config(url, device_id, interval)
        except OSError as exc:
            self.lbl_error.set_text(f"Could not save {CONFIG}: {exc}")
            return
        self.interval = interval
        self.lbl_error.set_text("")
        self.lbl_state.set_text("Settings saved.")
        if self.tracking:
            self.start_reporting(initial=True)  # re-arm timer at new interval

    # ----- reporting loop -----

    def start_reporting(self, initial=False):
        if self.timer_id:
            GLib.source_remove(self.timer_id)
            self.timer_id = None
        if not self.tracking:
            return
        self.run_report_once()
        self.timer_id = GLib.timeout_add_seconds(self.interval, self._tick)

    def _tick(self):
        self.run_report_once()
        return True  # keep the timer

    def run_report_once(self):
        if self.reporting or not self.tracking:
            return
        self.reporting = True
        self.refresh_status()
        thread = threading.Thread(target=self._report_worker, daemon=True)
        thread.start()

    def _report_worker(self):
        try:
            report_once()
        except Exception as exc:  # reporter.main normally handles its own
            try:
                log(f"POST_ERROR gui-worker {exc}")
            except Exception:
                pass
        GLib.idle_add(self._report_done)

    def _report_done(self):
        self.reporting = False
        self.refresh_status()
        self.write_state()
        return False

    def write_state(self):
        try:
            os.makedirs(STATE_DIR, exist_ok=True)
            last = parse_last_log()
            state = {
                "pid": os.getpid(),
                "tracking": self.tracking,
                "interval": self.interval,
                "updated": datetime.datetime.now(
                    datetime.timezone.utc).isoformat(),
                "last_ok": bool(last and last["ok"]),
                "last_when": last["when"].isoformat() if last else None,
            }
            with open(STATE_FILE, "w", encoding="utf-8") as fh:
                json.dump(state, fh)
        except OSError:
            pass

    # ----- status display -----

    def refresh_status(self):
        last = parse_last_log()
        if self.reporting:
            state = "Status: reporting now…"
        elif self.tracking:
            state = "Status: tracking ON (GUI reporter)"
        else:
            state = "Status: tracking PAUSED"
        if self.window:
            self.lbl_state.set_text(state)
            self.btn_toggle.set_label(
                "Pause tracking" if self.tracking else "Resume tracking")
        if getattr(self, "item_toggle", None):
            self.item_toggle.set_label(
                "Pause tracking" if self.tracking else "Resume tracking")
        if last is None:
            if self.window:
                self.lbl_last.set_text("Last successful post: —")
                self.lbl_coords.set_text("Coordinates: —")
                self.lbl_error.set_text("")
            self.ind.set_icon_full(ICON_ERROR, "Traccar: no posts yet")
            return True
        local = last["when"].astimezone().strftime("%Y-%m-%d %H:%M:%S")
        if self.window:
            if last["ok"]:
                self.lbl_last.set_text(f"Last successful post: {local}")
                self.lbl_coords.set_text(
                    f"Coordinates: {last['lat']}, {last['lon']}  "
                    f"(accuracy {last['acc']} m)")
                self.lbl_error.set_text("")
            else:
                self.lbl_last.set_text(f"Last attempt: {local} (failed)")
                if last["lat"]:
                    self.lbl_coords.set_text(
                        f"Coordinates: {last['lat']}, {last['lon']}  "
                        f"(accuracy {last['acc']} m)")
                self.lbl_error.set_text(f"Last error: {last['error']}")
        if not self.tracking:
            self.ind.set_icon_full(ICON_PAUSED, "Traccar: paused")
        elif last["ok"]:
            self.ind.set_icon_full(ICON_OK, "Traccar: reporting OK")
        else:
            self.ind.set_icon_full(ICON_ERROR, "Traccar: last run failed")
        return True


def acquire_lock():
    """Refuse to start a second reporter if one is already alive."""
    try:
        os.makedirs(STATE_DIR, exist_ok=True)
        if os.path.exists(LOCK_FILE):
            with open(LOCK_FILE, encoding="utf-8") as fh:
                pid = int(fh.read().strip() or 0)
            if pid and os.path.exists(f"/proc/{pid}"):
                return False
        with open(LOCK_FILE, "w", encoding="utf-8") as fh:
            fh.write(str(os.getpid()))
    except (OSError, ValueError):
        pass
    return True


START_MINIMIZED = "--minimized" in sys.argv


def main():
    sys.argv = [a for a in sys.argv if a != "--minimized"]
    if not acquire_lock():
        # Gtk.Application single-instance normally handles this first;
        # the lock covers a stale D-Bus-less fallback.
        print("traccar-gui: another instance is already running", flush=True)
    app = TraccarGui()
    try:
        return app.run(sys.argv)
    finally:
        try:
            os.unlink(LOCK_FILE)
        except OSError:
            pass


if __name__ == "__main__":
    sys.exit(main())
