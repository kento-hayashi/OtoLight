import AudioToolbox
import XCTest

@testable import OtoLight
@testable import OtoLightCore

final class BeatTests: XCTestCase {
    private func pattern(_ kind: ClubPattern.Kind, _ change: (inout ClubPattern) -> Void = { _ in }) -> ClubPattern {
        var pattern = ClubPattern()
        pattern.kind = kind
        change(&pattern)
        return pattern
    }

    private func level(_ pattern: ClubPattern, _ position: Double, _ lamp: Int = 0, of count: Int = 2) -> Double {
        pattern.light(position: position, tempo: 128, lamp: lamp, of: count).level
    }

    func testFlashesOnEveryBeat() {
        for kind in [ClubPattern.Kind.flash, .fade] {
            XCTAssertEqual(level(pattern(kind), 8), 1)
            XCTAssertEqual(level(pattern(kind), 7.9999999), 1)
            XCTAssertEqual(level(pattern(kind), 8.8), 0)
            XCTAssertEqual(level(pattern(kind), -3, 1), 1, "拍は負の数にもなる")
        }
    }

    func testAlternatesBetweenLamps() {
        let pattern = pattern(.flash) { $0.lights = .alternate }
        for beat in -4..<4 {
            XCTAssertEqual(level(pattern, Double(beat), 0) + level(pattern, Double(beat), 1), 1)
            XCTAssertEqual(level(pattern, Double(beat), 0), beat % 2 == 0 ? 1 : 0)
            XCTAssertEqual(level(pattern, Double(beat), 0, of: 1), 1, "1台なら毎拍光る")
        }
    }

    func testColorChangesPerBeatOrBar() {
        func hues(_ colors: ClubPattern.Colors) -> [Double?] {
            let pattern = pattern(.flash) { $0.colors = colors }
            return (0..<8).map { pattern.light(position: Double($0) + 0.1, tempo: 128, lamp: 0, of: 1).hue }
        }
        XCTAssertEqual(Set(hues(.beat)).count, 8)
        XCTAssertEqual(Set(hues(.bar)).count, 2)
        XCTAssertEqual(hues(.keep), Array(repeating: nil, count: 8))
    }

    /// どの光り方・展開・台数でも、値がおかしくならず、明暗か色がはっきり動く。
    func testEveryPatternMoves() {
        for kind in ClubPattern.Kind.allCases {
            for section in SongSection.allCases {
                for count in 1...3 {
                    for lamp in 0..<count {
                        let lights = stride(from: -40.0, to: 40, by: 0.05).map {
                            pattern(kind).light(position: $0, tempo: 128, lamp: lamp, of: count, section: section, elapsed: max(0, $0))
                        }
                        XCTAssertTrue(lights.allSatisfy { (0...1).contains($0.level) && (0..<1).contains($0.hue ?? 0) && (0...1).contains($0.white) })
                        XCTAssertGreaterThan(lights.map(\.level).max()! - lights.map(\.level).min()!, 0.5, "\(kind) \(section)")
                    }
                }
            }
        }
    }

    func testAutoFollowsTheSections() {
        func lights(_ section: SongSection, _ elapsed: Double) -> [Light] {
            stride(from: 0.0, to: 4, by: 0.05).map { pattern(.auto).light(position: $0, tempo: 128, lamp: 0, of: 2, section: section, elapsed: elapsed) }
        }
        func flashes(_ lights: [Light]) -> Int { zip(lights, lights.dropFirst()).filter { $0.level == 0 && $1.level > 0 }.count }
        XCTAssertLessThan(lights(.breakdown, 4).map(\.level).max()!, 0.6)
        XCTAssertGreaterThan(flashes(lights(.buildup, 10)), flashes(lights(.buildup, 2)))
        XCTAssertGreaterThan(lights(.buildup, 20)[0].white, lights(.buildup, 2)[0].white)
        XCTAssertTrue(lights(.drop, 0.5).allSatisfy { $0.level == 1 && $0.color == .init(r: 255, g: 255, b: 255) })
        // ランプが追いつけない速さにはしない
        let fast = stride(from: 0.0, to: 4, by: 0.02).map { pattern(.auto).light(position: $0, tempo: 174, lamp: 0, of: 2, section: .buildup, elapsed: 20) }
        XCTAssertLessThanOrEqual(Double(flashes(fast) + 1) / 4 * 174 / 60, 6.5)
    }

