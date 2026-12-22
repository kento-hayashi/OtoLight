import XCTest

@testable import OtoLightCore

/// 作った曲で、展開の変わり目が分かるかを確かめる。
final class SectionTests: XCTestCase {
    private let rate = 24000.0

    private struct Part { var beats: Double; var kick = true; var drone = false; var riser = false; var boomAt: Double? }

    /// - Returns: 展開が変わった拍と、その展開
    private func sections(_ parts: [Part], tempo: Double, known: Bool = true, volume: Double = 1) -> [(beat: Double, section: SongSection)] {
        var analyzer = LevelAnalyzer()
        var detector = SectionDetector()
        var changes: [(Double, SongSection)] = []
        var noise: UInt32 = 1
        let total = parts.reduce(0) { $0 + $1.beats }
        let perBeat = 60 / tempo
        var block: [Float] = []
        for i in 0..<Int(total * perBeat * rate) {
            let time = Double(i) / rate
            var beat = time / perBeat
            var part = parts[0]
            for p in parts { part = p; if beat < p.beats { break }; beat -= p.beats }
            noise = noise &* 1_664_525 &+ 1_013_904_223
            let hiss = Double(noise >> 16) / 32768 - 1
            let x = (beat - beat.rounded(.down)) * perBeat
            var y = [220.0, 277, 330, 440, 880].reduce(0) { $0 + 0.06 * sin(2 * .pi * $1 * time) }
            func boom(_ x: Double) -> Double { sin(2 * .pi * (50 * x + 5 * (1 - exp(-x * 30)))) * exp(-x * 9) }
            if part.kick {
                y += 0.8 * boom(x) + 0.3 * sin(2 * .pi * 55 * time) * min(1, x / 0.2)
                let offbeat = abs(beat - beat.rounded(.down) - 0.5) * perBeat
                y += 0.1 * hiss * exp(-offbeat * 60)
            }
            if part.drone { y += 0.45 * sin(2 * .pi * 55 * time) }
            if part.riser {
                let rise = beat / part.beats
                y += 0.3 * rise * rise * hiss + 0.25 * hiss * exp(-(beat * 2 - (beat * 2).rounded(.down)) * perBeat / 2 * 25) * rise
            }
            if let at = part.boomAt, beat >= at { y += 0.8 * boom((beat - at) * perBeat) }
            block.append(Float(tanh(1.5 * y) * 0.9 * volume))
            if block.count == 256 {
                _ = analyzer.process(block, sampleRate: rate)
                let before = detector.section
                detector.process(bands: analyzer.bandLevels, duration: 256 / rate, at: time, tempo: known ? tempo : nil)
                if detector.section != before { changes.append((time / perBeat, detector.section)) }
                block.removeAll(keepingCapacity: true)
            }
        }
        return changes
    }

    private func check(_ found: [(beat: Double, section: SongSection)], _ name: String, tempo: Double, drop: Double) throws {
        XCTAssertEqual(found.map(\.section), [.breakdown, .buildup, .drop], "\(name) \(found)")
        let hit = try XCTUnwrap(found.last)
        let late = (hit.beat - drop) * 60 / tempo
        XCTAssertGreaterThan(late, -0.001, name)
        XCTAssertLessThan(late, 0.035, "\(name): ドロップの1発目で分かる")
        XCTAssertLessThan(found[0].beat, 32 + 6, name)
    }

    func testBreakBuildupDrop() throws {
        let parts = [Part(beats: 32), Part(beats: 16, kick: false), Part(beats: 16, kick: false, riser: true), Part(beats: 16)]
        for tempo in [90.0, 128, 174] {
            try check(sections(parts, tempo: tempo), "\(tempo)", tempo: tempo, drop: 64)
        }
        try check(sections(parts, tempo: 128, known: false), "BPM不明", tempo: 128, drop: 64)
        try check(sections(parts, tempo: 128, volume: 0.1), "小さい音", tempo: 128, drop: 64)
    }

    func testBreakWithSustainedBass() throws {
        let parts = [Part(beats: 32), Part(beats: 16, kick: false, drone: true), Part(beats: 16, kick: false, drone: true, riser: true), Part(beats: 16)]
        try check(sections(parts, tempo: 128), "低音が残るブレイク", tempo: 128, drop: 64)
    }

    func testFillIsNotABreak() {
        let parts = [Part(beats: 32), Part(beats: 4, kick: false), Part(beats: 32)]
        XCTAssertEqual(sections(parts, tempo: 128).map(\.section), [])
    }

    func testSingleBoomIsNotADrop() {
        let parts = [Part(beats: 32), Part(beats: 40, kick: false, boomAt: 16)]
        let found = sections(parts, tempo: 128)
        XCTAssertEqual(found.last?.section, .breakdown, "\(found)")
        XCTAssertLessThan(found.last?.beat ?? 99, 32 + 16 + 6)
    }

    func testDropSettlesIntoGroove() {
        let parts = [Part(beats: 32), Part(beats: 16, kick: false), Part(beats: 48)]
        XCTAssertEqual(sections(parts, tempo: 128).map(\.section), [.breakdown, .drop, .groove])
    }
}
