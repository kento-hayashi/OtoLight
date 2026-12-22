import SwiftUI
import XCTest

@testable import OtoLight
@testable import OtoLightCore

/// `OTOLIGHT_SNAPSHOTS=<フォルダ>` を付けると、画面の見た目をPNGで書き出す（ガラスは写らない）。
@MainActor final class SnapshotTests: XCTestCase {
    func testOldPreferencesAreKept() throws {
        let old = Data(#"{"bassOnly":true,"darkest":0.2,"brightest":0.9,"sensitivity":0.1,"release":0.05,"excluded":["A"]}"#.utf8)
        let read = try JSONDecoder().decode(Preferences.self, from: old)
        XCTAssertEqual(read.darkest, 0.2)
        XCTAssertEqual(read.excluded, ["A"])
        XCTAssertEqual(read.gains, Band.all.gains)
        for (old, method, manual) in [("change", LevelMethod.change, false), ("song", .volume, false), ("fixed", .volume, true)] {
            let read = try JSONDecoder().decode(Preferences.self, from: Data(#"{"method":"\#(old)","quietest":-42,"loudest":-1}"#.utf8))
            XCTAssertEqual(read.method, method)
            XCTAssertEqual(read.isManual, manual)
            XCTAssertEqual(read.quietest, -42)
            let again = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(read))
            XCTAssertEqual(again, read)
        }
    }

    func testScreens() throws {
        guard let path = ProcessInfo.processInfo.environment["OTOLIGHT_SNAPSHOTS"] else { throw XCTSkip("書き出し先の指定なし") }
        var stats = LampLink.Stats()
        stats.updatesPerSecond = 21.6
        let lamps: [LampCenter.Lamp] = [
            .init(model: .floorLamp, mac: "A1B2C3D4E5F6", phase: .running, stats: stats),
            .init(model: .rgbicStripLight, mac: "A1B2C3D4E5F7", phase: .running, stats: stats, color: .init(r: 120, g: 90, b: 255)),
        ]
        let locked = lamps.map { LampCenter.Lamp(model: $0.model, mac: $0.mac, hasKey: false) }
        let ready = lamps.map { LampCenter.Lamp(model: $0.model, mac: $0.mac) }
        let testing = AppModel(previewLamps: lamps, running: true, brightness: 1)
        testing.test.isOn = true
        let club = AppModel(previewLamps: lamps, running: true)
        club.preferences.isClub = true
        club.beats.tempo = 128
        club.beats.count = 2
        club.glow.each = [lamps[0].id: .init(brightness: 1, color: .init(hue: 0.9)), lamps[1].id: .init(brightness: 0.3, color: .init(hue: 0.55))]
        club.beats.section = .buildup
        let waiting = AppModel(previewLamps: lamps, running: true, brightness: 0.5)
        waiting.preferences.isClub = true
        waiting.preferences.club.kind = .fade
        var tuned = Preferences()
        tuned.gains = [6, 0, -6, -12, -24, -24, 3, 0]
        tuned.isManual = true
        tuned.window = 2...11
        let meter = Meter()
        let bands = [-12.0, -18, -24, -28, -33, -38, -44, -50]
        meter.add(Reading(bands: bands, span: 0.4...8.2, range: 2...11, brightness: 0.05))
        meter.add(Reading(bands: bands, span: 3...5.5, range: 2...11, brightness: 0.62))
        let updates = Updates { false }
        let screens: [(String, AnyView)] = [
            ("searching", AnyView(ContentView(model: AppModel(previewLamps: []), updates: updates))),
            ("denied", AnyView(ContentView(model: AppModel(previewLamps: [], bluetooth: .denied), updates: updates))),
            ("locked", AnyView(ContentView(model: AppModel(previewLamps: locked), updates: updates))),
            ("ready", AnyView(ContentView(model: AppModel(previewLamps: ready), updates: updates))),
            ("running", AnyView(ContentView(model: AppModel(previewLamps: lamps, running: true, brightness: 0.85), updates: updates))),
            ("silent", AnyView(ContentView(model: AppModel(previewLamps: lamps, running: true, silent: true, brightness: 0.05), updates: updates))),
            ("club", AnyView(ContentView(model: club, updates: updates))),
            ("update", AnyView(ContentView(model: club, updates: Updates(waiting: "0.9.0")))),
            ("timing", AnyView(TimingSheet(model: club, lamp: lamps[0].mac, time: 1000.08))),
            ("waiting", AnyView(ContentView(model: waiting, updates: updates))),
            ("testing", AnyView(ContentView(model: testing, updates: updates))),
            ("tuning", AnyView(TuningPanel(preferences: .constant(tuned), meter: meter).frame(width: 620))),
            ("login", AnyView(LoginSheet(model: AppModel(previewLamps: locked)))),
        ]
        for scheme in [NSAppearance.Name.aqua, .darkAqua] {
            for (name, view) in screens {
                let host = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: scheme)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let file = "\(name)-\(scheme == .aqua ? "light" : "dark").png"
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appendingPathComponent(file))
            }
        }
    }
}
