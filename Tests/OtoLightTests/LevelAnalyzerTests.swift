import XCTest

@testable import OtoLightCore

final class LevelAnalyzerTests: XCTestCase {
    private let rate = 48000.0

    /// `amplitude(t)` の大きさの正弦波を流し、10ミリ秒ごとの明るさを返す。
    private func run(_ analyzer: inout LevelAnalyzer, seconds: Double, hz: Double, amplitude: (Double) -> Double) -> [Double] {
        stride(from: 0, to: Int(seconds * rate), by: 480).map { start in
            analyzer.process((0..<480).map { i in
                let t = Double(start + i) / rate
                return Float(amplitude(t) * sin(2 * .pi * hz * t))
            }, sampleRate: rate)
        }
    }

    func testSilenceStaysDark() {
        var a = LevelAnalyzer()
        XCTAssertEqual(run(&a, seconds: 6, hz: 100) { _ in 0 }.last!, 0, accuracy: 0.01)
        XCTAssertGreaterThan(a.silence, 5)
        _ = run(&a, seconds: 0.1, hz: 100) { _ in 0.1 }
        XCTAssertEqual(a.silence, 0)
    }

    func testBeatsSwingTheLight() {
        var a = LevelAnalyzer()
        // 120BPM: 0.5秒ごとに0.12秒だけ鳴る
        let levels = run(&a, seconds: 4, hz: 80) { $0.truncatingRemainder(dividingBy: 0.5) < 0.12 ? 0.5 : 0.01 }.suffix(200)
        XCTAssertGreaterThan(levels.max()!, 0.85)
        XCTAssertLessThan(levels.min()!, 0.25)
    }

    /// 市販の曲のように音圧が高く、拍と拍の間も音が鳴り続ける曲。120BPM。
    static func denseSong(seconds: Double, rate: Double) -> [Float] {
        var noise: UInt32 = 1
        return (0..<Int(seconds * rate)).map { i in
            let t = Double(i) / rate
            let beat = t.truncatingRemainder(dividingBy: 0.5)
            let kick = 1.1 * exp(-beat * 9) * sin(2 * .pi * (50 * beat + 4 * (1 - exp(-beat * 30))))
            let chord = 0.22 * (sin(2 * .pi * 220 * t) + sin(2 * .pi * 277 * t) + sin(2 * .pi * 330 * t))
            let bassline = 0.25 * sin(2 * .pi * 82 * t)
            noise = noise &* 1_664_525 &+ 1_013_904_223
            let hat = 0.12 * exp(-t.truncatingRemainder(dividingBy: 0.25) * 40) * (Double(noise >> 16) / 32768 - 1)
            return Float(tanh(1.8 * (kick + chord + bassline + hat)) * 0.9)
        }
    }

    func testDenseSongStillPulses() {
        for band in Band.allCases {
            var a = LevelAnalyzer()
            a.settings.gains = band.gains
            let song = Self.denseSong(seconds: 6, rate: rate)
            var levels: [Double] = []
            var loudness: [Double] = []
            for start in stride(from: 0, to: song.count, by: 480) {
                let block = Array(song[start..<start + 480])
                levels.append(a.process(block, sampleRate: rate))
                loudness.append(10 * log10(block.reduce(0) { $0 + Double($1 * $1) } / 480))
            }
            let settled = levels.suffix(300).sorted()
            let db = loudness.suffix(300).sorted()
            print(String(format: "DENSE %@: 音量差 %.1f dB, 明るさ %.0f%%〜%.0f%% (中央 %.0f%%)", band.rawValue, db[285] - db[15],
                         settled[15] * 100, settled[285] * 100, settled[150] * 100))
            XCTAssertGreaterThan(settled[285], 0.75, "拍では明るい")
            XCTAssertLessThan(settled[15], 0.25, "拍の間は暗い")
        }
    }

