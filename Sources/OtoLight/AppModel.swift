import AppKit
import OtoLightCore
import SwiftUI
import os

/// 音声スレッドと画面の間で値を受け渡す。
private final class Pipeline: @unchecked Sendable {
    private let lock = NSLock()
    private var analyzer = LevelAnalyzer()
    private var range: ClosedRange<Double> = 0.05...1
    private var coloring = Coloring.keep
    private var lastCallback = ProcessInfo.processInfo.systemUptime
    /// 前に画面へ渡してからの、元の値の一番大きいところと小さいところ
    private var span: ClosedRange<Double>?
    /// クラブモードのときだけ入る
    private var club: ClubPattern?
    /// 手で合わせた小節の頭までの拍数
    private var barShift = 0.0
    private var heard = false
    private var output: (Int, LampState.RGB?) = (0, nil)
    private var detector = SectionDetector()
    private var tempo: Double?

    func configure(_ settings: LevelSettings, range: ClosedRange<Double>, coloring: Coloring, club: ClubPattern?) {
        lock.withLock {
            self.club = club
            self.coloring = coloring
            if settings.method != analyzer.settings.method { span = nil }
            analyzer.settings = settings
            self.range = range
        }
    }

    /// `lock` の中で呼ぶ。
    private var color: LampState.RGB? {
        switch coloring {
        case .keep: return nil
        // 細かい揺れで色がちらつかないよう、段階を粗くする
        case .pitch: return .init(hue: (analyzer.pitchHue * 48).rounded() / 48)
        case .hit: return .init(hue: analyzer.hitHue)
        }
    }

    var currentColor: LampState.RGB? { lock.withLock { color } }

    func reset() {
        lock.withLock {
            let settings = analyzer.settings
            analyzer = LevelAnalyzer()
            analyzer.settings = settings
            heard = false
            detector = SectionDetector()
            lastCallback = ProcessInfo.processInfo.systemUptime
        }
    }

    /// 今の拍を1拍目にする。
    func markBar(_ beat: Beat, at time: Double) { lock.withLock { barShift = -beat.position(at: time).rounded() } }

    func shifted(_ beat: Beat, at time: Double) -> Double { lock.withLock { beat.position(at: time) + barShift } }

    /// 拍が届いていなければ、音に合わせた値を返す。
    func clubFrame(_ beat: Beat?, lamp: Int, of count: Int, at time: Double) -> (Int, LampState.RGB?) {
        lock.withLock {
            tempo = beat?.tempo
            guard let beat, let club else { return output }
            // 曲を止めてもLinkの拍は進み続けるので、音が消えたら光も止める
            let idle = max(analyzer.silence, ProcessInfo.processInfo.systemUptime - lastCallback)
            let time = time + club.advance
            let light = club.light(
                position: beat.position(at: time) + barShift, tempo: beat.tempo, lamp: lamp, of: count,
                section: detector.section, elapsed: max(0, (time - detector.since) * beat.tempo / 60))
            let level = heard && idle > 1 ? 0 : light.level
            return (Int((100 * (range.lowerBound + (range.upperBound - range.lowerBound) * level)).rounded()), light.color)
        }
    }

    /// - Returns: ランプへ送る値。クラブモードでは別に送るので nil
    func process(_ samples: [Float], _ rate: Double) -> (Int, LampState.RGB?)? {
        lock.withLock {
            lastCallback = ProcessInfo.processInfo.systemUptime
            let level = analyzer.process(samples, sampleRate: rate)
            let raw = analyzer.raw
            span = min(span?.lowerBound ?? raw, raw)...max(span?.upperBound ?? raw, raw)
            if analyzer.silence == 0 { heard = true }
            if club != nil {
                // 曲を止めて次をかけたときに、ドロップと間違えない
                if analyzer.silence > 1 { detector = SectionDetector() }
                detector.process(bands: analyzer.bandLevels, duration: Double(samples.count) / rate, at: lastCallback, tempo: tempo)
            }
            output = (Int((100 * (range.lowerBound + (range.upperBound - range.lowerBound) * level)).rounded()), color)
            return club == nil ? output : nil
        }
    }

    var section: SongSection { lock.withLock { detector.section } }

    func takeReading() -> Reading {
        lock.withLock {
            defer { span = nil }
            let span = span ?? analyzer.raw...analyzer.raw
            var range = analyzer.range
            // 自動の上限は毎回少しずつ戻るので、同じ区間の最大とそろえて表示する
            if analyzer.settings.window == nil { range = range.lowerBound...max(range.upperBound, span.upperBound) }
            return Reading(
                bands: analyzer.bandLevels, span: span, range: range,
                brightness: range.lowerBound + (range.upperBound - range.lowerBound) * analyzer.level)
        }
    }

