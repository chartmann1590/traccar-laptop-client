-- Traccar plugin config — copy this file next to main.lua in the
-- plugin folder and fill in your own server URL and device ID.
-- (Real values belong only in the copy on the device, never in a repo.)
return {
    server_url = "https://traccar.example.com",
    device_id = "your-device-id",
    interval_s = 3600, -- auto-post interval: 1 hour (battery-friendly)
    auto_post = true,
}
