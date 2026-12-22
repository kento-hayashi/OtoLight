import CoreBluetooth
import Foundation
import os

/// 実物のランプとのBluetooth通信路。
final class PeripheralTransport: NSObject, LampTransport, CBPeripheralDelegate {
    private static let service = CBUUID(string: "CBA20D00-224D-11E6-9FB8-0002A5D5C51B")
    private static let writeID = CBUUID(string: "CBA20002-224D-11E6-9FB8-0002A5D5C51B")
    private static let notifyID = CBUUID(string: "CBA20003-224D-11E6-9FB8-0002A5D5C51B")

    private static let log = Logger(subsystem: "app.otolight", category: "radio")

    weak var link: LampLink?
    private let peripheral: CBPeripheral
    private let central: CBCentralManager
    private var writer: CBCharacteristic?

    init(peripheral: CBPeripheral, central: CBCentralManager) {
        self.peripheral = peripheral
        self.central = central
        super.init()
        peripheral.delegate = self
    }

    func open() { central.connect(peripheral) }

    func close() {
        writer = nil
        central.cancelPeripheralConnection(peripheral)
    }

    func write(_ packet: Data) {
        guard let writer else { return }
        if !peripheral.canSendWriteWithoutResponse { Self.log.info("Macの送信待ちがいっぱい") }
        peripheral.writeValue(packet, for: writer, type: writer.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse)
    }

    func didConnect() { peripheral.discoverServices([Self.service]) }

    func didDisconnect(_ error: Error?) {
        writer = nil
        link?.didClose("接続が切れました（\(error?.localizedDescription ?? "理由不明")）")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else { return unusable() }
        peripheral.discoverCharacteristics([Self.writeID, Self.notifyID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let found = service.characteristics ?? []
        guard let write = found.first(where: { $0.uuid == Self.writeID }), let notify = found.first(where: { $0.uuid == Self.notifyID })
        else { return unusable() }
        writer = write
        peripheral.setNotifyValue(true, for: notify)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.isNotifying else { return unusable() }
        link?.didOpen()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.notifyID, let value = characteristic.value else { return }
        link?.didReceive(value)
    }

    private func unusable() { link?.didClose("ランプの制御機能を使えません") }
}
