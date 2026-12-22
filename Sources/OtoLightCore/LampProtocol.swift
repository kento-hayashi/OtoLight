import Foundation

public enum LampModel: String, CaseIterable, Sendable {
    case floorLamp, rgbicFloorLamp, stripLight3, rgbicStripLight

    public var name: String {
        switch self {
        case .floorLamp: return "フロアライト"
        case .rgbicFloorLamp: return "RGBICフロアライト"
        case .stripLight3: return "テープライト3"
        case .rgbicStripLight: return "RGBICテープライト"
        }
    }

    private var code: UInt8 {
        switch self {
        case .floorLamp: return 0xB0
        case .stripLight3: return 0xB1
        case .rgbicStripLight: return 0xB3
        case .rgbicFloorLamp: return 0xB4
        }
    }

    /// サービスデータの末尾4バイト（または最後の1バイトを除く4バイト）が機種を表す。
    init?(serviceData: Data) {
        let bytes = [UInt8](serviceData)
        guard bytes.count > 5 else { return nil }
        for tail in [bytes.suffix(4), bytes.dropLast().suffix(4)] {
            let t = Array(tail)
            guard t[0] <= 1, t[1] == 0x10, t[2] == 0xD0 else { continue }
            if let model = Self.allCases.first(where: { $0.code == t[3] }) {
                self = model
                return
            }
        }
        return nil
    }
}

/// ランプが常に発信している電波の中身。
public struct LampAdvertisement: Equatable, Sendable {
    public let model: LampModel
    public let mac: String  // コロンなし・大文字
    public let isOn: Bool
    public let brightness: Int

    /// - Parameter manufacturerData: 先頭2バイトのメーカーID（0x0969）を含むデータ
    public init?(serviceData: Data, manufacturerData: Data) {
        let m = [UInt8](manufacturerData)
        guard m.count >= 11, m[0] == 0x69, m[1] == 0x09, let model = LampModel(serviceData: serviceData) else { return nil }
        self.model = model
        mac = Data(m[2..<8]).hex.uppercased()
        isOn = m[9] & 0x80 != 0
        brightness = Int(m[9] & 0x7F)
    }
}

/// 明るさの伝え方。ランプ側の変化のなめらかさが違う可能性があるので選べるようにした。
public enum LampStyle: String, CaseIterable, Sendable {
    case level  // 明るさだけを送る
    case levelAndColor  // 明るさと色を一緒に送る
    case colorOnly  // 明るさは100%のまま、色を暗くする
}

public enum LampCommand {
    /// 単色か白色で点灯していないとき（シーンなど）は、明るさだけを送る。
    public static func light(_ percent: Int, style: LampStyle, state: LampState?, color: LampState.RGB? = nil) -> Data {
        let p = min(100, max(0, percent))
        // 色を変えるときは、必ず色付きの命令になる
        if style != .level || color != nil, let c = color ?? state?.color {
            let scale = style == .colorOnly ? Double(p) / 100 : 1
            let rgb = [c.r, c.g, c.b].map { UInt8((Double($0) * scale).rounded()) }
            return Data([0x57, 0x0F, 0x49, 0x01, 0x12, style == .colorOnly ? 100 : UInt8(p)] + rgb)
        }
        if style != .level, let t = state?.temperature {
            return Data([0x57, 0x0F, 0x49, 0x01, 0x11, UInt8(p), UInt8(t >> 8), UInt8(t & 0xFF)])
        }
        return brightness(p)
    }

    public static let turnOn = Data([0x57, 0x0F, 0x49, 0x01, 0x01])
    public static let turnOff = Data([0x57, 0x0F, 0x49, 0x01, 0x02])
    public static let readState = Data([0x57, 0x0F, 0x4A, 0x01])

    public static func brightness(_ percent: Int) -> Data {
        Data([0x57, 0x0F, 0x49, 0x01, 0x14, UInt8(min(100, max(0, percent)))])
    }
}

/// `LampCommand.readState` の応答。
public struct LampState: Equatable, Sendable {
    public struct RGB: Equatable, Sendable {
        public let r, g, b: UInt8

        public init(r: UInt8, g: UInt8, b: UInt8) { (self.r, self.g, self.b) = (r, g, b) }

        /// 一番鮮やかな色。`white` を1に近づけるほど白くなる。
        public init(hue: Double, white: Double = 0) {
            func channel(_ shift: Double) -> UInt8 {
                let x = (hue + shift).truncatingRemainder(dividingBy: 1) * 6
                let pure = min(1, max(0, abs(x - 3) - 1))
                return UInt8((255 * (pure + (1 - pure) * white)).rounded())
            }
            self.init(r: channel(0), g: channel(2.0 / 3), b: channel(1.0 / 3))
        }
    }

    public let isOn: Bool
    public let brightness: Int
    /// 単色のカラーで点灯しているときの色。電球色やシーンのときは nil。
    public let color: RGB?
    /// 白色で点灯しているときの色温度（K）
    public let temperature: Int?

    public init?(response: Data) {
        let r = [UInt8](response)
        guard r.count >= 11, r[0] == 1 else { return nil }
        isOn = r[1] & 0x80 != 0
        brightness = Int(r[2] & 0x7F)
        color = r[10] & 0x0F == 2 ? RGB(r: r[3], g: r[4], b: r[5]) : nil
        let kelvin = Int(r[7]) << 8 | Int(r[8])
        temperature = r[10] & 0x0F == 6 && (2700...6500).contains(kelvin) ? kelvin : nil
    }
}