    var snapshot: (brightness: Double, silence: Double, stalled: Double) {
        lock.withLock {
            (range.lowerBound + (range.upperBound - range.lowerBound) * analyzer.level, analyzer.silence,
             ProcessInfo.processInfo.systemUptime - lastCallback)
        }
    }
}

/// 図を光らせる値。頻繁に変わるので、ほかの画面を描き直さないよう分けてある。
@MainActor final class Glow: ObservableObject {
    @Published var brightness = 0.0
    @Published var color: LampState.RGB?
    struct Shine: Equatable {
        var brightness: Double
        var color: LampState.RGB?
    }
    /// 拍に合わせているときの、ランプごとの光
    @Published var each: [UUID: Shine] = [:]
}

/// DJソフトから届いている拍。
@MainActor final class BeatMeter: ObservableObject {
    @Published var tempo: Double?
    /// 小節の中の何拍目か（0〜3）
    @Published var count = 0
    @Published var section = SongSection.groove
}

@MainActor final class Meter: ObservableObject {
    @Published private(set) var reading = Reading()
    /// 直近3秒の、元の値と明るさの幅
    @Published private(set) var recent: ClosedRange<Double>?
    @Published private(set) var recentBrightness: ClosedRange<Double>?
    private var history: [Reading] = []

    func add(_ reading: Reading) {
        history = history.suffix(44) + [reading]
        self.reading = reading
        recent = history.map(\.span.lowerBound).min()!...history.map(\.span.upperBound).max()!
        recentBrightness = history.map(\.brightness).min()!...history.map(\.brightness).max()!
    }

    func clear() {
        history = []
        reading = Reading()
        recent = nil
        recentBrightness = nil
    }
}

enum Coloring: String, Codable, CaseIterable {
    case keep  // 元の色のまま
    case pitch  // 跳ねた音の高さ
    case hit  // 音が跳ねるたびに切り替え
}

struct Preferences: Codable, Equatable {
    /// 周波数帯ごとのゲイン（dB）
    var gains = Band.all.gains
    var isClub = false
    var club = ClubPattern()
    /// 音を取り込む機器。nilならMacの全部の音
    var source: AudioOutput?
    /// 命令が届いてから光るまでの遅れ（秒）。目で合わせた値をランプ（MAC）ごとに覚える
    var delays: [String: Double] = [:]
    var method = LevelMethod.change
    var coloring = Coloring.keep
    /// 光らせる範囲を手で決める
    var isManual = false
    /// 手動のときに、明るさ0%と100%にする元の値（dB）
    var quietest = -40.0
    var loudest = -10.0
    var smallestChange = 1.0
    var largestChange = 6.0
    var darkest = 0.05
    var brightest = 1.0
    var sensitivity = 0.3
    var release = 0.18
    /// 連動から外したランプ（MAC）
    var excluded: Set<String> = []
}

extension Preferences {
    /// 前の版の設定に項目が足りなくても、残りを引き継ぐ。
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) { value = (try? c.decode(T.self, forKey: key)) ?? value }
        read(.gains, &gains)
        if gains.count != Bands.centers.count { gains = Band.all.gains }
        read(.isClub, &isClub)
        read(.club, &club)
        read(.delays, &delays)
        source = try? c.decode(AudioOutput.self, forKey: .source)
        read(.method, &method)
        read(.isManual, &isManual)
        // 0.4.0までの「曲の強弱」と「固定」
        if let old = try? c.decode(String.self, forKey: .method), ["song", "fixed"].contains(old) {
            method = .volume
            isManual = old == "fixed"
        }
        read(.smallestChange, &smallestChange)
        read(.largestChange, &largestChange)
        read(.coloring, &coloring)
        read(.quietest, &quietest)
        read(.loudest, &loudest)
        read(.darkest, &darkest)
        read(.brightest, &brightest)
        read(.sensitivity, &sensitivity)
        read(.release, &release)
        read(.excluded, &excluded)
    }

    /// 手動のときに切り出す範囲。
    var window: ClosedRange<Double> {
        get {
            let (low, high) = method == .change ? (smallestChange, largestChange) : (quietest, loudest)
            return low...max(low + 0.5, high)
        }
        set {
            if method == .change {
                (smallestChange, largestChange) = (newValue.lowerBound, newValue.upperBound)
            } else {
                (quietest, loudest) = (newValue.lowerBound, newValue.upperBound)
            }
        }
    }
}

