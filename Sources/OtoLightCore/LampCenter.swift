import CoreBluetooth
import Foundation
import os

/// 近くのランプを探し、接続をまとめて管理する。
public final class LampCenter: NSObject, CBCentralManagerDelegate {
    public struct Lamp: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let model: LampModel
        public let mac: String
        public var signal: Int
        public var hasKey: Bool
        public var phase: LampLink.Phase
        public var stats: LampLink.Stats
        public var color: LampState.RGB?

        public init(
            id: UUID = UUID(), model: LampModel, mac: String, signal: Int = -50, hasKey: Bool = true,
            phase: LampLink.Phase = .idle, stats: LampLink.Stats = .init(), color: LampState.RGB? = nil
        ) {
            self.id = id
            self.model = model
            self.mac = mac
            self.signal = signal
            self.hasKey = hasKey
            self.phase = phase
            self.stats = stats
            self.color = color
        }
    }

    public enum Availability: Sendable { case starting, ready, off, denied, unsupported }

    /// メインスレッドで呼ばれる。
    public var onUpdate: (([Lamp], Availability) -> Void)?

    private static let log = Logger(subsystem: "app.otolight", category: "scan")
    private static let serviceDataID = CBUUID(string: "FD3D")

    private struct Entry {
        let peripheral: CBPeripheral
        var service: Data?
        var manufacturer: Data?
        var signal: Int
        var advertisement: LampAdvertisement?
    }

    private let queue = DispatchQueue(label: "app.otolight.bluetooth", qos: .userInteractive)
    private let keys: KeyStore
    private var central: CBCentralManager!
    private var entries: [UUID: Entry] = [:]
    private var links: [UUID: LampLink] = [:]
    private var publishScheduled = false
    private var style = LampStyle.level
    private var follower: DispatchSourceTimer?

    public init(keys: KeyStore) {
        self.keys = keys
        super.init()
    }

    /// Bluetoothを使い始める。初回はmacOSが許可を求める。
    public func activate() {
        queue.async {
            guard self.central == nil else { return }
            self.central = CBCentralManager(delegate: self, queue: self.queue)
        }
    }

    public func save(_ key: LampKey, for mac: String) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.keys.save(key, for: mac)
                    // 古いキーを使う接続は作り直す
                    for (id, entry) in self.entries where entry.advertisement?.mac == mac {
                        self.links[id]?.stop()
                        self.links[id] = nil
                    }
                    self.publish()
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
    }

    public func start(_ ids: Set<UUID>) {
        queue.async {
            for id in ids { self.link(for: id)?.start() }
            self.central?.stopScan()  // 連動中は電波を調光だけに使う
        }
    }

    public func stop(_ id: UUID) { queue.async { self.links[id]?.stop() } }

    /// 全ランプを元の明るさに戻して切断する。
    public func stopAll(completion: @escaping @MainActor () -> Void) {
        queue.async {
            let group = DispatchGroup()
            for link in self.links.values {
                group.enter()
                link.stop { group.leave() }
            }
            group.notify(queue: .main) { MainActor.assumeIsolated { completion() } }
            self.scan()
        }
    }

    public func setStyle(_ style: LampStyle) {
        queue.async {
            self.style = style
            for link in self.links.values { link.setStyle(style) }
        }
    }

    public func setBrightness(_ percent: Int, color: LampState.RGB? = nil) {
        queue.async { for link in self.links.values { link.setBrightness(percent, color: color) } }
    }

    /// 何台目か・全部で何台か・光る時刻から、明るさと色を決める。
    public typealias Frame = @Sendable (_ lamp: Int, _ count: Int, _ time: Double) -> (Int, LampState.RGB?)

    /// 命令が届くまでの遅れの分だけ先の時刻で `frame` を求め、早めに送り続ける。nilでやめる。
    public func follow(_ frame: Frame?) {
        queue.async {
            self.follower?.cancel()
            self.follower = nil
            guard let frame else { return }
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: self.queue)
            timer.schedule(deadline: .now(), repeating: 0.005, leeway: .milliseconds(1))
            timer.setEventHandler { [unowned self] in  // self が持つタイマーなので、先に消えることはない
                let now = ProcessInfo.processInfo.systemUptime
                let running = self.runningLinks
                for (i, link) in running.enumerated() {
                    let (percent, color) = frame(i, running.count, now + link.latency)
                    link.setBrightness(percent, color: color)
                }
            }
            timer.resume()
            self.follower = timer
        }
    }

    /// 画面と同じ並び順。
    private var runningLinks: [LampLink] {
        links.filter { $0.value.phase == .running }
            .sorted { a, b in
                guard let x = entries[a.key]?.advertisement, let y = entries[b.key]?.advertisement else { return false }
                return (x.model.rawValue, x.mac) < (y.model.rawValue, y.mac)
            }.map(\.value)
    }

    private func transport(_ peripheral: CBPeripheral) -> PeripheralTransport? {
        links[peripheral.identifier]?.transport as? PeripheralTransport
    }

    private func link(for id: UUID) -> LampLink? {
        if let link = links[id] { return link }
        guard let entry = entries[id], let ad = entry.advertisement, let key = keys.key(for: ad.mac) else { return nil }
        let transport = PeripheralTransport(peripheral: entry.peripheral, central: central)
        let link = LampLink(transport: transport, label: "\(ad.model.rawValue)-\(ad.mac.suffix(4))", key: key, queue: queue)
        transport.link = link
        link.onChange = { [weak self] in self?.publish() }
        link.setStyle(style)
        links[id] = link
        return link
    }

    private func scan() {
        guard central?.state == .poweredOn, !central.isScanning else { return }
        central.scanForPeripherals(withServices: nil)
    }

    private func publish() {
        guard !publishScheduled else { return }
        publishScheduled = true
        queue.asyncAfter(deadline: .now() + 0.1) {
            self.publishScheduled = false
            let lamps = self.entries.compactMap { id, entry -> Lamp? in
                guard let ad = entry.advertisement else { return nil }
                let link = self.links[id]
                return Lamp(
                    id: id, model: ad.model, mac: ad.mac, signal: entry.signal, hasKey: self.keys.key(for: ad.mac) != nil,
                    phase: link?.phase ?? .idle, stats: link?.stats ?? .init(), color: link?.original?.color)
            }.sorted { ($0.model.rawValue, $0.mac) < ($1.model.rawValue, $1.mac) }
            let availability = self.availability
            DispatchQueue.main.async { self.onUpdate?(lamps, availability) }
        }
    }

    private var availability: Availability {
        switch central?.state {
        case .poweredOn: return .ready
        case .poweredOff: return .off
        case .unauthorized: return .denied
        case .unsupported: return .unsupported
        default: return .starting
        }
    }

    // MARK: CBCentralManagerDelegate

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Self.log.info("bluetooth state=\(central.state.rawValue)")
        scan()
        publish()
    }

    public func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber
    ) {
        let service = (advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data])?[Self.serviceDataID]
        let manufacturer = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data).flatMap {
            $0.starts(with: [0x69, 0x09]) ? $0 : nil
        }
        guard service != nil || manufacturer != nil else { return }

        // 機種とMACは別々の電波で届くことがあるので、合わせてから判定する
        var entry = entries[peripheral.identifier] ?? Entry(peripheral: peripheral, signal: rssi.intValue)
        entry.service = service ?? entry.service
        entry.manufacturer = manufacturer ?? entry.manufacturer
        if rssi.intValue < 0 { entry.signal = rssi.intValue }
        let known = entry.advertisement != nil
        if let s = entry.service, let m = entry.manufacturer { entry.advertisement = LampAdvertisement(serviceData: s, manufacturerData: m) ?? entry.advertisement }
        entries[peripheral.identifier] = entry
        if !known, let ad = entry.advertisement {
            Self.log.info("found \(ad.model.rawValue, privacy: .public) rssi=\(entry.signal) on=\(ad.isOn) brightness=\(ad.brightness)")
        }
        if entry.advertisement != nil { publish() }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        transport(peripheral)?.didConnect()
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        transport(peripheral)?.didDisconnect(error)
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        transport(peripheral)?.didDisconnect(error)
    }
}
