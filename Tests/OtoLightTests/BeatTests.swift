import AudioToolbox
import XCTest

@testable import OtoLight
@testable import OtoLightCore

final class BeatTests: XCTestCase {
    func testFlashesOnEveryBeat() {
        let pattern = ClubPattern()
        XCTAssertTrue(pattern.frame(position: 8, lamp: 0, of: 2).isLit)
        XCTAssertTrue(pattern.frame(position: 7.9999999, lamp: 0, of: 2).isLit)
        XCTAssertFalse(pattern.frame(position: 8.5, lamp: 0, of: 2).isLit)
        XCTAssertTrue(pattern.frame(position: -3, lamp: 1, of: 2).isLit, "拍は負の数にもなる")
    }

    func testAlternatesBetweenLamps() {
        var pattern = ClubPattern()
        pattern.lights = .alternate
        for beat in -4..<4 {
            let lit = (0..<2).map { pattern.frame(position: Double(beat), lamp: $0, of: 2).isLit }
            XCTAssertEqual(lit.filter { $0 }.count, 1)
            XCTAssertEqual(lit[0], beat % 2 == 0)
            XCTAssertTrue(pattern.frame(position: Double(beat), lamp: 0, of: 1).isLit, "1台なら毎拍光る")
        }
    }

    func testColorChangesPerBeatOrBar() {
        func hues(_ colors: ClubPattern.Colors) -> [Double?] {
            var pattern = ClubPattern()
            pattern.colors = colors
            return (0..<8).map { pattern.frame(position: Double($0) + 0.1, lamp: 0, of: 1).hue }
        }
        XCTAssertEqual(Set(hues(.beat)).count, 8)
        XCTAssertEqual(Set(hues(.bar)).count, 2)
        XCTAssertEqual(hues(.keep), Array(repeating: nil, count: 8))
    }

    /// OtoLightを先に起動しておき、あとから擬似djay（別プロセス）がつながる。
    func testReceivesBeatWithoutDisturbingTheDJ() throws {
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
