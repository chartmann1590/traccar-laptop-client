-- traccar_core.lua — location + posting logic for the Traccar KOReader plugin.
--
-- No KOReader UI dependencies: this module only needs LuaSocket
-- (socket.http / ssl.https / ltn12), which KOReader ships. It can
-- therefore also be run headless with KOReader's luajit for testing.
--
-- Location source: the Kindle has no GPS. We scan nearby Wi-Fi BSSIDs
-- (iwlist, falling back to the connected AP from iwconfig) and query
-- Apple WLOC (https://gs-loc.apple.com/clls/wloc) for the known
-- locations of those exact BSSIDs, then compute a signal-weighted
-- centroid — the same method as the Linux client in ../linux/.
-- A fix is only ever produced from BSSIDs actually heard locally;
-- if WLOC knows none of them, no position is posted at all (never a
-- fabricated or IP-egress fix).

local http = require("socket.http")
local https = require("ssl.https")
local ltn12 = require("ltn12")

local Core = {}

local WLOC_URL = "https://gs-loc.apple.com/clls/wloc"
local WLOC_UA = "locationd/1753.17 CFNetwork/889.9 Darwin/17.2.0"
local POST_UA = "traccar-kindle-client/1.0"

-- ---------- small helpers ----------

local function shell(cmd)
    local fh = io.popen(cmd .. " 2>/dev/null")
    if not fh then return nil end
    local out = fh:read("*a")
    fh:close()
    return out
end

local function url_escape(s)
    return (tostring(s):gsub("[^%w%-_%.~]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

local function http_post(url, body, headers)
    headers = headers or {}
    headers["Content-Length"] = #body
    local resp = {}
    local req = {
        url = url,
        method = "POST",
        headers = headers,
        source = ltn12.source.string(body),
        sink = ltn12.sink.table(resp),
    }
    local transport = url:sub(1, 6) == "https:" and https or http
    local ok, code = transport.request(req)
    return ok, code, table.concat(resp)
end

-- ---------- Wi-Fi scan ----------

-- Return list of { bssid = "aa:bb:..", signal = percent 0..100 },
-- strongest first, at most `limit` entries.
function Core.scan_bssids(limit)
    limit = limit or 12
    local best = {} -- bssid -> best (least negative) dBm
    local out = shell("/usr/sbin/iwlist wlan0 scan")
    if out then
        local cur = nil
        for line in (out .. "\n"):gmatch("(.-)\n") do
            local addr = line:match("Address:%s*([0-9A-Fa-f:]+)")
            if addr then cur = addr:lower() end
            local sig = line:match("Signal level=(-?%d+)")
            if cur and sig then
                sig = tonumber(sig)
                if not best[cur] or sig > best[cur] then best[cur] = sig end
            end
        end
    end
    if not next(best) then
        -- Fallback: the currently connected access point only.
        local cfg = shell("/usr/sbin/iwconfig wlan0")
        if cfg then
            local ap = cfg:match("Access Point:%s*([0-9A-Fa-f:]+)")
            local sig = cfg:match("Signal level=(-?%d+)")
            if ap then best[ap:lower()] = tonumber(sig) or -50 end
        end
    end
    local aps = {}
    for bssid, dbm in pairs(best) do
        if bssid ~= "00:00:00:00:00:00" then
            -- Rough dBm -> percent: -90 dBm -> 5%, -40 dBm -> 100%.
            local pct = math.max(5, math.min(100, (dbm + 90) * 2))
            aps[#aps + 1] = { bssid = bssid, signal = pct }
        end
    end
    table.sort(aps, function(a, b) return a.signal > b.signal end)
    while #aps > limit do table.remove(aps) end
    return aps
end

-- ---------- Apple WLOC (protobuf, arithmetic only) ----------

local function varint(n)
    local out = {}
    while true do
        local b = n % 128
        n = math.floor(n / 128)
        if n > 0 then
            out[#out + 1] = string.char(b + 128)
        else
            out[#out + 1] = string.char(b)
            return table.concat(out)
        end
    end
end

local function f_var(num, val) return varint(num * 8 + 0) .. varint(val) end
local function f_len(num, data) return varint(num * 8 + 2) .. varint(#data) .. data end

-- Parse a protobuf buffer into a list of { num=, wt=, val= } where
-- wt 0 -> number (double), wt 2 -> string, wt 1/5 -> raw string.
local function parse_fields(buf)
    local fields = {}
    local i, n = 1, #buf
    while i <= n do
        local key, shift
        key, i, shift = 0, i, 1
        while true do
            local b = buf:byte(i); i = i + 1
            key = key + (b % 128) * shift
            if b < 128 then break end
            shift = shift * 128
        end
        local num = math.floor(key / 8)
        local wt = key % 8
        if wt == 0 then
            local v, s2 = 0, 1
            while true do
                local b = buf:byte(i); i = i + 1
                v = v + (b % 128) * s2
                if b < 128 then break end
                s2 = s2 * 128
            end
            fields[#fields + 1] = { num = num, wt = wt, val = v }
        elseif wt == 2 then
            local len, s2 = 0, 1
            while true do
                local b = buf:byte(i); i = i + 1
                len = len + (b % 128) * s2
                if b < 128 then break end
                s2 = s2 * 128
            end
            fields[#fields + 1] = { num = num, wt = wt, val = buf:sub(i, i + len - 1) }
            i = i + len
        elseif wt == 5 then
            fields[#fields + 1] = { num = num, wt = wt, val = buf:sub(i, i + 3) }
            i = i + 4
        elseif wt == 1 then
            fields[#fields + 1] = { num = num, wt = wt, val = buf:sub(i, i + 7) }
            i = i + 8
        else
            break
        end
    end
    return fields
end

local function signed64(v)
    if v >= 9223372036854775808 then return v - 18446744073709551616 end
    return v
end

local function pad_bssid(b)
    local parts = {}
    for octet in b:gmatch("[^:]+") do
        if #octet == 1 then octet = "0" .. octet end
        parts[#parts + 1] = octet:lower()
    end
    return table.concat(parts, ":")
end

-- Query WLOC for a list of BSSID strings.
-- Returns { bssid -> { lat=, lon=, acc= } }.
function Core.wloc_query(bssids)
    local payload = {}
    for _, b in ipairs(bssids) do
        payload[#payload + 1] = f_len(2, f_len(1, b))
    end
    payload[#payload + 1] = f_var(3, 0) -- no cell results
    payload[#payload + 1] = f_var(4, 0) -- 0 = include nearby results
    payload = table.concat(payload)
    local len = #payload
    local header = "\0\1\0\5en_US\0\19com.apple.locationd\0\10" .. "8.1.12B411"
        .. "\0\0\0\1"
        .. string.char(math.floor(len / 16777216) % 256, math.floor(len / 65536) % 256,
                       math.floor(len / 256) % 256, len % 256)
    local ok, code, body = http_post(WLOC_URL, header .. payload, {
        ["User-Agent"] = WLOC_UA,
        ["Content-Type"] = "application/x-www-form-urlencoded",
    })
    if not ok or code ~= 200 then
        error("WLOC request failed: " .. tostring(code))
    end
    local results = {}
    for _, f in ipairs(parse_fields(body:sub(11))) do -- skip 10-byte ARPC response header
        if f.num == 2 and f.wt == 2 then
            local bssid, loc = nil, nil
            for _, g in ipairs(parse_fields(f.val)) do
                if g.num == 1 and g.wt == 2 then
                    bssid = pad_bssid(g.val)
                elseif g.num == 2 and g.wt == 2 then
                    local lat, lon, acc
                    for _, h in ipairs(parse_fields(g.val)) do
                        if h.wt == 0 then
                            if h.num == 1 then lat = signed64(h.val) * 1e-8
                            elseif h.num == 2 then lon = signed64(h.val) * 1e-8
                            elseif h.num == 3 then acc = signed64(h.val) end
                        end
                    end
                    if lat and lon and not (lat == -180 and lon == -180) then
                        loc = { lat = lat, lon = lon, acc = acc }
                    end
                end
            end
            if bssid and loc then results[bssid] = loc end
        end
    end
    return results
end

-- ---------- Fix ----------

-- Returns lat, lon, accuracy_m, description  (or nil, error).
function Core.get_fix()
    local aps = Core.scan_bssids(12)
    if #aps == 0 then return nil, "Wi-Fi scan returned no BSSIDs" end
    local signals = {}
    local query = {}
    for _, ap in ipairs(aps) do
        signals[ap.bssid] = ap.signal
        query[#query + 1] = ap.bssid
    end
    local ok, found = pcall(Core.wloc_query, query)
    if not ok then return nil, tostring(found) end
    local hits = {}
    for _, ap in ipairs(aps) do
        local loc = found[ap.bssid]
        if loc then hits[#hits + 1] = { bssid = ap.bssid, lat = loc.lat, lon = loc.lon, acc = loc.acc, sig = ap.signal } end
    end
    if #hits == 0 then
        return nil, "WLOC returned no locations for " .. #aps .. " scanned BSSIDs"
    end
    -- Outlier rejection around the median returned location.
    local lats, lons = {}, {}
    for i, h in ipairs(hits) do lats[i] = h.lat; lons[i] = h.lon end
    table.sort(lats); table.sort(lons)
    local mlat, mlon = lats[math.ceil(#lats / 2)], lons[math.ceil(#lons / 2)]
    local kept = {}
    for _, h in ipairs(hits) do
        local d = math.sqrt(((h.lat - mlat) * 111320) ^ 2
            + ((h.lon - mlon) * 111320 * math.cos(math.rad(mlat))) ^ 2)
        if d <= 1000 then kept[#kept + 1] = h end
    end
    if #kept == 0 then return nil, "all WLOC results were >1 km outliers" end
    local tw, wlat, wlon, wacc = 0, 0, 0, 0
    for _, h in ipairs(kept) do
        local a = (h.acc and h.acc > 0) and h.acc or 100
        local w = (math.max(h.sig, 5) / 100) ^ 2 / math.max(a, 20)
        tw = tw + w; wlat = wlat + h.lat * w; wlon = wlon + h.lon * w; wacc = wacc + a * w
    end
    local lat, lon = wlat / tw, wlon / tw
    local spread = 0
    for _, h in ipairs(kept) do
        local d = math.sqrt(((h.lat - lat) * 111320) ^ 2
            + ((h.lon - lon) * 111320 * math.cos(math.rad(lat))) ^ 2)
        if d > spread then spread = d end
    end
    local accuracy = math.max(25, math.min(500, wacc / tw + math.min(spread, 200) / 2))
    return lat, lon, accuracy, string.format("apple-wloc wifi aps=%d/%d", #kept, #aps)
end

-- ---------- Post ----------

-- Post one fix to the Traccar server (OsmAnd protocol).
-- Returns http code (or nil, error).
function Core.post_position(server_url, device_id, lat, lon, accuracy, epoch)
    local url = server_url:gsub("/+$", "") .. "/?"
        .. "id=" .. url_escape(device_id)
        .. string.format("&lat=%.7f&lon=%.7f", lat, lon)
        .. "&timestamp=" .. tostring(epoch)
        .. string.format("&accuracy=%.1f", accuracy)
        .. "&speed=0"
    local ok, code = http_post(url, "", { ["User-Agent"] = POST_UA })
    if not ok then return nil, tostring(code) end
    return code
end

-- One full cycle: fix + post. Returns a result table:
-- { ok=bool, http=, lat=, lon=, accuracy=, source=, error= }
function Core.post_now(config, epoch)
    epoch = epoch or os.time()
    local lat, lon, acc, desc = Core.get_fix()
    if not lat then
        return { ok = false, error = lon }
    end
    local code, err = Core.post_position(config.server_url, config.device_id, lat, lon, acc, epoch)
    if not code then
        return { ok = false, error = "POST failed: " .. tostring(err), lat = lat, lon = lon, accuracy = acc, source = desc }
    end
    return { ok = (code == 200), http = code, lat = lat, lon = lon, accuracy = acc, source = desc }
end

return Core
