import XCTest

@testable import OtoLightCore

/// 本物と同じ手順で応答する擬似ランプ。
private final class FakeLamp: LampTransport {
    weak var link: LampLink?
    let queue: DispatchQueue
    let mode: LampCipher.Mode
    var isOn: Bool
    var brightness: Int
    var delay = 0.03
    var key = testKey
    var muted = false
    var dropReplies = 0
    var rejections = 0
    var staleReply: Data?
    var opens = 0
    var received: [Int] = []
    var arrivals: [(time: Double, brightness: Int)] = []
    var color: [UInt8] = [10, 20, 30]
    var mostWaiting = 0
    private var iv = Data()
    private var waiting = 0

    init(_ queue: DispatchQueue, mode: LampCipher.Mode, isOn: Bool = true, brightness: Int = 70) {
        self.queue = queue
        self.mode = mode
        self.isOn = isOn
        self.brightness = brightness
    }

    func open() {
        opens += 1
        queue.asyncAfter(deadline: .now() + 0.01) {
            self.link?.didOpen()
            if let stale = self.staleReply { self.link?.didReceive(stale) }
        }
    }
    func close() {
        waiting = 0
        queue.async { self.link?.didClose("こちらから切断") }  // 本物と同じく、自分で切っても通知が来る
    }

    func write(_ packet: Data) {
        waiting += 1
        mostWaiting = max(mostWaiting, waiting)
        guard !muted else { return }
        let reply = respond([UInt8](packet))
        if dropReplies > 0 {
            dropReplies -= 1
            waiting -= 1
            return
        }
        queue.asyncAfter(deadline: .now() + delay) {
            self.waiting -= 1
            self.link?.didReceive(reply)
        }
    }

    private func crypt(_ data: Data) -> Data {
        try! LampCipher.ctr(key: Data(hex: key.key)!, counter: mode == .gcm ? iv + Data([0, 0, 0, 2]) : iv, data)
    }

    private func respond(_ p: [UInt8]) -> Data {
        if p[1] == 0 {
            iv = Data((0..<(mode == .gcm ? 12 : 16)).map { _ in UInt8.random(in: 0...255) })
            return Data([1, 0, mode.rawValue, 0]) + iv + Data(count: 16 - iv.count)
        }
        let command = [UInt8](crypt(Data(p[4...])))
        var body = Data()
        var status: UInt8 = 1
        switch Array(command.prefix(3)) {
        case [0x0F, 0x4A, 0x01] where rejections > 0:
            rejections -= 1
            return Data([4])
        case [0x0F, 0x4A, 0x01]:
            body = Data([isOn ? 0x80 : 0, UInt8(brightness), 10, 20, 30, 0, 0x0A, 0x8C, 0, 2])
            body[1] = UInt8(brightness)
        case [0x0F, 0x49, 0x01]:
            switch command[3] {
            case 1: isOn = true
            case 2: isOn = false
            case 0x14:
                brightness = Int(command[4])
                received.append(brightness)
            case 0x12:
                brightness = Int(command[4])
                color = Array(command[5...7])
                received.append(brightness)
                arrivals.append((ProcessInfo.processInfo.systemUptime, brightness))
            default: status = 5
            }
        default: status = 4
        }
        let reply = Data([status, 0xAB, 0, 0]) + (body.isEmpty ? body : crypt(body))
        if mode == .gcm {
            var n = [UInt8](iv)
            for i in n.indices.reversed() { n[i] &+= 1; if n[i] != 0 { break } }
            iv = Data(n)
        }
        return reply
    }
}

final class LampLinkTests: XCTestCase {
    private let queue = DispatchQueue(label: "test")

    private func make(_ lamp: FakeLamp) -> LampLink {
        let link = LampLink(transport: lamp, label: "test", key: testKey, queue: queue)
        lamp.link = link
        return link
    }

