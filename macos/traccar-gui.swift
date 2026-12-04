// traccar-gui.swift
//
// Traccar Client for macOS — proper GUI application.
//
// This app is the reporter of record. It owns the reporting timer,
// shows a settings/status window, and lives in the menu bar.
//
// TCC / Location Services design (IMPORTANT):
//   This app NEVER calls CoreLocation itself. Every fix comes from
//   running the pre-existing, already-authorized helper executable
//   inside TraccarLoc.app (bundle id com.local.traccar-loc):
//       ~/Applications/TraccarLoc.app/Contents/MacOS/traccar-loc
//   That helper binary is never modified, rebuilt or re-signed by
//   this package, so its locationd entry (keyed on the helper
//   executable's cdhash) and its Authorized grant survive untouched.
//   This GUI ships in its own bundle (TraccarClientGUI.app) reusing
//   the same bundle id, exactly like the earlier menu-bar app did,
//   and is ad-hoc signed with that identifier.
//
// Configuration: ~/Library/TraccarClient/traccar-client.conf
//   TRACCAR_URL, TRACCAR_DEVICE_ID, TRACCAR_INTERVAL (seconds,
//   default 300), TRACCAR_ENABLED (1/0, default 1),
//   TRACCAR_START_MINIMIZED (1/0, default 1 — the app ALWAYS starts
//   minimized to the menu bar unless this is explicitly set to 0;
//   the autostart LaunchAgent also sets it via EnvironmentVariables).
// Log: ~/Library/TraccarClient/traccar-client.log (same file the
// previous reporter used; GUI lines are marked "GUI").
//
// Behaviour: auto-started at login by LaunchAgent
// com.local.traccar-client.gui, starts minimized to the menu bar,
// tracking ON by default. Creating the file
// ~/Library/TraccarClient/.show-window opens the settings window
// (used for remote verification screenshots); the menu-bar item's
// "Open Settings…" does the same locally.
//
// Build: swiftc -O -o TraccarClientGUI traccar-gui.swift

import AppKit
import Foundation

let confDir = NSString(string: "~/Library/TraccarClient").expandingTildeInPath
let confPath = confDir + "/traccar-client.conf"
let logPath = confDir + "/traccar-client.log"
let showTriggerPath = confDir + "/.show-window"
let helperPath = NSString(string: "~/Applications/TraccarLoc.app/Contents/MacOS/traccar-loc")
    .expandingTildeInPath

struct Config {
    var url: String = ""
    var deviceId: String = ""
    var interval: Int = 300
    var enabled: Bool = true
    var startMinimized: Bool = true
}

func loadConfig() -> Config {
    var c = Config()
    guard let text = try? String(contentsOfFile: confPath, encoding: .utf8) else { return c }
    for raw in text.split(separator: "\n") {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("#") || !line.contains("=") { continue }
        let parts = line.split(separator: "=", maxSplits: 1)
        let key = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let val = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
        switch key {
        case "TRACCAR_URL": c.url = val
        case "TRACCAR_DEVICE_ID": c.deviceId = val
        case "TRACCAR_INTERVAL": c.interval = max(30, Int(val) ?? 300)
        case "TRACCAR_ENABLED": c.enabled = (val != "0" && val.lowercased() != "false")
        case "TRACCAR_START_MINIMIZED": c.startMinimized = (val != "0" && val.lowercased() != "false")
        default: break
        }
    }
    // The autostart LaunchAgent sets TRACCAR_START_MINIMIZED=1 in the
    // process environment; when present it wins over the conf file.
    if let env = ProcessInfo.processInfo.environment["TRACCAR_START_MINIMIZED"] {
        c.startMinimized = (env != "0" && env.lowercased() != "false")
    }
    return c
}

func saveConfig(_ c: Config) {
    let text = "TRACCAR_URL=\(c.url)\nTRACCAR_DEVICE_ID=\(c.deviceId)\n" +
        "TRACCAR_INTERVAL=\(c.interval)\nTRACCAR_ENABLED=\(c.enabled ? 1 : 0)\n" +
        "TRACCAR_START_MINIMIZED=\(c.startMinimized ? 1 : 0)\n"
    try? text.write(toFile: confPath, atomically: true, encoding: .utf8)
}

func stamp() -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
    return f.string(from: Date())
}

