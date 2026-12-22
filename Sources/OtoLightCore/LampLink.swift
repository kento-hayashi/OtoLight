import Foundation
import os

/// ランプへの通信路。実物は `PeripheralTransport`、テストでは擬似ランプ。
protocol LampTransport: AnyObject {
    /// 接続し、応答の受信準備まで済んだら `LampLink.didOpen()` を呼ぶ。
    func open()
    func close()
    func write(_ packet: Data)
}

/// ランプ1台とのBluetooth接続。応答待ちの命令を少数に抑え、送るときは「その時点で最新の明るさ」
/// だけを送るので、通信が遅くても古い命令がたまらず、遅れが積み重ならない。
///
/// すべて `queue` の上で呼ぶこと。
public final class LampLink {
    public enum Phase: Equatable, Sendable {
        case idle, connecting, running
        case badKey
        case failed(String)
    }

    public struct Stats: Equatable, Sendable {
        public var updatesPerSecond = 0.0
        public var roundTrip = 0.0  // 秒
        /// 命令がランプに届くまでの見込み（秒）。まだ測れていなければ nil
        public var latency: Double?
        /// 最後にランプへ送った明るさ（%）
        public var brightness: Int?
        public init() {}
    }

    private static let log = Logger(subsystem: "app.otolight", category: "lamp")

    let transport: LampTransport
    public let label: String
    public private(set) var phase: Phase = .idle { didSet { if phase != oldValue { onChange?() } } }
    public private(set) var stats = Stats()
    public var onChange: (() -> Void)?

    private let queue: DispatchQueue
    private let key: LampKey
    /// ランプへの負荷を抑えるための送信間隔の下限（最大25回/秒）
    private let minimumInterval = 0.04
    private var replyTimeout: Double { phase == .running ? 1.2 : 2 }
    /// CTRでは応答が1つ抜けても通信を続けられるので、これだけ待ったら次へ進む
    private let skipTimeout = 0.4
    private var lastReply = 0.0

    private var cipher: LampCipher?
    /// 開始前の状態。停止したときにここへ戻す。
    public private(set) var original: LampState?
    private var target: Int?
    private var style = LampStyle.level
    private var changedColor = false
    private var latest: (Int, LampState.RGB?)?
    private var targetColor: LampState.RGB?
    private var sentColor: LampState.RGB?
    private var sent: Int?
    private var wanted = false
    private var stopped: (() -> Void)?

    private struct Pending {
        let since: Double
        let handler: (Data, Double) -> Void
    }

    /// 応答待ちの命令。ランプは送った順に応答する。
    private var pending: [Pending] = []
    /// 同時に送ってよい命令の数。往復に約0.1秒かかるので、1つずつだと毎秒10回が限界になる。
    /// 実機では2つで毎秒13〜16回。4つにすると遅れが増え、応答も途切れた。
    private let maxInFlight = 2
    private var lastSend = 0.0
    private var roundTrip = 0.1
    /// 命令を送ってから光るまでの見込み（秒）。往復の半分とみなす。
    var latency: Double { roundTrip / 2 }
    private var generation = 0
    private(set) var retries = 0
    private var rejections = 0
    /// こちらから切断したときの通知を、接続切れと数えないための印
    private var isOpen = false
    private var pumpScheduled = false
    private var windowStart = 0.0
    private var windowCount = 0
    private var windowRoundTrip = 0.0
    private var windowLevels: ClosedRange<Int>?
    private var skipped = 0

    init(transport: LampTransport, label: String, key: LampKey, queue: DispatchQueue) {
        self.transport = transport
        self.label = label
        self.key = key
        self.queue = queue
    }

    // MARK: 操作

    public func start() {
        guard !wanted else { return }
        wanted = true
        retries = 0
        rejections = 0
        connect()
    }