    /// ドロップのように、低音もシンセもノイズも鳴りっぱなしで、キックが埋もれ気味の音。
    static func drop(seconds: Double, rate: Double) -> [Float] {
        var noise: UInt32 = 1
        return (0..<Int(seconds * rate)).map { i in
            let t = Double(i) / rate
            let beat = t.truncatingRemainder(dividingBy: 0.5)
            let kick = 0.9 * exp(-beat * 14) * sin(2 * .pi * (50 * beat + 4 * (1 - exp(-beat * 30))))
            let bass = 0.5 * sin(2 * .pi * 55 * t) + 0.3 * sin(2 * .pi * 110 * t)
            let synth = [220.0, 277, 330, 440, 880, 1760].reduce(0) { $0 + 0.15 * sin(2 * .pi * $1 * t) }
            noise = noise &* 1_664_525 &+ 1_013_904_223
            return Float(tanh(2.5 * (kick + bass + synth + 0.12 * (Double(noise >> 16) / 32768 - 1))) * 0.95)
        }
    }

    func testDropStillPulsesWithChangeMethod() {
        let song = Self.drop(seconds: 8, rate: rate)
        let cases: [(String, LevelMethod, ClosedRange<Double>?)] = [
            ("変化/自動", .change, nil), ("変化/手動", .change, 0.5...4), ("音量/自動", .volume, nil), ("音量/手動", .volume, -42 ... -1),
        ]
        for (name, method, window) in cases {
            for band in Band.allCases {
                var a = LevelAnalyzer()
                a.settings.method = method
                a.settings.gains = band.gains
                a.settings.sensitivity = 0.11
                a.settings.release = 0.03
                a.settings.window = window
                var hues = Set<Double>()
                var levels: [Double] = []
                for start in stride(from: 0, to: song.count, by: 480) {
                    levels.append(a.process(Array(song[start..<start + 480]), sampleRate: rate))
                    if levels.count > 400 { hues.insert(a.hitHue) }
                }
                let s = levels.suffix(400).sorted()
                print(String(format: "DROP %@/%@: 明るさ %.0f%%〜%.0f%% 中央 %.0f%% 色の切り替え %d", name, band.rawValue, s[12] * 100, s[388] * 100, s[200] * 100, hues.count))
                guard method == .change, window == nil else { continue }
                XCTAssertGreaterThan(s[388], 0.5)
                XCTAssertLessThan(s[200], 0.3)
                XCTAssertLessThan(s[12], 0.05)
                XCTAssertTrue((7...14).contains(hues.count), "4秒に8拍: \(hues.count)")
            }
        }
    }

    /// 上限を上げれば、同じ音でも100%に張り付かなくなる。
    func testWindowCutsOutOfTheRawChange() {
        let song = Self.drop(seconds: 10, rate: rate)
        func brightest(_ window: ClosedRange<Double>?) -> (raw: Double, level: Double) {
            var a = LevelAnalyzer()
            a.settings.method = .change
            a.settings.window = window
            a.settings.release = 0.03
            var best = (raw: 0.0, level: 0.0)
            for start in stride(from: 0, to: song.count, by: 480) {
                let level = a.process(Array(song[start..<start + 480]), sampleRate: rate)
                if start > song.count * 7 / 10 { best = (max(best.raw, a.raw), max(best.level, level)) }
            }
            return best
        }
        let auto = brightest(nil)
        print("WINDOW 元の値の最大 \(auto.raw) dB, 自動の最大 \(auto.level)")
        XCTAssertGreaterThan(auto.level, 0.8)
        XCTAssertGreaterThan(brightest(0...auto.raw * 0.7).level, 0.9)
        XCTAssertLessThan(brightest(0...auto.raw * 2).level, 0.6)
        XCTAssertLessThan(brightest(auto.raw * 1.1...auto.raw * 2).level, 0.01, "下限より小さい変化では光らない")
    }

