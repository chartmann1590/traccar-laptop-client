// traccar-loc.swift
//
// Tiny CoreLocation command-line helper.
// Requests a single location fix, prints "lat,lon,accuracyMeters" to stdout
// and exits. Diagnostics (including the CoreLocation authorization status)
// go to stderr.
//
// Exit codes:
//   0  fix printed to stdout
//   2  CoreLocation reported an error
//   3  location authorization denied / restricted
//   4  timed out waiting for a fix (often means authorization is still
//      "not determined" and no prompt could be shown for a CLI tool)
//
// Build:  swiftc -O -o traccar-loc traccar-loc.swift
//
// Note: macOS Location Services (TCC) permission applies to this binary.
// The first run may trigger a prompt in System Settings >
// Privacy & Security > Location Services; the binary must be allowed
// there before it can return a fix.

import Foundation
import CoreLocation

var exitCode: Int32 = 0

final class LocationDelegate: NSObject, CLLocationManagerDelegate {
    var done = false

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let loc = locations.last {
            print(String(format: "%.6f,%.6f,%.1f",
                         loc.coordinate.latitude,
                         loc.coordinate.longitude,
                         loc.horizontalAccuracy))
            fflush(stdout)
        }
        done = true
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        FileHandle.standardError.write("ERROR: \(error.localizedDescription)\n".data(using: .utf8)!)
        exitCode = 2
        done = true
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        FileHandle.standardError.write("AUTH_STATUS: \(status.rawValue)\n".data(using: .utf8)!)
        switch status {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            manager.requestLocation()
        case .denied, .restricted:
            exitCode = 3
            done = true
        @unknown default:
            exitCode = 3
            done = true
        }
    }
}

let delegate = LocationDelegate()
let manager = CLLocationManager()
manager.delegate = delegate
manager.desiredAccuracy = kCLLocationAccuracyHundredMeters

// Kick off: if authorization is already granted this requests a fix
// immediately; otherwise the delegate reacts to the authorization change.
switch manager.authorizationStatus {
case .notDetermined:
    manager.requestWhenInUseAuthorization()
case .authorizedAlways, .authorizedWhenInUse:
    manager.requestLocation()
case .denied, .restricted:
    FileHandle.standardError.write("AUTH_STATUS: denied/restricted\n".data(using: .utf8)!)
    exit(3)
@unknown default:
    exit(3)
}

let deadline = Date().addingTimeInterval(30)
while !delegate.done && Date() < deadline {
    RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.5))
}

if !delegate.done {
    FileHandle.standardError.write("ERROR: timed out waiting for a location fix\n".data(using: .utf8)!)
    exit(4)
}
exit(exitCode)