func appendLog(_ line: String) {
    let full = "\(stamp()) GUI \(line)\n"
    if let h = FileHandle(forWritingAtPath: logPath) {
        h.seekToEndOfFile()
        h.write(full.data(using: .utf8)!)
        h.closeFile()
    } else {
        try? full.write(toFile: logPath, atomically: true, encoding: .utf8)
    }
}

final class Reporter: NSObject {
    var config = loadConfig()
    var timer: Timer?
    var posting = false
    var lastPost: Date?
    var lastFixText: String = "—"
    var lastError: String = ""
    var onUpdate: (() -> Void)?

    var running: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        config.enabled = true
        appendLog("tracking started (interval \(config.interval)s)")
        postNow()
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(config.interval),
                                     repeats: true) { _ in self.postNow() }
        onUpdate?()
    }

    func pause() {
        timer?.invalidate()
        timer = nil
        config.enabled = false
        appendLog("tracking paused")
        onUpdate?()
    }

    func restartTimerIfRunning() {
        guard timer != nil else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(config.interval),
                                     repeats: true) { _ in self.postNow() }
    }

    func postNow() {
        if posting { return }
        posting = true
        DispatchQueue.global(qos: .utility).async {
            defer { DispatchQueue.main.async { self.posting = false; self.onUpdate?() } }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: helperPath)
            let out = Pipe(); let err = Pipe()
            p.standardOutput = out; p.standardError = err
            do { try p.run() } catch {
                self.lastError = "helper launch failed: \(error.localizedDescription)"
                appendLog("ERROR: \(self.lastError)")
                return
            }
            p.waitUntilExit()
            let outStr = String(data: out.fileHandleForReading.readDataToEndOfFile(),
                                encoding: .utf8) ?? ""
            // Helper may print the fix more than once; take the first line.
            let fix = outStr.split(separator: "\n").first.map(String.init) ?? ""
            let parts = fix.split(separator: ",")
            guard p.terminationStatus == 0, parts.count == 3,
                  let lat = Double(parts[0]), let lon = Double(parts[1]),
                  let acc = Double(parts[2]) else {
                self.lastError = "location helper failed (rc=\(p.terminationStatus))"
                appendLog("ERROR: \(self.lastError)")
                return
            }
            var req = URLRequest(url: URL(string: self.config.url + "/")!)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("traccar-gui-client/3.0", forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 20
            let body = "id=\(self.config.deviceId)&lat=\(lat)&lon=\(lon)" +
                "&timestamp=\(Int(Date().timeIntervalSince1970))&accuracy=\(Int(acc))"
            req.httpBody = body.data(using: .utf8)
            let sem = DispatchSemaphore(value: 0)
            var httpCode = -1; var netErr = ""
            URLSession.shared.dataTask(with: req) { _, resp, err in
                if let e = err { netErr = e.localizedDescription }
                httpCode = (resp as? HTTPURLResponse)?.statusCode ?? -1
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 25)
            if httpCode == 200 {
                self.lastPost = Date()
                self.lastFixText = String(format: "%.6f, %.6f (±%d m)", lat, lon, Int(acc))
                self.lastError = ""
                appendLog(String(format: "OK lat=%.6f lon=%.6f acc=%d http=200", lat, lon, Int(acc)))
            } else {
                self.lastError = netErr.isEmpty ? "POST http=\(httpCode)" : netErr
                appendLog("ERROR: POST failed http=\(httpCode) \(netErr)")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let reporter = Reporter()
    var statusItem: NSStatusItem!
    var window: NSWindow!
    var urlField: NSTextField!
    var idField: NSTextField!
    var intervalField: NSTextField!
    var statusLabel: NSTextField!
    var lastPostLabel: NSTextField!
    var lastFixLabel: NSTextField!
    var lastErrorLabel: NSTextField!
    var toggleButton: NSButton!
    var triggerTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildWindow()
        buildMenuBar()
        reporter.onUpdate = { self.refreshUI() }
        if reporter.config.enabled { reporter.start() } else { refreshUI() }
        // Remote/local "open window" trigger (see header comment).
        triggerTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            if FileManager.default.fileExists(atPath: showTriggerPath) {
                try? FileManager.default.removeItem(atPath: showTriggerPath)
                self.showWindow()
            }
        }
        if CommandLine.arguments.contains("--show-window") {
            showWindow()
        } else if !reporter.config.startMinimized {
            showWindow()  // only when TRACCAR_START_MINIMIZED=0 was set explicitly
        }
        refreshUI()
    }

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 340),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "Traccar Client"
        window.center()
        let v = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = v
        func label(_ s: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, bold: Bool = false) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.frame = NSRect(x: x, y: y, width: w, height: 20)
            if bold { l.font = .boldSystemFont(ofSize: 13) }
            v.addSubview(l); return l
        }
        func field(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat) -> NSTextField {
            let f = NSTextField(frame: NSRect(x: x, y: y, width: w, height: 24))
            v.addSubview(f); return f
        }
        _ = label("Traccar Client — Settings & Status", 20, 305, 420, bold: true)
        _ = label("Server URL:", 20, 272, 110)
        urlField = field(140, 270, 300)
        _ = label("Device ID:", 20, 242, 110)
        idField = field(140, 240, 300)
        _ = label("Interval (sec):", 20, 212, 110)
        intervalField = field(140, 210, 100)
        let saveBtn = NSButton(title: "Save", target: self, action: #selector(saveClicked))
        saveBtn.frame = NSRect(x: 260, y: 205, width: 80, height: 28)
        saveBtn.bezelStyle = .rounded; v.addSubview(saveBtn)
        toggleButton = NSButton(title: "Pause Tracking", target: self, action: #selector(toggleClicked))
        toggleButton.frame = NSRect(x: 350, y: 205, width: 95, height: 28)
        toggleButton.bezelStyle = .rounded; v.addSubview(toggleButton)
        let postBtn = NSButton(title: "Post Now", target: self, action: #selector(postClicked))
        postBtn.frame = NSRect(x: 140, y: 170, width: 95, height: 28)
        postBtn.bezelStyle = .rounded; v.addSubview(postBtn)
        statusLabel = label("Status: —", 20, 130, 420)
        lastPostLabel = label("Last post: —", 20, 105, 420)
        lastFixLabel = label("Last fix: —", 20, 80, 420)
        lastErrorLabel = label("Last error: —", 20, 55, 420)
        _ = label("Location comes from the authorized TraccarLoc helper (untouched).", 20, 20, 420)
        urlField.stringValue = reporter.config.url
        idField.stringValue = reporter.config.deviceId
        intervalField.stringValue = String(reporter.config.interval)
        window.orderOut(nil)  // start minimized to the menu bar
    }

    func buildMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "⌖ Traccar"
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Settings…", action: #selector(showWindowAction), keyEquivalent: "")
        open.target = self; menu.addItem(open)
        let toggle = NSMenuItem(title: "Pause Tracking", action: #selector(toggleClicked), keyEquivalent: "")
        toggle.target = self; menu.addItem(toggle)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Traccar Client",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc func showWindowAction() { showWindow() }
    func showWindow() {
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refreshUI()
    }
    @objc func saveClicked() {
        reporter.config.url = urlField.stringValue.trimmingCharacters(in: .whitespaces)
        reporter.config.deviceId = idField.stringValue.trimmingCharacters(in: .whitespaces)
        reporter.config.interval = max(30, Int(intervalField.stringValue) ?? 300)
        saveConfig(reporter.config)
        reporter.restartTimerIfRunning()
        appendLog("settings saved via GUI")
        refreshUI()
    }
    @objc func toggleClicked() {
        if reporter.running { reporter.pause() } else { reporter.start() }
        saveConfig(reporter.config)
        refreshUI()
    }
    @objc func postClicked() { reporter.postNow() }

    func refreshUI() {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm:ss"
        statusLabel?.stringValue = "Status: " + (reporter.running ? "Running (every \(reporter.config.interval)s)" : "Paused")
        lastPostLabel?.stringValue = "Last post: " + (reporter.lastPost.map { f.string(from: $0) } ?? "—")
        lastFixLabel?.stringValue = "Last fix: " + reporter.lastFixText
        lastErrorLabel?.stringValue = "Last error: " + (reporter.lastError.isEmpty ? "none" : reporter.lastError)
        toggleButton?.title = reporter.running ? "Pause Tracking" : "Start Tracking"
        statusItem?.button?.title = reporter.running ? "⌖ Traccar ✓" : "⌖ Traccar ⏸"
    }
}

let delegate = AppDelegate()
let app = NSApplication.shared
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
