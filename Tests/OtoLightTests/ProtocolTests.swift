import XCTest

@testable import OtoLightCore

let testKey = LampKey(keyID: "ab", key: "00112233445566778899aabbccddeeff")!

final class ProtocolTests: XCTestCase {
    // 期待値は Node.js の crypto（OpenSSL）で別に計算したもの
    func testGCMMatchesOpenSSLAndAdvancesIV() throws {
        var cipher = try LampCipher(key: testKey, mode: .gcm, iv: Data(hex: "a0a1a2a3a4a5a6a7a8a9aaff")!)
        XCTAssertEqual(try cipher.seal(LampCommand.brightness(50)).hex, "57ab2e8f99ba483b2c")
        // 応答も同じIVで復号される
        XCTAssertEqual(try cipher.open(Data(hex: "01ab000099ba483b2c")!).hex, "010f49011432")
        XCTAssertEqual(cipher.iv.hex, "a0a1a2a3a4a5a6a7a8a9ab00")
        XCTAssertEqual(try cipher.seal(LampCommand.brightness(50)).hex, "57ab7526a8935ed310")
    }

    func testCTRMatchesOpenSSLAndKeepsIV() throws {
        var cipher = try LampCipher(key: testKey, mode: .ctr, iv: Data(hex: "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff")!)
        XCTAssertEqual(try cipher.seal(LampCommand.brightness(50)).hex, "57abf0f1e71c40af11")
        XCTAssertEqual(try cipher.open(Data(hex: "01ab0000e71c40af11")!).hex, "010f49011432")
        XCTAssertEqual(cipher.iv.hex, "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff")
        XCTAssertEqual(try cipher.open(Data([4])).hex, "04")
    }

    func testStyles() {
        let rgb = LampState(response: Data([1, 0x80, 70, 200, 100, 50, 0, 0, 0, 0, 2]))
        XCTAssertEqual(LampCommand.light(50, style: .level, state: rgb).hex, "570f49011432")
        XCTAssertEqual(LampCommand.light(50, style: .levelAndColor, state: rgb).hex, "570f49011232c86432")
        XCTAssertEqual(LampCommand.light(50, style: .colorOnly, state: rgb).hex, "570f49011264643219")
        XCTAssertEqual(LampState.RGB(hue: 0), .init(r: 255, g: 0, b: 0))
        XCTAssertEqual(LampState.RGB(hue: 1.0 / 3), .init(r: 0, g: 255, b: 0))
        XCTAssertEqual(LampState.RGB(hue: 2.0 / 3), .init(r: 0, g: 0, b: 255))
        XCTAssertEqual(LampCommand.light(50, style: .level, state: rgb, color: .init(r: 255, g: 0, b: 0)).hex, "570f49011232ff0000")
        let white = LampState(response: Data([1, 0x80, 70, 0, 0, 0, 0, 0x0F, 0xA0, 0, 6]))
        XCTAssertEqual(LampCommand.light(50, style: .colorOnly, state: white).hex, "570f490111320fa0")
        let scene = LampState(response: Data([1, 0x80, 70, 0, 0, 0, 0, 0, 0, 0, 3]))
        XCTAssertEqual(LampCommand.light(50, style: .colorOnly, state: scene).hex, "570f49011432")
    }

    func testHandshake() throws {
        XCTAssertEqual(LampCipher.handshakeRequest(keyID: "ab")?.hex, "570000000f2103ab")
        let iv = "a0a1a2a3a4a5a6a7a8a9aaff"
        XCTAssertEqual(try LampCipher(key: testKey, handshakeResponse: Data(hex: "01000100" + iv + "00000000")!).iv.hex, iv)
        XCTAssertThrowsError(try LampCipher(key: testKey, handshakeResponse: Data([4])))
        XCTAssertThrowsError(try LampCipher(key: testKey, handshakeResponse: Data(hex: "01000900" + iv + "00000000")!))
    }