    func testOldClubSettingsAreKept() throws {
        let old = Data(#"{"lights":"alternate","colors":"bar","flashes":2,"advance":0.05}"#.utf8)
        let read = try JSONDecoder().decode(ClubPattern.self, from: old)
        XCTAssertEqual(read, pattern(.auto) { $0.lights = .alternate; $0.colors = .bar; $0.flashes = 2; $0.advance = 0.05 })
    }

    /// OtoLightを先に起動しておき、あとから擬似djay（別プロセス）がつながる。
    func testReceivesBeatWithoutDisturbingTheDJ() throws {
        // 動いている本物のDJソフトとは、絶対につながない
        setenv("OTOLIGHT_LINK_PORT", "\(Int.random(in: 21000...29000))", 1)
        let link = BeatLink()
        link.start()
        XCTAssertNil(link.beat)
        Thread.sleep(forTimeInterval: 3)

        let dj = Process()
        dj.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("FakeDJ")
        dj.arguments = ["128"]
        let (input, output) = (Pipe(), Pipe())
        dj.standardInput = input
        dj.standardOutput = output
        let lock = NSLock()
        var lines: [[Double]] = []
        output.fileHandleForReading.readabilityHandler = { handle in
            let text = String(decoding: handle.availableData, as: UTF8.self)
            lock.withLock { lines += text.split(separator: "\n").map { $0.split(separator: " ").compactMap { Double($0) } }.filter { $0.count == 4 } }
        }
        try dj.run()
        defer { dj.terminate() }

        func wait(_ condition: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(6)
            while Date() < end { if condition() { return true }; usleep(20_000) }
            return false
        }
        func error() throws -> Double {
            let theirs = try XCTUnwrap(lock.withLock { lines.last })
            let gap = try XCTUnwrap(link.beat).position(at: theirs[2]) - theirs[1]
            return (gap - (gap / 4).rounded() * 4) * 60 / theirs[0]
        }
        XCTAssertTrue(wait { abs((link.beat?.tempo ?? 0) - 128) < 0.01 }, "\(String(describing: link.beat))")
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(try error(), 0, accuracy: 0.005, "小節の中の位置まで合う")
        XCTAssertEqual(Set(lock.withLock { lines.map { ($0[0] * 100).rounded() } }), [12800], "djayのテンポを一度も変えない")

        input.fileHandleForWriting.write(Data("174\n".utf8))
        XCTAssertTrue(wait { abs((link.beat?.tempo ?? 0) - 174) < 0.01 })
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(try error(), 0, accuracy: 0.005)

        try input.fileHandleForWriting.close()
        XCTAssertTrue(wait { link.beat == nil }, "切れたら音に戻せるように nil になる")
    }

    func testOutputsAreSplitIntoPairs() {
        XCTAssertEqual(AudioOutput.split(device: "a", name: "スピーカー", streams: [2]).map(\.name), ["スピーカー"])
        XCTAssertEqual(AudioOutput.split(device: "a", name: "DJ", streams: [4]).map(\.name), ["DJ（1-2ch）", "DJ（3-4ch）"])
        let two = AudioOutput.split(device: "a", name: "DJ", streams: [2, 2])
        XCTAssertEqual(two.map(\.name), ["DJ（1-2ch）", "DJ（3-4ch）"])
        XCTAssertEqual(two.map(\.stream), [0, 1])
        XCTAssertEqual(two.map(\.channels), [0..<2, 0..<2])
        XCTAssertFalse(AudioOutput.all().isEmpty)
        XCTAssertEqual(Set(AudioOutput.all().map(\.id)).count, AudioOutput.all().count)
    }

    func testOnlyChosenChannelsAreHeard() {
        var samples: [Float] = [0.2, 0.4, 0.9, 0.9, -0.2, -0.4, 0.9, 0.9]  // 4チャンネル×2
        samples.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 4, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            XCTAssertEqual(SystemAudio.mono(&list, 0..<2)[0], 0.3, accuracy: 1e-6)
            XCTAssertEqual(SystemAudio.mono(&list, 0..<2)[1], -0.3, accuracy: 1e-6)
            XCTAssertEqual(SystemAudio.mono(&list, 2..<4)[0], 0.9, accuracy: 1e-6)
            XCTAssertEqual(SystemAudio.mono(&list, nil)[0], 0.6, accuracy: 1e-6)
        }
    }

    func testClubPreferencesSurviveSaving() throws {
        var saved = Preferences()
        saved.isClub = true
        saved.club.flashes = 2
        saved.club.lights = .alternate
        saved.source = AudioOutput(device: "x", stream: 1, channels: 0..<2, name: "DJ")
        XCTAssertEqual(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(saved)), saved)
    }
}
