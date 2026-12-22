import Foundation

/// SwitchBotアカウントから、ランプのBluetooth用暗号キーを取得する。
/// SwitchBotアプリと同じサーバーを使うが、公開された仕様ではない。
public struct SwitchBotAccount {
    public enum Failure: LocalizedError, Equatable {
        case login(String)
        case notOwner
        case server(String)
        case network(String)

        public var errorDescription: String? {
            switch self {
            case .login(let detail):
                return "ログインできませんでした。メールアドレスとパスワードを確認してください。2段階認証がオンだと取得できないので、取得の間だけオフにしてください。（\(detail)）"
            case .notOwner:
                return "このアカウントではキーを取得できません。ランプを登録した本人のアカウントが必要です。"
            case .server(let detail): return "SwitchBotのサーバーがエラーを返しました。（\(detail)）"
            case .network(let detail): return "SwitchBotのサーバーに接続できませんでした。（\(detail)）"
            }
        }
    }

    private static let clientID = "5nnwmhmsa9xxskm14hd85lm9bm"
    private let session: URLSession
    private var token = ""
    private var region = "us"

    /// ログインする。パスワードはこの呼び出しの間だけ使い、保存しない。
    public init(email: String, password: String, session: URLSession? = nil) async throws {
        // ephemeral: 通信内容をディスクに残さない
        self.session = session ?? URLSession(configuration: .ephemeral)
        let login: [String: Any]
        do {
            login = try await post(
                "account", "account/api/v1/user/login",
                ["clientId": Self.clientID, "username": email, "password": password, "grantType": "password", "verifyCode": ""])
        } catch Failure.server(let detail) {
            throw Failure.login(detail)
        }
        guard let token = login["access_token"] as? String else { throw Failure.login("応答が不正") }
        self.token = token
        let info = try await post("account", "account/api/v1/user/userinfo", [:])
        if let region = info["botRegion"] as? String, !region.isEmpty {
            // URLのホスト名に入れるので、英数字とハイフン以外は拒否する
            guard region.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
                throw Failure.server("地域の値が不正")
            }
            self.region = region
        }
    }

    /// - Parameter mac: ランプのBLE MAC（コロンなし・大文字）
    public func key(for mac: String) async throws -> LampKey {
        let body: [String: Any]
        do {
            body = try await post(
                "wonderlabs.\(region)", "wonder/keys/v1/communicate", ["device_mac": mac, "keyType": "user"])
        } catch Failure.server(let detail) where detail.hasSuffix("190") {
            throw Failure.notOwner
        }
        guard let entry = body["communicationKey"] as? [String: Any],
            let id = entry["keyId"] as? String, let value = entry["key"] as? String,
            let key = LampKey(keyID: id, key: value)
        else { throw Failure.server("キーの形式が不正") }
        return key
    }

    private func post(_ subdomain: String, _ path: String, _ json: [String: Any]) async throws -> [String: Any] {
        guard let url = URL(string: "https://\(subdomain).api.switchbot.net/\(path)") else {
            throw Failure.server("URLが不正")
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty { request.setValue(token, forHTTPHeaderField: "authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: json)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw Failure.network(error.localizedDescription)
        }
        let http = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(http) else { throw Failure.server("HTTP \(http)") }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let status = object["statusCode"] as? Int
        else { throw Failure.server("応答が不正") }
        guard status == 100 else {
            throw Failure.server("\(object["message"] as? String ?? "不明") / \(status)")
        }
        return object["body"] as? [String: Any] ?? [:]
    }
}