    /// 元の明るさ（消えていたなら消灯）に戻してから切断する。
    public func stop(completion: (() -> Void)? = nil) {
        guard wanted else { completion?(); return }
        wanted = false
        target = nil
        stopped = completion
        if phase == .running, pending.isEmpty { restore() } else if phase != .running { finish() }
        // 応答待ちなら、応答が来てから pump() が restore() を呼ぶ
        let current = generation
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.generation == current, !self.wanted else { return }
            self.finish()
        }
    }

    public func setStyle(_ new: LampStyle) {
        guard new != style else { return }
        style = new
        sent = nil
        pump()
    }

    /// - Parameter color: nilなら元の色のまま
    public func setBrightness(_ percent: Int, color: LampState.RGB? = nil) {
        guard wanted else { return }
        // 短い光を取りこぼさないよう、送信を待つ間に来た一番明るい値を残す
        let isWaiting = target != nil && (target != sent || targetColor != sentColor)
        if !isWaiting || percent >= target ?? 0 { (target, targetColor) = (percent, color) }
        latest = (percent, color)
        pump()
    }

    // MARK: 接続

    private func connect() {
        phase = .connecting
        resetSession()
        Self.log.info("\(self.label, privacy: .public): connecting")
        isOpen = true
        transport.open()
        let current = generation
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.generation == current, self.phase == .connecting else { return }
            self.retry("ランプに接続できません。近くに置き、スマホのSwitchBotアプリを閉じてください。")
        }
    }

    func didOpen() {
        guard wanted else { transport.close(); return }
        guard let request = LampCipher.handshakeRequest(keyID: key.keyID) else { fail(.badKey); return }
        transmit(request) { [weak self] response, _ in self?.beginSession(response) }
    }

    func didReceive(_ data: Data) {
        lastReply = Self.now
        guard !pending.isEmpty else { return }
        // つなぎ直した直後に、前の接続の応答が遅れて届くことがある。キー違いと間違えず、本物を待つ
        if cipher == nil, data.first == 1, data.count != LampCipher.handshakeLength {
            Self.log.info("\(self.label, privacy: .public): ignored stale reply length=\(data.count)")
            return
        }
        let first = pending.removeFirst()
        first.handler(data, Self.now - first.since)
    }

    func didClose(_ reason: String) {
        guard wanted, isOpen else { return }
        retry(reason)
    }

    private func retry(_ reason: String) {
        guard wanted else { return }
        Self.log.error("\(self.label, privacy: .public): \(reason, privacy: .public) retry=\(self.retries)")
        resetSession()
        isOpen = false
        transport.close()
        guard retries < 5 else { fail(.failed(reason)); return }
        retries += 1
        phase = .connecting
        let current = generation
        queue.asyncAfter(deadline: .now() + (retries == 1 ? 0.1 : Double(retries))) { [weak self] in
            guard let self, self.wanted, self.generation == current else { return }
            self.connect()
        }
    }

    /// 正しいキーでも、通信が乱れると一度だけ断られることがある（実機で確認）。
    /// 前に成功していればつなぎ直し、初めてなら2回続けて断られたときだけキー違いとみなす。
    private func reject() {
        rejections += 1
        if original != nil || rejections < 2 { retry("ランプに断られました") } else { fail(.badKey) }
    }

    private func fail(_ phase: Phase) {
        Self.log.error("\(self.label, privacy: .public): gave up: \(String(describing: phase), privacy: .public)")
        wanted = false
        resetSession()
        transport.close()
        self.phase = phase
    }

    private func finish() {
        resetSession()
        original = nil
        changedColor = false
        transport.close()
        phase = .idle
        let done = stopped
        stopped = nil
        done?()
    }

    private func resetSession() {
        generation += 1
        cipher = nil
        pending = []
        sent = nil
        pumpScheduled = false
        stats = Stats()
        windowCount = 0
        windowRoundTrip = 0
    }

    // MARK: 通信

    private func beginSession(_ response: Data) {
        do {
            cipher = try LampCipher(key: key, handshakeResponse: response)
        } catch {
            Self.log.error("\(self.label, privacy: .public): handshake status=\(response.first ?? 0) length=\(response.count)")
            reject()
            return
        }
        request(LampCommand.readState) { [weak self] reply, _ in
            guard let self else { return }
            guard let state = LampState(response: reply) else {
                Self.log.error("\(self.label, privacy: .public): state status=\(reply.first ?? 0) length=\(reply.count)")
                self.reject()
                return
            }
            // 再接続のときは、最初に覚えた「元の明るさ」を上書きしない
            if self.original == nil { self.original = state }
            Self.log.info("\(self.label, privacy: .public): ready on=\(state.isOn) brightness=\(state.brightness) mode=\(self.cipher?.mode.rawValue ?? 9)")
            if state.isOn { self.run() } else { self.request(LampCommand.turnOn) { _, _ in self.run() } }
        }
    }

    private func run() {
        retries = 0
        rejections = 0
        phase = .running
        pump()
    }

    private func pump() {
        guard phase == .running, !pumpScheduled else { return }
        guard wanted else {
            if pending.isEmpty { restore() }
            return
        }
        // GCMは応答のたびに暗号の番号が進むので、1つずつしか送れない
        let limit = cipher?.mode == .ctr ? maxInFlight : 1
        guard pending.count < limit, let target, target != sent || targetColor != sentColor else { return }
        // 同じ瞬間の値を続けて送っても意味がないので、往復時間の中で均等に散らす
        let wait = lastSend + max(minimumInterval, limit > 1 ? roundTrip / Double(limit) * 0.9 : 0) - Self.now
        if wait > 0 {
            pumpScheduled = true
            let current = generation
            queue.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, self.generation == current else { return }
                self.pumpScheduled = false
                self.pump()
            }
            return
        }
        sent = target
        sentColor = targetColor
        stats.brightness = target
        onChange?()
        windowLevels = min(windowLevels?.lowerBound ?? target, target)...max(windowLevels?.upperBound ?? target, target)
        if let latest { (self.target, targetColor) = latest }
        if Self.now - lastSend > 1 { (windowCount, windowRoundTrip) = (0, 0) }  // 無音の間は平均に含めない
        if windowCount == 0 { windowStart = Self.now }
        if style != .level || sentColor != nil { changedColor = true }
        // 送り方を戻したときは、暗くした色も元に戻す
        let used: LampStyle = style == .level && changedColor ? .levelAndColor : style
        request(LampCommand.light(target, style: used, state: original, color: sentColor)) { [weak self] reply, roundTrip in
            guard let self else { return }
            if reply.first != 1 {
                self.sent = nil
                Self.log.error("\(self.label, privacy: .public): brightness status=\(reply.first ?? 0)")
            }
            self.record(roundTrip)
            self.pump()
        }
        pump()
    }

    private func restore() {
        guard phase == .running, let original else { finish(); return }
        phase = .idle
        let command = LampCommand.light(max(1, original.brightness), style: changedColor ? .levelAndColor : .level, state: original)
        request(command) { [weak self] _, _ in
            guard let self else { return }
            guard !original.isOn else { self.finish(); return }
            self.request(LampCommand.turnOff) { _, _ in self.finish() }
        }
    }

    private func request(_ command: Data, _ handler: @escaping (Data, Double) -> Void) {
        do {
            guard let packet = try cipher?.seal(command) else { return }
            transmit(packet) { [weak self] response, roundTrip in
                guard let self else { return }
                do {
                    guard let plain = try self.cipher?.open(response) else { return }
                    handler(plain, roundTrip)
                } catch { self.retry("応答を復号できません") }
            }
        } catch { retry("命令を暗号化できません") }
    }

    private func transmit(_ packet: Data, _ handler: @escaping (Data, Double) -> Void) {
        let since = Self.now
        lastSend = since
        pending.append(Pending(since: since, handler: handler))
        transport.write(packet)
        let current = generation
        queue.asyncAfter(deadline: .now() + skipTimeout) { [weak self] in
            guard let self, self.generation == current, self.phase == .running, self.cipher?.mode == .ctr,
                let first = self.pending.first, first.since <= since
            else { return }
            self.pending.removeAll { $0.since <= since }
            self.skipped += 1
            self.sent = nil  // 届いていないかもしれないので、同じ明るさでも送り直す
            self.pump()
        }
        queue.asyncAfter(deadline: .now() + replyTimeout) { [weak self] in
            guard let self, self.generation == current, self.lastReply < since else { return }
            if self.wanted { self.retry("ランプから応答がありません") } else { self.finish() }
        }
    }

    private func record(_ trip: Double) {
        roundTrip += (trip - roundTrip) * 0.1
        windowCount += 1
        windowRoundTrip += trip
        let elapsed = Self.now - windowStart
        guard elapsed >= 1 else { return }
        stats.updatesPerSecond = Double(windowCount) / elapsed
        stats.roundTrip = windowRoundTrip / Double(windowCount)
        stats.latency = latency
        Self.log.info("\(self.label, privacy: .public): \(self.stats.updatesPerSecond, format: .fixed(precision: 1)) updates/s, \(self.stats.roundTrip * 1000, format: .fixed(precision: 0)) ms, brightness \(self.windowLevels?.lowerBound ?? 0)-\(self.windowLevels?.upperBound ?? 0)%, skipped \(self.skipped)")
        windowLevels = nil
        skipped = 0
        windowCount = 0
        windowRoundTrip = 0
        onChange?()
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }
}
