import CommonCrypto
import CryptoKit
import Foundation

/// Bluetooth通信用の暗号キー（ランプごとに1つ）。
public struct LampKey: Codable, Equatable, Sendable {
    public let keyID: String  // 16進2桁
    public let key: String  // 16進32桁

    public init?(keyID: String, key: String) {
        guard Data(hex: keyID)?.count == 1, Data(hex: key)?.count == 16 else { return nil }
        self.keyID = keyID
        self.key = key
    }
}

/// SwitchBotの暗号化Bluetooth通信。接続のたびにランプからIVを受け取って使う。
/// 手順は pySwitchbot (MIT License) の SwitchbotEncryptedDevice を参考にした。
public struct LampCipher {
    public enum Mode: UInt8 { case ctr = 0, gcm = 1 }
    public enum Failure: Error { case badHandshake, badKey, cryptoError }

    private let keyID: UInt8
    private let key: Data
    public let mode: Mode
    public private(set) var iv: Data

    static let handshakeLength = 20

    /// IVを要求するパケット（これ自体は暗号化しない）。
    public static func handshakeRequest(keyID: String) -> Data? {
        guard let id = Data(hex: keyID), id.count == 1 else { return nil }
        return Data([0x57, 0x00, 0x00, 0x00, 0x0F, 0x21, 0x03]) + id
    }

    public init(key lampKey: LampKey, handshakeResponse: Data) throws {
        let r = [UInt8](handshakeResponse)
        guard r.count == Self.handshakeLength, r[0] == 1, let mode = Mode(rawValue: r[2]) else { throw Failure.badHandshake }
        try self.init(key: lampKey, mode: mode, iv: Data(mode == .gcm ? r[4..<16] : r[4..<20]))
    }

    init(key lampKey: LampKey, mode: Mode, iv: Data) throws {
        guard let id = Data(hex: lampKey.keyID)?.first, let key = Data(hex: lampKey.key) else { throw Failure.badKey }
        self.keyID = id
        self.key = key
        self.mode = mode
        self.iv = iv
    }

    /// `57 ...` 形式のコマンドを暗号化したパケットにする。
    public func seal(_ command: Data) throws -> Data {
        let body = command.dropFirst()
        let header: Data
        let ciphertext: Data
        switch mode {
        case .gcm:
            let box = try AES.GCM.seal(body, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(data: iv))
            header = box.tag.prefix(2)
            ciphertext = box.ciphertext
        case .ctr:
            header = iv.prefix(2)
            ciphertext = try Self.ctr(key: key, counter: iv, Data(body))
        }
        return Data(command.prefix(1)) + Data([keyID]) + header + ciphertext
    }

    /// 応答を復号して「状態1バイト + 本文」にする。GCMでは次のコマンド用にIVを進める。
    public mutating func open(_ response: Data) throws -> Data {
        let status = Data(response.prefix(1))
        let body = Data(response.dropFirst(4))
        switch mode {
        case .ctr:
            return try status + (body.isEmpty ? Data() : Self.ctr(key: key, counter: iv, body))
        case .gcm:
            // ランプは認証タグを2バイトしか返さないので検証はできない。GCMの本文は
            // カウンタ2から始まるCTRなので、それで復号する。
            let plain = try body.isEmpty ? Data() : Self.ctr(key: key, counter: iv + Data([0, 0, 0, 2]), body)
            advanceIV()
            return status + plain
        }
    }

    private mutating func advanceIV() {
        var bytes = [UInt8](iv)
        for i in bytes.indices.reversed() {
            bytes[i] &+= 1
            if bytes[i] != 0 { break }
        }
        iv = Data(bytes)
    }

    static func ctr(key: Data, counter: Data, _ input: Data) throws -> Data {
        var cryptor: CCCryptorRef?
        let created = key.withUnsafeBytes { k in
            counter.withUnsafeBytes { c in
                CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding), c.baseAddress, k.baseAddress, key.count,
                    nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
            }
        }
        guard created == kCCSuccess, let cryptor else { throw Failure.cryptoError }
        defer { CCCryptorRelease(cryptor) }
        var output = [UInt8](repeating: 0, count: input.count)
        var moved = 0
        let status = input.withUnsafeBytes {
            CCCryptorUpdate(cryptor, $0.baseAddress, input.count, &output, output.count, &moved)
        }
        guard status == kCCSuccess, moved == input.count else { throw Failure.cryptoError }
        return Data(output)
    }
}

extension Data {
    public init?(hex: String) {
        let chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let b = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
            bytes.append(b)
        }
        self.init(bytes)
    }

    public var hex: String { map { String(format: "%02x", $0) }.joined() }
}
