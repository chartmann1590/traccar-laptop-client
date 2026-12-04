-- Traccar client for KOReader (Kindle e-reader).
--
-- The Kindle has no GPS: location comes from Wi-Fi — nearby BSSIDs
-- are looked up in Apple WLOC and a signal-weighted centroid is
-- posted to a Traccar server in OsmAnd format (see traccar_core.lua).
--
-- GUI: main menu (Tools) -> "Traccar" shows the last post time and
-- result, the auto-post state and interval, and offers
-- "Post location now" and an auto-post on/off toggle.
--
-- Auto-post: while KOReader is running, a post is made shortly after
-- startup and then every `interval_s` seconds from config.lua
-- (default 3600 = 1 hour, gentle on the battery), plus once when the
-- network (re)connects if the last post is stale.

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local ConfirmBox = require("ui/widget/confirmbox")
local _ = require("gettext")

local plugin_dir = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
package.path = plugin_dir .. "/?.lua;" .. package.path
local Core = require("traccar_core")

local Traccar = WidgetContainer:extend{
    name = "traccar",
    is_doc_only = false,
}

-- ---------- config & state ----------

local function load_config()
    local cfg = {
        server_url = "https://traccar.example.com",
        device_id = "your-device-id",
        interval_s = 3600,
        auto_post = true,
    }
    local ok, user = pcall(dofile, plugin_dir .. "/config.lua")
    if ok and type(user) == "table" then
        for k, v in pairs(user) do cfg[k] = v end
    end
    return cfg
end

function Traccar:statePath()
    return plugin_dir .. "/traccar-state.lua"
end

function Traccar:loadState()
    local ok, st = pcall(dofile, self:statePath())
    if ok and type(st) == "table" then return st end
    return {}
end

function Traccar:saveState()
    local fh = io.open(self:statePath(), "w")
    if not fh then return end
    fh:write("return {\n")
    fh:write(string.format("  last_epoch = %s,\n", tostring(self.state.last_epoch or "nil")))
    fh:write(string.format("  last_result = %q,\n", self.state.last_result or ""))
    fh:write(string.format("  auto = %s,\n", tostring(self.state.auto)))
    fh:write("}\n")
    fh:close()
end

function Traccar:log(msg)
    local line = os.date("%Y-%m-%d %H:%M:%S") .. " " .. msg .. "\n"
    local fh = io.open(plugin_dir .. "/traccar.log", "a")
    if fh then fh:write(line); fh:close() end
end

-- ---------- lifecycle ----------

function Traccar:init()
    self.config = load_config()
    self.state = self:loadState()
    if self.state.auto == nil then
        self.state.auto = self.config.auto_post and true or false
    end
    self._posting = false
    self._loop_gen = 0
    self:log(string.format("plugin loaded (device=%s interval=%ds auto=%s)",
        self.config.device_id, self.config.interval_s, tostring(self.state.auto)))
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
    if self.state.auto then
        self:startLoop(60) -- first post ~1 min after KOReader starts
    end
end

function Traccar:startLoop(first_delay)
    self._loop_gen = self._loop_gen + 1
    local gen = self._loop_gen
    UIManager:scheduleIn(first_delay or self.config.interval_s, function()
        if gen ~= self._loop_gen or not self.state.auto then return end
        self:doPost()
        if self.state.auto then self:startLoop() end
    end)
end

function Traccar:stopLoop()
    self._loop_gen = self._loop_gen + 1
end

-- KOReader broadcasts this when Wi-Fi comes up.
function Traccar:onNetworkConnected()
    if not self.state.auto then return end
    local last = self.state.last_epoch or 0
    if os.time() - last > self.config.interval_s / 2 then
        UIManager:scheduleIn(5, function() self:doPost() end)
    end
end

-- ---------- posting ----------

function Traccar:doPost()
    if self._posting then return end
    self._posting = true
    local ok, res = pcall(Core.post_now, self.config, os.time())
    self._posting = false
    if ok and res then
        self.state.last_epoch = os.time()
        if res.ok then
            self.state.last_result = string.format("OK http %d, acc %.0f m (%s)",
                res.http or 0, res.accuracy or 0, res.source or "wloc")
        elseif res.http then
            self.state.last_result = string.format("FAILED http %d", res.http)
        else
            self.state.last_result = "FAILED " .. tostring(res.error)
        end
        self:log(string.format("POST %s lat=%s lon=%s",
            self.state.last_result,
            res.lat and string.format("%.7f", res.lat) or "-",
            res.lon and string.format("%.7f", res.lon) or "-"))
    else
        self.state.last_epoch = os.time()
        self.state.last_result = "ERROR " .. tostring(res)
        self:log("POST ERROR " .. tostring(res))
    end
    self:saveState()
    return self.state.last_result
end

-- ---------- menu ----------

local function fmt_time(epoch)
    if not epoch then return "never" end
    return os.date("%Y-%m-%d %H:%M", epoch)
end

local function fmt_interval(s)
    if s % 3600 == 0 then
        local h = s / 3600
        return string.format("%d hour%s (%ds)", h, h == 1 and "" or "s", s)
    elseif s % 60 == 0 then
        return string.format("%d min (%ds)", s / 60, s)
    end
    return string.format("%ds", s)
end

function Traccar:statusText()
    local lines = {
        "Traccar location reporter",
        "Device: " .. self.config.device_id,
        "Last post: " .. fmt_time(self.state.last_epoch),
        "Result: " .. (self.state.last_result ~= "" and self.state.last_result or "—"),
        "Auto-post: " .. (self.state.auto and "on" or "off")
            .. ", every " .. fmt_interval(self.config.interval_s),
    }
    if self.state.auto and self.state.last_epoch then
        lines[#lines + 1] = "Next post due by: "
            .. fmt_time(self.state.last_epoch + self.config.interval_s)
    end
    return table.concat(lines, "\n")
end

function Traccar:addToMainMenu(menu_items)
    local interval_label = fmt_interval(self.config.interval_s)
    menu_items.traccar = {
        text = _("Traccar"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("Status"),
                callback = function()
                    UIManager:show(InfoMessage:new{ text = self:statusText() })
                end,
            },
            {
                text = string.format(_("Last post: %s"), fmt_time(self.state.last_epoch)),
                enabled = false,
            },
            {
                text = _("Post location now"),
                callback = function()
                    UIManager:show(InfoMessage:new{
                        text = _("Traccar: posting location…"), timeout = 2 })
                    UIManager:scheduleIn(0.5, function()
                        local result = self:doPost()
                        UIManager:show(InfoMessage:new{
                            text = "Traccar post: " .. result })
                    end)
                end,
            },
            {
                text = string.format(_("Auto-post every %s: %s"), interval_label,
                    self.state.auto and _("on") or _("off")),
                callback = function()
                    self.state.auto = not self.state.auto
                    self:saveState()
                    if self.state.auto then
                        self:startLoop(30)
                    else
                        self:stopLoop()
                    end
                    UIManager:show(InfoMessage:new{
                        text = string.format(_("Traccar auto-post %s (every %s)"),
                            self.state.auto and _("on") or _("off"), interval_label) })
                end,
            },
        },
    }
end

return Traccar