/// 調整パネルに出す生の数値。
struct Reading: Equatable {
    var bands = [Double](repeating: -120, count: Bands.centers.count)
    /// 明るさに直す前の値（dB）。前の表示からの最小と最大。
    var span = -120.0 ... -120.0
    var range = -45.0 ... -45.0
    var brightness = 0.0
}

enum Drive { case sound, club, test }

/// 遅れを目で合わせるときの、画面とランプに共通の点滅。1秒に1回光る。
enum Metronome {
    static let lit = 0.15

    /// 一番近い「光る瞬間」からの秒数（-0.5〜0.5）
    static func offset(at time: Double) -> Double { time - time.rounded() }

    static func isLit(at time: Double) -> Bool { (0..<lit).contains(offset(at: time)) }
}

/// 音を使わず、決まった動きでランプの反応を確かめる。
struct LampTest: Equatable {
    var isOn = false
    var blinks = true
    var level = 0.5
    var hertz = 1.0

    func brightness(at time: Double, dark: Double, bright: Double) -> Double {
        guard blinks else { return level }
        return (time * hertz).truncatingRemainder(dividingBy: 1) < 0.5 ? bright : dark
    }
}

@MainActor final class AppModel: ObservableObject {
    typealias Lamp = LampCenter.Lamp

    @Published private(set) var lamps: [Lamp] = []
    @Published private(set) var bluetooth = LampCenter.Availability.starting
    @Published private(set) var isRunning = false
    @Published private(set) var isStopping = false
    @Published private(set) var isSilent = false
    @Published private(set) var audioError: String?
    @Published var preferences: Preferences {
        didSet {
            if preferences.method != oldValue.method { meter.clear() }  // 単位の違う値を混ぜない
            if preferences != oldValue { apply(save: true) }
            if preferences.isClub != oldValue.isClub || preferences.source != oldValue.source { switchSource() }
        }
    }
    @Published var test = LampTest() {
        didSet {
            if test.isOn != oldValue.isOn { apply(save: false); switchSource() }
            if test.hertz != oldValue.hertz || test.blinks != oldValue.blinks { testStart = ProcessInfo.processInfo.systemUptime }
        }
    }
    @Published var style: LampStyle {
        didSet {
            UserDefaults.standard.set(style.rawValue, forKey: "style")
            apply(save: false)
        }
    }
    @Published private(set) var outputs: [AudioOutput] = []
    /// 遅れを合わせているランプ（MAC）
    @Published private(set) var calibrating: String?
    private var startedToCalibrate = false
    /// 見た目の確認用。本物の音やDJソフトにつながない
    private var isPreview = false
    private var testStart = 0.0
    let glow = Glow()
    let meter = Meter()
    let beats = BeatMeter()
    private let beatLink = BeatLink()
    private var ticks = 0

    private let center: LampCenter
    private let audio = SystemAudio()
    private let pipeline = Pipeline()
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var whenStopped: [@MainActor () -> Void] = []

