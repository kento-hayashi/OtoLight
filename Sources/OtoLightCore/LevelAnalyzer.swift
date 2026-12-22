import Foundation

/// 周波数帯。隣とは1オクターブずつ離れている。
public enum Bands {
    public static let centers: [Double] = [60, 125, 250, 500, 1000, 2000, 4000, 8000]
    /// ゲインがこれ以下の帯域は使わない（dB）
    public static let off = -24.0
    public static let most = 24.0
}

/// 周波数帯ごとのゲインの初期設定。
public enum Band: String, CaseIterable, Sendable {
    case all, bass
    public var gains: [Double] { Bands.centers.map { self == .all || $0 < 200 ? 0 : Bands.off } }
}

public enum LevelMethod: String, CaseIterable, Codable, Sendable {
    case change  // 直近の平均からの跳ね上がり。ずっとうるさい場所でも明暗が出る
    case volume  // 音量の大小

    /// 元の値が動く幅（dB）。この中から、明るさに使う範囲を切り出す。
    public var scale: ClosedRange<Double> { self == .change ? 0...12 : -60...12 }
}

public struct LevelSettings: Equatable, Sendable {
    /// 周波数帯ごとのゲイン（dB）
    public var gains = Band.all.gains
    public var method = LevelMethod.volume
    /// 明るさ0%と100%にする元の値（dB）。`nil` なら直近の音に合わせて自動で決める。
    public var window: ClosedRange<Double>?
    /// 0〜1。高いほど小さい音でも明るくなる。
    public var sensitivity = 0.3
    /// 音が弱まってから暗くなるまでの時定数（秒）
    public var release = 0.18
    public init() {}
}

/// 音の強さを0〜1の明るさに変える。
///
/// 市販の曲は拍の間も音が鳴り続け、音量差が5dBほどしかない。そのまま明るさにすると
/// 明るいまま変わらなく見えるので、直近の「静かなとき〜大きいとき」を0〜1に引き伸ばす。
public struct LevelAnalyzer {
    public var settings = LevelSettings()
    public private(set) var level = 0.0
    /// 無音（またはmacOSの許可がなく0だけが届いている状態）が続いた秒数
    public private(set) var silence = 0.0

    /// 帯域ごとの音量（ゲインをかける前、dB）
    public private(set) var bandLevels = [Double](repeating: -120, count: Bands.centers.count)
    /// ゲインをかけて合計した音量（dB）
    public private(set) var total = -120.0
    /// 明るさに直す前の値（dB）
    public var raw: Double { settings.method == .change ? change : total }
    /// 明るさ0%と100%に当たる元の値（dB）
    public var range: ClosedRange<Double> {
        if let window = settings.window { return window }
        // 平均のまわりの細かい揺れは消し、はっきり跳ねた分だけを光らせる
        return settings.method == .change ? 0.3 * changePeak...changePeak : low...max(low, high)
    }
    /// 直近の平均からの跳ね上がりと、明るさ100%に当たる跳ね上がり（dB）
    public private(set) var change = 0.0
    public private(set) var changePeak = Self.smallestChange
    /// 跳ねた音の高さを表す色相（低音0=赤 〜 高音0.75=紫）
    public private(set) var pitchHue = 0.0
    /// 音が跳ねるたびに切り替わる色相
    public private(set) var hitHue = 0.0

    private var averages = [Double](repeating: Self.bandFloor, count: Bands.centers.count)
    private var isHit = false
    private var sinceHit = 1.0
    private static let smallestChange = 0.6
    private static let largestChange = LevelMethod.change.scale.upperBound
    private static let bandFloor = -65.0

    private var high = Self.quietest
    private var low = Self.quietest
    private var smooth = 0.0
    private var filters: [[Biquad]] = []
    private var filterRate = 0.0

    /// これより小さい音は、自動調整でも持ち上げない（dBFS）
    private static let quietest = -45.0
    private let attack = 0.01
    /// 強弱がこれより小さい音は、引き伸ばさない（dB）
    private let smallestSpan = 3.0

    public init() {}

    /// - Parameter samples: モノラルの音（1回分のバッファ）
    public mutating func process(_ samples: [Float], sampleRate: Double) -> Double {
        guard !samples.isEmpty, sampleRate > 0 else { return level }
        let duration = Double(samples.count) / sampleRate
        if filterRate != sampleRate {
            filterRate = sampleRate
            filters = Bands.centers.indices.map { i in
                let filter =
                    i == 0 ? Biquad(.lowPass, 90, sampleRate: sampleRate)
                    : i == Bands.centers.count - 1 ? Biquad(.highPass, 5600, sampleRate: sampleRate)
                    : Biquad(.bandPass, Bands.centers[i], sampleRate: sampleRate)
                return [filter, filter]  // 2段重ねて、隣の帯域の音が混ざりにくくする
            }
        }

        var full = 0.0
        for sample in samples { full += Double(sample * sample) }
        var power = 0.0
        for i in filters.indices {
            var (first, second) = (filters[i][0], filters[i][1])
            var sum = 0.0
            for sample in samples {
                let y = second.step(first.step(Double(sample)))
                sum += y * y
            }
            filters[i] = [first, second]
            sum /= Double(samples.count)
            bandLevels[i] = Self.decibels(sum)
            if settings.gains[i] > Bands.off { power += sum * pow(10, settings.gains[i] / 10) }
        }
        silence = full == 0 ? silence + duration : 0

        let db = Self.decibels(power)
        total = db
        followChange(duration, audible: db > Self.quietest)
        if settings.method == .change || settings.window != nil { return follow(raw, duration) }
        guard db > Self.quietest else { return follow(-.infinity, duration) }
        if high <= Self.quietest { (high, low) = (db, db - smallestSpan) }  // 鳴り始め
        high = max(db, high - 1.5 * duration)
        low += db < low ? (db - low) * Self.blend(duration, 0.06) : 2.5 * duration
        high = max(high, Self.quietest)
        low = min(low, high - smallestSpan)
        return follow(db, duration)
    }