    func testAdvertisement() {
        let manufacturer = Data(hex: "6909" + "a1b2c3d4e5f6" + "07" + "b2" + "02" + "0000")!
        let floor = LampAdvertisement(serviceData: Data(hex: "000000001000" + "0010d0b0")!, manufacturerData: manufacturer)
        XCTAssertEqual(floor?.model, .floorLamp)
        XCTAssertEqual(floor?.mac, "A1B2C3D4E5F6")
        XCTAssertEqual(floor?.isOn, true)
        XCTAssertEqual(floor?.brightness, 50)
        let strip = LampAdvertisement(serviceData: Data(hex: "0000000010" + "0110d0b3" + "00")!, manufacturerData: manufacturer)
        XCTAssertEqual(strip?.model, .rgbicStripLight)
        // 別の機種（ロックなど）は拾わない
        XCTAssertNil(LampAdvertisement(serviceData: Data(hex: "0000000010" + "0010a5b8")!, manufacturerData: manufacturer))
        XCTAssertNil(LampAdvertisement(serviceData: Data([0x72]), manufacturerData: manufacturer))
    }

    func testKeyFileIsPrivateAndPersists() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try KeyStore(directory: directory).save(testKey, for: "A1")
        XCTAssertEqual(KeyStore(directory: directory).key(for: "A1"), testKey)
        let file = directory.appendingPathComponent("keys.json").path
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int, 0o600)
        XCTAssertNil(LampKey(keyID: "abc", key: "00"))
    }
}

final class AccountTests: XCTestCase {
    private final class Server: URLProtocol {
        nonisolated(unsafe) static var replies: [String: String] = [:]
        nonisolated(unsafe) static var requests: [String] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!.absoluteString
            Self.requests.append(url + " " + (request.value(forHTTPHeaderField: "authorization") ?? "-"))
            let body = Self.replies.first { url.hasSuffix($0.key) }!.value
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Server.self]
        return URLSession(configuration: configuration)
    }

    func testKeyRetrieval() async throws {
        Server.requests = []
        Server.replies = [
            "user/login": #"{"statusCode":100,"body":{"access_token":"T"}}"#,
            "user/userinfo": #"{"statusCode":100,"body":{"botRegion":"ap"}}"#,
            "communicate": #"{"statusCode":100,"body":{"communicationKey":{"keyId":"ab","key":"00112233445566778899aabbccddeeff"}}}"#,
        ]
        let key = try await SwitchBotAccount(email: "a", password: "b", session: session).key(for: "A1")
        XCTAssertEqual(key, testKey)
        XCTAssertEqual(Server.requests, [
            "https://account.api.switchbot.net/account/api/v1/user/login -",
            "https://account.api.switchbot.net/account/api/v1/user/userinfo T",
            "https://wonderlabs.ap.api.switchbot.net/wonder/keys/v1/communicate T",
        ])

        Server.replies["communicate"] = #"{"statusCode":190,"message":"x"}"#
        do {
            _ = try await SwitchBotAccount(email: "a", password: "b", session: session).key(for: "A1")
            XCTFail("所有者でなければ失敗するはず")
        } catch { XCTAssertEqual(error as? SwitchBotAccount.Failure, .notOwner) }

        // 接続先を書き換えるような地域名は拒否する
        Server.replies["user/userinfo"] = #"{"statusCode":100,"body":{"botRegion":"x.example.com/"}}"#
        do {
            _ = try await SwitchBotAccount(email: "a", password: "b", session: session)
            XCTFail("不正な地域名は拒否するはず")
        } catch {}

        Server.replies["user/login"] = #"{"statusCode":160,"message":"bad"}"#
        do {
            _ = try await SwitchBotAccount(email: "a", password: "b", session: session)
            XCTFail("ログインに失敗するはず")
        } catch { XCTAssertEqual(error as? SwitchBotAccount.Failure, .login("bad / 160")) }
    }
}
