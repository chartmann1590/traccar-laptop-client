local _ = require("gettext")
return {
    fullname = _("Traccar"),
    description = _([[Reports this Kindle's location to a Traccar server. The Kindle has no GPS, so the fix comes from Wi-Fi: nearby access-point BSSIDs are looked up in Apple WLOC and a signal-weighted centroid is posted (OsmAnd protocol). Menu: Tools -> Traccar — status, post now, auto-post toggle.]]),
}