    /// 自動のとき、静かな曲が急に激しくなっても、元の値は上限からはみ出さない。
    func testAutoRangeNeverClips() {
        let song = Self.denseSong(seconds: 4, rate: rate).map { $0 * 0.1 } + Self.drop(seconds: 4, rate: rate) + Self.denseSong(seconds: 3, rate: rate)
        for method in LevelMethod.allCases {
            var a = LevelAnalyzer()
            a.settings.method = method
            var peaks: [Double] = []
            for start in stride(from: 0, to: song.count - 479, by: 480) {
                _ = a.process(Array(song[start..<start + 480]), sampleRate: rate)
                XCTAssertLessThanOrEqual(a.raw, a.range.upperBound + 1e-9)
                peaks.append(a.range.upperBound)
            }
            for (before, after) in zip(peaks, peaks.dropFirst()) where after < before {
                XCTAssertLessThan(before - after, 0.05, "戻るときはゆっくり")
            }
        }
    }

    func testPitchHue() {
        for (hz, expected) in [(60.0, 0.0), (8000.0, 0.75)] {
            var a = LevelAnalyzer()
            _ = run(&a, seconds: 2, hz: hz) { $0.truncatingRemainder(dividingBy: 0.5) < 0.1 ? 0.5 : 0.01 }
            XCTAssertEqual(a.pitchHue, expected, accuracy: 0.2)
        }
    }

    func testQuietAndLoudSongsLookTheSame() {
        var results: [Double] = []
        for gain in [0.05, 0.8] {
            var a = LevelAnalyzer()
            results.append(run(&a, seconds: 3, hz: 200) { _ in gain }.last!)
        }
        XCTAssertEqual(results[0], results[1], accuracy: 0.05)
    }

    func testSteadySoundIsBrightAndStopsWithTheMusic() {
        var a = LevelAnalyzer()
        XCTAssertGreaterThan(run(&a, seconds: 3, hz: 200) { _ in 0.3 }.last!, 0.8)
        XCTAssertLessThan(run(&a, seconds: 1, hz: 200) { _ in 0 }.last!, 0.02)
    }

    func testBassBandIgnoresTreble() {
        var a = LevelAnalyzer()
        a.settings.gains = Band.bass.gains
        XCTAssertGreaterThan(run(&a, seconds: 1, hz: 60) { _ in 0.3 }.last!, 0.8)
        XCTAssertLessThan(run(&a, seconds: 2, hz: 3000) { _ in 0.3 }.last!, 0.1)
    }

    func testEachBandHearsItsOwnFrequency() {
        for (i, hz) in Bands.centers.enumerated() {
            var a = LevelAnalyzer()
            _ = run(&a, seconds: 0.5, hz: hz) { _ in 0.5 }
            XCTAssertEqual(a.bandLevels.firstIndex(of: a.bandLevels.max()!), i, "\(hz)Hz")
            XCTAssertEqual(a.bandLevels[i], -9, accuracy: 2.5, "\(hz)Hz")
        }
    }

    func testGainAndFixedRange() {
        var a = LevelAnalyzer()
        a.settings.gains = Bands.centers.map { $0 == 1000 ? 0 : Bands.off }
        a.settings.window = -29 ... -9
        a.settings.sensitivity = 0
        _ = run(&a, seconds: 1, hz: 1000) { _ in 0.05 }
        XCTAssertEqual(a.total, -29, accuracy: 0.5)
        XCTAssertLessThan(a.level, 0.05)
        a.settings.gains[4] = 20
        _ = run(&a, seconds: 1, hz: 1000) { _ in 0.05 }
        XCTAssertEqual(a.total, -9, accuracy: 0.5, "ゲインの分だけ上がる")
        XCTAssertGreaterThan(a.level, 0.9)
    }

    func testAttackIsFast() {
        var a = LevelAnalyzer()
        _ = run(&a, seconds: 1, hz: 200) { _ in 0.3 }
        _ = run(&a, seconds: 1, hz: 200) { _ in 0.001 }
        XCTAssertGreaterThan(run(&a, seconds: 0.03, hz: 200) { _ in 0.3 }.last!, 0.7, "30ミリ秒以内に明るくなる")
    }
}
