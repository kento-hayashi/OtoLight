import Foundation

/// 暗号キーを本人だけが読めるファイル（権限600）に保存する。
/// SwitchBotのメールアドレスとパスワードは保存しない。
public final class KeyStore {
    private let url: URL
    private var keys: [String: LampKey]

    public init(directory: URL) {
        url = directory.appendingPathComponent("keys.json")
        keys = (try? JSONDecoder().decode([String: LampKey].self, from: Data(contentsOf: url))) ?? [:]
    }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OtoLight", isDirectory: true)
    }

    public func key(for mac: String) -> LampKey? { keys[mac] }

    public func save(_ key: LampKey, for mac: String) throws {
        keys[mac] = key
        try write()
    }

    public func remove(_ mac: String) throws {
        keys[mac] = nil
        try write()
    }

    private func write() throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".keys-\(UUID().uuidString)")
        guard fm.createFile(atPath: temporary.path, contents: try JSONEncoder().encode(keys), attributes: [.posixPermissions: 0o600]),
            rename(temporary.path, url.path) == 0
        else {
            try? fm.removeItem(at: temporary)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