    private func wait(_ seconds: Double, until condition: @escaping () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if queue.sync(execute: condition) { return true }
            usleep(5000)
        }
        return false
    }

    private func follow(_ mode: LampCipher.Mode) {
        let lamp = FakeLamp(queue, mode: mode)
        let link = make(lamp)
        queue.sync { link.start() }
        XCTAssertTrue(wait(2) { link.phase == .running })
        // 音声と同じ約100回/秒で1.2秒間送る
        let began = Date()
        for i in 0..<120 {
            queue.sync { link.setBrightness(i % 100) }
            usleep(10000)
        }
        queue.sync { link.setBrightness(33) }
        XCTAssertTrue(wait(0.3) { lamp.brightness == 33 }, "最後の値がすぐ届く")
        queue.sync {
            XCTAssertLessThanOrEqual(lamp.mostWaiting, mode == .gcm ? 1 : 2, "命令をためない")
            XCTAssertGreaterThan(lamp.received.count, 15)
            XCTAssertLessThan(Double(lamp.received.count), Date().timeIntervalSince(began) * 25 + 2, "最大25回/秒に抑える")
            XCTAssertGreaterThan(link.stats.updatesPerSecond, 10)
            XCTAssertEqual(link.original?.color, .init(r: 10, g: 20, b: 30))
        }
        let done = expectation(description: "stopped")
        queue.sync { link.stop { done.fulfill() } }
        wait(for: [done], timeout: 1)
        queue.sync {
            XCTAssertEqual(lamp.brightness, 70, "元の明るさに戻る")
            XCTAssertTrue(lamp.isOn)
            XCTAssertEqual(link.phase, .idle)
        }
    }

    func testSlowLampStillGetsFrequentUpdates() {
        let lamp = FakeLamp(queue, mode: .ctr)
        lamp.delay = 0.115  // 実機で測った往復時間
        let link = make(lamp)
        queue.sync { link.start() }
        XCTAssertTrue(wait(2) { link.phase == .running })
        for i in 0..<200 {
            queue.sync { link.setBrightness(i % 100) }
            usleep(10000)
        }
        XCTAssertGreaterThan(queue.sync { link.stats.updatesPerSecond }, 14)
    }

    func testFollowsLatestLevelWithGCM() { follow(.gcm) }
    func testFollowsLatestLevelWithCTR() { follow(.ctr) }

    func testShortFlashIsNotMissed() {
        let lamp = FakeLamp(queue, mode: .ctr)
        lamp.delay = 0.115
        let link = make(lamp)
        queue.sync { link.start() }
        XCTAssertTrue(wait(2) { link.phase == .running })
        for i in 0..<250 {  // 0.5秒ごとに20ミリ秒だけ光る
            queue.sync { link.setBrightness(i % 50 < 2 ? 100 : 5 + i % 3) }
            usleep(10000)
        }
        XCTAssertTrue(wait(0.5) { lamp.brightness < 10 }, "光ったままにならない")
        XCTAssertEqual(queue.sync { lamp.received.filter { $0 == 100 }.count }, 5)
    }

    /// 往復0.115秒のランプに、128 BPMの拍を遅れの分だけ早く送る。
    func testFlashesArriveOnTheBeat() { beatsArriveOnTime(.flash) }
    func testFadesArriveOnTheBeat() { beatsArriveOnTime(.fade) }  // 命令の多い光り方でも、次の拍に遅れない

    private func beatsArriveOnTime(_ kind: ClubPattern.Kind) {
        let lamp = FakeLamp(queue, mode: .ctr)
        lamp.delay = 0.115
        let link = make(lamp)
        queue.sync { link.start() }
        XCTAssertTrue(wait(2) { link.phase == .running })
        let beat = Beat(tempo: 128, position: 0, time: ProcessInfo.processInfo.systemUptime)
        var pattern = ClubPattern()
        pattern.kind = kind
        for _ in 0..<1200 {
            queue.sync {
                let light = pattern.light(position: beat.position(at: ProcessInfo.processInfo.systemUptime + link.latency), tempo: 128, lamp: 0, of: 1)
                link.setBrightness(Int(5 + 95 * light.level), color: light.color)
            }
            usleep(5000)
        }
        let (arrivals, latency) = queue.sync { (lamp.arrivals, link.latency) }
        let flashes = arrivals.enumerated().filter { $0.element.brightness == 100 && $0.offset > 0 && arrivals[$0.offset - 1].brightness == 5 }.map(\.element.time)
        let errors = flashes.dropFirst(2).map { time -> Double in
            let position = beat.position(at: time + latency)
            return (position - position.rounded()) * 60 / 128
        }
        XCTAssertGreaterThan(errors.count, 8)
        print("ずれ(ms)", kind, errors.map { Int(($0 * 1000).rounded()) })
        // GitHubの仮想マシンはときどき一瞬止まるので、そこでだけ1割の外れを許す
        let sizes = errors.map(abs).sorted()
        let allowed = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == nil ? 0 : sizes.count / 10
        XCTAssertLessThan(sizes.dropLast(allowed).last ?? 1, 0.03, "\(errors)")
    }

    func testChangedColorIsRestored() {
        let lamp = FakeLamp(queue, mode: .ctr)
        let link = make(lamp)
        queue.sync { link.start(); link.setBrightness(50, color: .init(r: 255, g: 0, b: 0)) }
        XCTAssertTrue(wait(2) { lamp.color == [255, 0, 0] && lamp.brightness == 50 })
        queue.sync { link.setBrightness(50, color: .init(r: 0, g: 0, b: 255)) }
        XCTAssertTrue(wait(1) { lamp.color == [0, 0, 255] }, "明るさが同じでも色は届く")
        let done = expectation(description: "stopped")
        queue.sync { link.stop { done.fulfill() } }
        wait(for: [done], timeout: 1)
        XCTAssertEqual(queue.sync { lamp.color }, [10, 20, 30])
        XCTAssertEqual(queue.sync { lamp.brightness }, 70)
    }

    func testColorIsRestoredAfterColorOnly() {
        let lamp = FakeLamp(queue, mode: .ctr)
        let link = make(lamp)
        queue.sync { link.setStyle(.colorOnly); link.start(); link.setBrightness(50) }
        XCTAssertTrue(wait(2) { lamp.color == [5, 10, 15] && lamp.brightness == 100 })
        queue.sync { link.setStyle(.level) }
        XCTAssertTrue(wait(1) { lamp.color == [10, 20, 30] && lamp.brightness == 50 })
        let done = expectation(description: "stopped")
        queue.sync { link.stop { done.fulfill() } }
        wait(for: [done], timeout: 1)
        XCTAssertEqual(queue.sync { lamp.brightness }, 70)
        XCTAssertEqual(queue.sync { lamp.color }, [10, 20, 30])
    }

    func testLampThatWasOffIsTurnedOffAgain() {
        let lamp = FakeLamp(queue, mode: .gcm, isOn: false, brightness: 40)
        let link = make(lamp)
        queue.sync { link.start() }
        XCTAssertTrue(wait(2) { link.phase == .running && lamp.isOn })
        queue.sync { link.setBrightness(90) }
        let done = expectation(description: "stopped")
        queue.sync { link.stop { done.fulfill() } }
        wait(for: [done], timeout: 1)
        queue.sync {
            XCTAssertFalse(lamp.isOn)
            XCTAssertEqual(lamp.brightness, 40)
        }
    }

    func testReconnectsAndStillRestoresOriginalBrightness() {
        let lamp = FakeLamp(queue, mode: .gcm)
        let link = make(lamp)
        queue.sync { link.start() }
        XCTAssertTrue(wait(2) { link.phase == .running })
        queue.sync { link.setBrightness(5) }
        XCTAssertTrue(wait(1) { lamp.brightness == 5 })
        queue.sync { link.didClose("test") }
        XCTAssertTrue(wait(2) { link.phase == .running && lamp.opens == 2 })
        let done = expectation(description: "stopped")
        queue.sync { link.stop { done.fulfill() } }
        wait(for: [done], timeout: 1)
        XCTAssertEqual(queue.sync { lamp.brightness }, 70)
    }

    func testOneLostReplyDoesNotStopTheLight() {
        let lamp = FakeLamp(queue, mode: .ctr)
        let link = make(lamp)
        queue.sync { link.start() }
        XCTAssertTrue(wait(2) { link.phase == .running })
        queue.sync { lamp.dropReplies = 2; link.setBrightness(20) }
        usleep(100_000)
        queue.sync { link.setBrightness(21) }
        usleep(100_000)
        queue.sync { link.setBrightness(80) }
        XCTAssertTrue(wait(0.7) { lamp.brightness == 80 }, "すぐに次の明るさが届く")
        XCTAssertFalse(wait(2.5) { link.phase != .running }, "つなぎ直さない")
        XCTAssertEqual(queue.sync { lamp.opens }, 1)
    }

    func testSilentLampIsRetried() {
        let lamp = FakeLamp(queue, mode: .ctr)
        let link = make(lamp)
        queue.sync { link.start() }
        XCTAssertTrue(wait(2) { link.phase == .running })
        queue.sync { lamp.muted = true; link.setBrightness(5) }
        XCTAssertTrue(wait(3) { link.phase == .connecting })
        XCTAssertFalse(wait(0.05) { link.retries != 1 }, "1回の切断を二重に数えない")
        queue.sync { lamp.muted = false }
        XCTAssertTrue(wait(0.6) { link.phase == .running }, "すぐに復帰する")
        XCTAssertEqual(queue.sync { lamp.opens }, 2)
    }

    func testStaleReplyIsNotMistakenForWrongKey() {
        let lamp = FakeLamp(queue, mode: .ctr)
        lamp.staleReply = Data([1]) + Data(count: 14)  // 実機で再接続の直後に届いた長さ
        let link = make(lamp)
        queue.sync { link.start() }
        XCTAssertTrue(wait(1) { link.phase == .running })
        XCTAssertEqual(queue.sync { lamp.opens }, 1)
    }

    func testWrongKeyIsReported() {
        let lamp = FakeLamp(queue, mode: .gcm)
        lamp.key = LampKey(keyID: "ab", key: "ffffffffffffffffffffffffffffffff")!
        let link = make(lamp)
        queue.sync { link.start() }
        XCTAssertTrue(wait(2) { link.phase == .badKey })
        XCTAssertEqual(queue.sync { lamp.opens }, 2, "一度だけ確かめ直し、何度も試さない")
    }

    func testOneRejectionIsNotAWrongKey() {
        let lamp = FakeLamp(queue, mode: .ctr)
        lamp.rejections = 1
        let link = make(lamp)
        queue.sync { link.start() }
        XCTAssertTrue(wait(2) { link.phase == .running })
        // 動いている途中のつなぎ直しでも止まらない
        queue.sync { lamp.rejections = 1; link.didClose("test") }
        XCTAssertTrue(wait(5) { link.phase == .running && lamp.rejections == 0 })
    }

    func testStopWhileConnecting() {
        let link = make(FakeLamp(queue, mode: .gcm))
        let done = expectation(description: "stopped")
        queue.sync { link.start(); link.stop { done.fulfill() } }
        wait(for: [done], timeout: 1)
        XCTAssertFalse(wait(0.3) { link.phase != .idle })
    }
}