    /// 元の値から `range` を切り出し、0〜1の明るさにする。
    private mutating func follow(_ raw: Double, _ duration: Double) -> Double {
        let range = range
        let now = min(1, max(0, (raw - range.lowerBound) / max(0.1, range.upperBound - range.lowerBound)))
        smooth += (now - smooth) * Self.blend(duration, now > smooth ? attack : settings.release)
        level = shaped(smooth)
        return level
    }

    /// 帯域ごとに、直近の平均から何dB跳ねたかを求める。平均も音量に合わせて動くので、
    /// 全体がうるさくなっても、鳴り続けている音は消えてキックなどの動きだけが残る。
    private mutating func followChange(_ duration: Double, audible: Bool) {
        var sum = 0.0
        var weights = 0.0
        var pitch = 0.0
        var jumps = 0.0
        let loudest = zip(bandLevels, settings.gains).map { $1 > Bands.off ? $0 + $1 : -120 }.max() ?? -120
        for i in bandLevels.indices {
            let now = max(Self.bandFloor, bandLevels[i])
            let jump = min(Self.largestChange, max(0, now - averages[i]))
            averages[i] += (now - averages[i]) * Self.blend(duration, 0.35)
            guard settings.gains[i] > Bands.off else { continue }
            // 一番大きい帯域よりずっと小さい帯域は、漏れてきた音なので軽く扱う
            let presence = min(1, max(0, (now + settings.gains[i] - loudest + 36) / 18))
            let weight = pow(10, settings.gains[i] / 20) * presence
            sum += weight * jump * jump
            weights += weight
            pitch += weight * jump * jump * Double(i)
            jumps += weight * jump * jump
        }
        change = audible && weights > 0 ? (sum / weights).squareRoot() : 0
        // 上限は音の最大にすぐ合わせ、戻るときはゆっくり。値が上限からはみ出すことはない
        changePeak = max(change, changePeak - (changePeak - Self.smallestChange) * Self.blend(duration, 3))

        let strength = change / changePeak
        if strength > 0.3, jumps > 0 {
            let hue = 0.75 * pitch / jumps / Double(Bands.centers.count - 1)
            pitchHue += (hue - pitchHue) * Self.blend(duration, 0.05)
        }
        sinceHit += duration
        if !isHit, strength > 0.6, sinceHit > 0.2 {
            isHit = true
            sinceHit = 0
            hitHue = (hitHue + 0.382).truncatingRemainder(dividingBy: 1)  // 黄金比。続けて似た色になりにくい
        } else if strength < 0.35 {
            isHit = false
        }
    }

    /// 人の目は暗い側の変化に敏感なので、暗い側へ寄せると強弱がはっきり見える。
    private func shaped(_ x: Double) -> Double {
        let exponent = 3 * pow(0.23, settings.sensitivity)
        // 変化を見る方式は、もともと明暗の差が大きいので控えめにする
        return pow(x, settings.method == .change ? exponent / 2 : exponent)
    }

    private static func decibels(_ power: Double) -> Double { 10 * log10(max(power, 1e-12)) }

    private static func blend(_ duration: Double, _ timeConstant: Double) -> Double {
        1 - exp(-duration / max(timeConstant, 0.001))
    }
}

struct Biquad {
    private var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    private var z1 = 0.0, z2 = 0.0

    enum Kind { case lowPass, bandPass, highPass }

    init(_ kind: Kind, _ frequency: Double, sampleRate: Double) {
        let w = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w) / (2 * (kind == .bandPass ? 1 : 0.7071))
        let a0 = 1 + alpha
        switch kind {
        case .lowPass: (b0, b1, b2) = ((1 - cos(w)) / 2 / a0, (1 - cos(w)) / a0, (1 - cos(w)) / 2 / a0)
        case .highPass: (b0, b1, b2) = ((1 + cos(w)) / 2 / a0, -(1 + cos(w)) / a0, (1 + cos(w)) / 2 / a0)
        case .bandPass: (b0, b1, b2) = (alpha / a0, 0, -alpha / a0)
        }
        a1 = -2 * cos(w) / a0
        a2 = (1 - alpha) / a0
    }

    mutating func step(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}