    init(directory: URL = KeyStore.defaultDirectory) {
        center = LampCenter(keys: KeyStore(directory: directory))
        preferences =
            UserDefaults.standard.data(forKey: "preferences").flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) }
            ?? Preferences()
        style = UserDefaults.standard.string(forKey: "style").flatMap(LampStyle.init) ?? .levelAndColor
        apply(save: false)
        outputs = AudioOutput.all()
        AudioOutput.onChange { [weak self] in MainActor.assumeIsolated { self?.outputs = AudioOutput.all() } }
        center.onUpdate = { [weak self] lamps, bluetooth in
            MainActor.assumeIsolated { self?.receive(lamps, bluetooth) }
        }
    }

    /// 見た目の確認用に、決まった状態で作る。
    convenience init(previewLamps: [Lamp], bluetooth: LampCenter.Availability = .ready, running: Bool = false, silent: Bool = false, brightness: Double = 0) {
        self.init(directory: FileManager.default.temporaryDirectory.appendingPathComponent("OtoLightPreview"))
        isPreview = true
        preferences = Preferences()
        lamps = previewLamps
        self.bluetooth = bluetooth
        isRunning = running
        isSilent = silent
        glow.brightness = brightness
    }

    /// `defaults write <アプリのID> preview idle`（または running）で、本物のランプや音に触れずに画面だけ動かせる。
    static func make() -> AppModel {
        guard let preview = UserDefaults.standard.string(forKey: "preview") else { return AppModel() }
        let lamp = Lamp(model: .floorLamp, mac: "A1B2C3D4E5F6", phase: preview == "running" ? .running : .idle)
        return AppModel(previewLamps: [lamp], running: preview == "running", brightness: 0.8)
    }

    func activate() {
        if !isPreview { center.activate() }
    }

    // MARK: ランプ

    var lampsNeedingKey: [Lamp] { lamps.filter { !$0.hasKey || $0.phase == .badKey } }
    private var usable: [Lamp] { lamps.filter { $0.hasKey && isIncluded($0) } }
    var canStart: Bool { bluetooth == .ready && !usable.isEmpty && !isStopping }

    func isIncluded(_ lamp: Lamp) -> Bool { !preferences.excluded.contains(lamp.mac) }

    func toggle(_ lamp: Lamp) {
        if isIncluded(lamp) {
            preferences.excluded.insert(lamp.mac)
            if isRunning { center.stop(lamp.id) }
            if isRunning, usable.isEmpty { stop() }
        } else {
            preferences.excluded.remove(lamp.mac)
            if isRunning, lamp.hasKey { center.start([lamp.id]) }
        }
    }

    private func receive(_ lamps: [Lamp], _ bluetooth: LampCenter.Availability) {
        if self.lamps != lamps { self.lamps = lamps }
        if self.bluetooth != bluetooth { self.bluetooth = bluetooth }
        if isRunning, bluetooth != .ready { stop() }
    }

    /// パスワードはキーの取得だけに使い、保存しない。
    func fetchKeys(email: String, password: String) async throws {
        let account = try await SwitchBotAccount(email: email, password: password)
        var failure: Error?
        for lamp in lampsNeedingKey {
            do { try await center.save(account.key(for: lamp.mac), for: lamp.mac) } catch { failure = error }
        }
        if let failure { throw failure }
    }

    // MARK: 連動

    var drive: Drive {
        get { test.isOn ? .test : preferences.isClub ? .club : .sound }
        set {
            // 途中の状態に切り替わらないよう、テストを抜けるのは最後にする
            if newValue != .test { preferences.isClub = newValue == .club }
            test.isOn = newValue == .test
        }
    }

    /// 選んだランプだけを点滅させ、遅れを合わせられるようにする。nilで終わる。
    func calibrate(_ mac: String?) {
        guard mac != calibrating else { return }
        let wasRunning = isRunning
        calibrating = mac
        if mac == nil {
            if startedToCalibrate { stop() } else { switchSource() }
            startedToCalibrate = false
        } else if wasRunning {
            switchSource()
        } else {
            startedToCalibrate = true
            start()
        }
    }

    var calibratable: [Lamp] { usable }

    func adjustDelay(_ mac: String, by seconds: Double) {
        preferences.delays[mac] = min(0.6, max(-0.3, (preferences.delays[mac] ?? 0) + seconds))
    }

    func markBar() {
        if let beat = beatLink.beat { pipeline.markBar(beat, at: ProcessInfo.processInfo.systemUptime) }
    }

    func start() {
        guard canStart, !isRunning else { return }
        audioError = nil
        isSilent = false
        guard startSource() else { return }
        isRunning = true
        center.start(Set(usable.map(\.id)))
        // 背面にいても音への反応が遅れないようにする
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "音に合わせて調光中")
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)  // スライダーを動かしている間も止めない
        self.timer = timer
    }

    /// 連動したまま、動かし方や音の機器を切り替える。
    private func switchSource() {
        guard isRunning, !isPreview else { return }
        audioError = nil
        stopSource()
        if !startSource() { stop() }
    }

    private func startSource() -> Bool {
        pipeline.reset()
        testStart = ProcessInfo.processInfo.systemUptime
        if let calibrating {
            center.follow { spot, time in
                (spot.mac == calibrating && Metronome.isLit(at: time) ? 100 : 1, .init(hue: 0, white: 1))
            }
            return true
        }
        if drive == .club {
            beatLink.start()
            center.follow { [pipeline, beatLink] spot, time in
                pipeline.clubFrame(beatLink.beat, lamp: spot.index, of: spot.count, at: time)
            }
        }
        if drive != .test {
            do { try startAudio() } catch {
                audioError = error.localizedDescription
                return drive == .club  // 拍が届けば、音がなくても光らせられる
            }
        }
        return true
    }

    private func stopSource() {
        audio.stop()
        center.follow(nil)
        beatLink.stop()
        isSilent = false
        glow.brightness = 0
        glow.color = nil
        glow.each = [:]
        beats.tempo = nil
    }

    private func startAudio() throws {
        try audio.start(preferences.source) { [pipeline, center] samples, rate in
            guard let (brightness, color) = pipeline.process(samples, rate) else { return }
            center.setBrightness(brightness, color: color)
        }
    }

    func stop(completion: (@MainActor () -> Void)? = nil) {
        if let completion { whenStopped.append(completion) }
        guard isRunning else {
            if !isStopping { finishStopping() }
            return
        }
        isRunning = false
        isStopping = true
        calibrating = nil
        startedToCalibrate = false
        timer?.invalidate()
        timer = nil
        stopSource()
        glow.brightness = 0
        glow.color = nil
        meter.clear()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        center.stopAll { [weak self] in self?.finishStopping() }
    }

    private func finishStopping() {
        isStopping = false
        let handlers = whenStopped
        whenStopped = []
        handlers.forEach { $0() }
    }

    private func tick() {
        guard calibrating == nil else { return }
        if test.isOn {
            let time = ProcessInfo.processInfo.systemUptime - testStart
            let value = test.brightness(at: time, dark: preferences.darkest, bright: preferences.brightest)
            let color: LampState.RGB? = preferences.coloring == .keep ? nil
                : .init(hue: (test.blinks ? (time * test.hertz).rounded(.down) * 0.382 : 0).truncatingRemainder(dividingBy: 1))
            center.setBrightness(Int((value * 100).rounded()), color: color)
            if glow.color != color { glow.color = color }
            if glow.brightness != value { glow.brightness = value }
            return
        }
        let now = pipeline.snapshot
        let beat = drive == .club ? beatLink.beat : nil
        showBeat(beat)
        if beat == nil, NSApp.occlusionState.contains(.visible) {
            glow.brightness = now.brightness
            let color = pipeline.currentColor
            if glow.color != color { glow.color = color }
        }
        ticks += 1
        // 数字が読めるよう、毎秒15回に抑える
        if ticks % 4 == 0, NSApp.occlusionState.contains(.visible) { meter.add(pipeline.takeReading()) }
        let silent = now.silence > 5 && beat == nil
        if silent != isSilent { isSilent = silent }
        // 出力先の切り替えなどで音が届かなくなったら、取り込みをやり直す
        if now.stalled > 3, audioError == nil {
            pipeline.reset()
            do { try startAudio() } catch {
                audioError = error.localizedDescription
                if drive != .club { stop() }
            }
        }
    }

    private func showBeat(_ beat: Beat?) {
        let tempo = beat.map { ($0.tempo * 10).rounded() / 10 }
        if beats.tempo != tempo { beats.tempo = tempo }
        guard let beat else {
            if !glow.each.isEmpty { glow.each = [:] }
            return
        }
        guard NSApp.occlusionState.contains(.visible) else { return }
        let time = ProcessInfo.processInfo.systemUptime
        let position = Int(pipeline.shifted(beat, at: time).rounded(.down))
        let count = ((position % 4) + 4) % 4
        if beats.count != count { beats.count = count }
        if beats.section != pipeline.section { beats.section = pipeline.section }
        let running = lamps.filter { $0.phase == .running }
        var each: [UUID: Glow.Shine] = [:]
        for (i, lamp) in running.enumerated() {
            let (percent, color) = pipeline.clubFrame(beat, lamp: i, of: running.count, at: time)
            each[lamp.id] = .init(brightness: Double(percent) / 100, color: color)
        }
        if glow.each != each { glow.each = each }
    }

    private func apply(save: Bool) {
        // なだらかに変わる「明るさ」だけの命令では、拍がぼやける
        center.setDelays(preferences.delays)
        center.setStyle(drive == .club ? .levelAndColor : style)
        var settings = LevelSettings()
        settings.gains = preferences.gains
        settings.method = preferences.method
        settings.window = preferences.isManual ? preferences.window : nil
        settings.sensitivity = preferences.sensitivity
        settings.release = preferences.release
        pipeline.configure(settings, range: preferences.darkest...max(preferences.darkest, preferences.brightest), coloring: preferences.coloring,
            club: drive == .club ? preferences.club : nil)
        if save, let data = try? JSONEncoder().encode(preferences) { UserDefaults.standard.set(data, forKey: "preferences") }
    }
}
