// traccar-menu.swift
//
// Menu-bar status item for the macOS Traccar reporter.
//
// STATUS INDICATOR ONLY — this app never requests a location and
// never posts anything. The one and only reporter on the machine is
// the LaunchAgent (com.traccar.macos-client, every 300 s) running
// traccar-report.sh with the CoreLocation helper inside
// TraccarLoc.app. This app only reads the reporter's log
// (~/Library/TraccarClient/traccar-client.log) and shows the time of
// the last successful post in the menu bar.
//
// It ships in its own app bundle that reuses the reporter's bundle id
// (com.local.traccar-loc) so it presents as the same app; the
// Location Services grant itself stays attached to TraccarLoc.app,
// which this app does not modify or replace.
//
// Build:  swiftc -O -o TraccarLocMenu traccar-menu.swift

import AppKit
import Foundation

let logPath = NSString(string: "~/Library/TraccarClient/traccar-client.log")
    .expandingTildeInPath
let staleAfter: TimeInterval = 12 * 60  // two missed 300 s cycles + slack

func lastPost() -> (date: Date, ok: Bool)? {
    guard let text = try? String(contentsOfFile: logPath, encoding: .utf8)
    else { return nil }
    let fmt = DateFormatter()
    fmt.locale = Locale(identifier: "en_US_POSIX")
    fmt.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
    for line in text.split(separator: "\n").reversed() {
        // Log lines look like:
        //   2026-12-04 09:19:32 -0500 OK lat=... http=200
        //   2026-12-04 09:24:31 -0500 ERROR: ...
        let s = String(line)
        guard s.count > 25 else { continue }
        let stamp = String(s.prefix(25))
        guard let date = fmt.date(from: stamp) else { continue }
        if s.contains(" OK ") { return (date, true) }
        if s.contains("ERROR") { return (date, false) }
    }
    return nil
}

func ageText(_ interval: TimeInterval) -> String {
    let s = max(0, Int(interval))
    if s < 90 { return "just now" }
    if s < 3600 { return "\(s / 60) min ago" }
    return "\(s / 3600) h \((s % 3600) / 60) min ago"
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var itemStatus: NSMenuItem!
    var itemLast: NSMenuItem!
    var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        itemStatus = NSMenuItem(title: "Traccar: starting…", action: nil, keyEquivalent: "")
        itemStatus.isEnabled = false
        itemLast = NSMenuItem(title: "Last post: —", action: nil, keyEquivalent: "")
        itemLast.isEnabled = false
        let itemMode = NSMenuItem(
            title: "Reporter: LaunchAgent, every 5 min (this item is status-only)",
            action: nil, keyEquivalent: "")
        itemMode.isEnabled = false
        menu.addItem(itemStatus)
        menu.addItem(itemLast)
        menu.addItem(itemMode)
        menu.addItem(.separator())
        let itemLog = NSMenuItem(title: "Open reporter log",
                                 action: #selector(openLog), keyEquivalent: "")
        itemLog.target = self
        menu.addItem(itemLog)
        let itemQuit = NSMenuItem(title: "Quit menu-bar item",
                                  action: #selector(NSApplication.terminate(_:)),
                                  keyEquivalent: "q")
        menu.addItem(itemQuit)
        statusItem.menu = menu
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            self.refresh()
        }
    }

    @objc func openLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
    }

    func refresh() {
        let hhmm = DateFormatter()
        hhmm.locale = Locale(identifier: "en_US_POSIX")
        hhmm.dateFormat = "HH:mm"
        guard let found = lastPost() else {
            statusItem.button?.title = "⌖ —"
            itemStatus.title = "Traccar: no successful post found in log"
            itemLast.title = "Log: \(logPath)"
            return
        }
        let age = Date().timeIntervalSince(found.date)
        let when = hhmm.string(from: found.date)
        if found.ok && age <= staleAfter {
            statusItem.button?.title = "⌖ \(when)"
            itemStatus.title = "Traccar: reporting OK"
        } else if found.ok {
            statusItem.button?.title = "⌖ ⚠ \(when)"
            itemStatus.title = "Traccar: last post is stale — check the LaunchAgent"
        } else {
            statusItem.button?.title = "⌖ ⚠ \(when)"
            itemStatus.title = "Traccar: last run did not post (see log)"
        }
        itemLast.title = "Last post: \(when) (\(ageText(age)))"
    }
}

let delegate = AppDelegate()
let app = NSApplication.shared
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
