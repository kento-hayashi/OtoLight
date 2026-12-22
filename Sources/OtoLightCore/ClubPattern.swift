import Foundation

/// ある瞬間の1台の光。
public struct Light: Equatable, Sendable {
    /// 「暗いとき」を0、「明るいとき」を1とした明るさ
    public var level: Double
    /// 色相（0〜1）。nilならランプの元の色のまま
    public var hue: Double?
    /// 1に近いほど白い
    public var white = 0.0

    public var color: LampState.RGB? {
        guard let hue else { return white > 0 ? .init(hue: 0, white: 1) : nil }
        return .init(hue: hue, white: white)
    }
}

/// 拍に合わせた光り方。
///
/// ランプは1台あたり毎秒13〜17回しか更新できない。命令が詰まると次の拍に遅れるので、
/// 拍の頭で光らせる動きは、次の拍より前に変化を終えて通信を空けておく。
public struct ClubPattern: Equatable, Codable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case auto  // 曲の展開に合わせて、下のものを切り替える
        case flash  // 点滅
        case fade  // 拍の頭で光り、すっと消える
        case rhythm  // 3・3・2のはねるリズム
        case duet  // 2拍ずつのかけあい
        case wave  // ランプの間をゆっくり行き来する
        case rainbow  // 光り続けたまま、色が流れる
    }
    public enum Lights: String, CaseIterable, Codable, Sendable { case together, alternate }
    public enum Colors: String, CaseIterable, Codable, Sendable { case keep, beat, bar }

    public var kind = Kind.auto
    /// `flash` と `fade` だけで使う
    public var lights = Lights.together
    public var colors = Colors.beat
    /// 1拍あたりの点滅の回数。`flash` と `fade` だけで使う
    public var flashes = 1.0
    /// 光を早める秒数（負なら遅らせる）。スピーカーの遅れに合わせて手で直す。
    public var advance = 0.0
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? kind
        lights = (try? c.decode(Lights.self, forKey: .lights)) ?? lights
        colors = (try? c.decode(Colors.self, forKey: .colors)) ?? colors
        flashes = (try? c.decode(Double.self, forKey: .flashes)) ?? flashes
        advance = (try? c.decode(Double.self, forKey: .advance)) ?? advance
    }

    /// 1回の点滅のうち、光っている割合
    static let lit = 0.4
    /// 1台のランプが無理なく続けられる点滅（回/秒）
    static let fastest = 6.0

    /// - Parameters:
    ///   - position: 拍の位置
    ///   - lamp: 何台目か
    ///   - section: 曲の展開。`auto` だけで使う
    ///   - elapsed: その展開になってからの拍数
    public func light(position: Double, tempo: Double, lamp: Int, of count: Int, section: SongSection = .groove, elapsed: Double = 0) -> Light {
        // 拍ちょうどの時刻が計算の誤差で前の拍に入らないようにする
        let p = position + 1e-6
        switch kind {
        case .auto: return automatic(p, tempo, lamp, count, section, elapsed)
        case .flash: return flash(p, lamp, count, flashes, lights)
        case .fade: return fade(p, lamp, count, flashes, lights)
        case .rhythm: return rhythm(p, lamp, count)
        case .duet: return duet(p, lamp, count)
        case .wave: return wave(p, lamp, count, beats: 4)
        case .rainbow: return rainbow(p, lamp, count)
        }
    }

    private func automatic(_ p: Double, _ tempo: Double, _ lamp: Int, _ count: Int, _ section: SongSection, _ elapsed: Double) -> Light {
        switch section {
        case .groove:
            // 8小節ごとに光り方を変えて、飽きさせない
            switch Self.index(p / 32, 4) {
            case 0: return fade(p, lamp, count, 1, .together)
            case 1: return rhythm(p, lamp, count)
            case 2: return rainbow(p, lamp, count)
            default: return duet(p, lamp, count)
            }
        case .breakdown:
            // ドロップとの差が出るよう、暗くゆっくり
            var light = wave(p, lamp, count, beats: 8)
            light.level *= 0.55
            return light
        case .buildup:
            // 点滅をだんだん速く、白くする
            let wanted = elapsed < 8 ? 1.0 : elapsed < 16 ? 2 : 4
            var rate = wanted
            while rate > 1, rate * tempo / 60 > Self.fastest { rate /= 2 }
            var light = flash(p, lamp, count, rate, .together)
            let rise = min(1, max(0, elapsed / 24))
            light.level *= 0.5 + 0.5 * rise
            light.white = rise * 0.85
            return light
        case .drop:
            if elapsed < 1 { return Light(level: 1, hue: hue(p), white: 1) }  // 一斉に真っ白
            if elapsed < 16 { return flash(p, lamp, count, tempo > 160 ? 1 : 2, .alternate) }
            return rhythm(p, lamp, count)
        }
    }

    // MARK: 光り方

    private func flash(_ p: Double, _ lamp: Int, _ count: Int, _ rate: Double, _ lights: Lights) -> Light {
        let step = p * rate
        let on = Self.fraction(step) < Self.lit && isTurn(step, lamp, count, lights)
        return Light(level: on ? 1 : 0, hue: hue(p))
    }

    private func fade(_ p: Double, _ lamp: Int, _ count: Int, _ rate: Double, _ lights: Lights) -> Light {
        let step = p * rate
        return Light(level: isTurn(step, lamp, count, lights) ? Self.decay(Self.fraction(step)) : 0, hue: hue(p))
    }

    private func rhythm(_ p: Double, _ lamp: Int, _ count: Int) -> Light {
        // 4拍の中の打つ位置。最後は次の小節の頭まで
        let hits = [0, 0.75, 1.5, 2, 2.75, 3.5, 4]
        let bar = 4 * Self.fraction(p / 4)
        let i = hits.lastIndex { $0 <= bar }!
        let on = count < 2 || i % count == lamp % count || i == 0  // 小節の頭は全部光る
        let x = (bar - hits[i]) / (hits[i + 1] - hits[i])
        return Light(level: on ? Self.decay(x) : 0, hue: hue((p / 4).rounded(.down) * 4 + hits[i], steps: Double(i)))
    }

    private func duet(_ p: Double, _ lamp: Int, _ count: Int) -> Light {
        let turn = count < 2 || Self.index(p / 2, count) == lamp % count
        // 自分の番は半拍ごとに3回打って、1回休む
        let half = Self.index(p * 2, 4)
        guard turn, half < 3 else { return Light(level: 0, hue: hue(p, spread: lamp)) }
        return Light(level: Self.decay(Self.fraction(p * 2)), hue: hue(p, spread: lamp))
    }

    private func wave(_ p: Double, _ lamp: Int, _ count: Int, beats: Double) -> Light {
        let phase = p / beats - Double(lamp) / Double(max(1, count))
        return Light(level: 0.5 + 0.5 * cos(2 * .pi * phase), hue: flow(p, lamp, beats: 32))
    }

    private func rainbow(_ p: Double, _ lamp: Int, _ count: Int) -> Light {
        // 拍の頭だけ一段明るくして、リズムを残す
        Light(level: Self.fraction(p) < 0.35 ? 1 : 0.45, hue: flow(p, lamp, beats: 8))
    }

    // MARK: 部品

    private static func fraction(_ x: Double) -> Double { x - x.rounded(.down) }

    private static func index(_ x: Double, _ count: Int) -> Int {
        let i = Int(x.rounded(.down)) % count
        return i < 0 ? i + count : i
    }

    /// 頭で光り、半分あたりまでに消える。往復0.12秒の応答を次の拍の前に受け取り終えないと、
    /// 128 BPMでも次の光が約20ミリ秒遅れる。
    private static func decay(_ x: Double) -> Double {
        x < 0.12 ? 1 : pow(max(0, 1 - (x - 0.12) / 0.4), 1.5)
    }

    private func isTurn(_ step: Double, _ lamp: Int, _ count: Int, _ lights: Lights) -> Bool {
        lights == .together || count < 2 || Self.index(step, count) == lamp % count
    }

    /// 拍や小節で切り替わる色。黄金比ずつ進めると、続けて似た色になりにくい。
    /// - Parameter spread: ランプごとに色を変えるときの番号
    private func hue(_ p: Double, steps: Double = 0, spread: Int = 0) -> Double? {
        switch colors {
        case .keep: nil
        case .beat: Self.fraction((p.rounded(.down) + steps) * 0.382 + Double(spread) * 0.5)
        case .bar: Self.fraction((p / 4).rounded(.down) * 0.382 + Double(spread) * 0.5)
        }
    }

    /// なめらかに流れる色。半拍ずつ進めて、命令の数を抑える。
    private func flow(_ p: Double, _ lamp: Int, beats: Double) -> Double? {
        colors == .keep ? nil : Self.fraction((p * 2).rounded(.down) / 2 / beats + Double(lamp) * 0.33)
    }
}
