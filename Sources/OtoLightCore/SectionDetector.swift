import Foundation

/// 曲の展開。
public enum SongSection: String, Sendable, CaseIterable {
    case groove  // キックが続いている、ふつうの場所
    case breakdown  // キックが消えた静かな場所
    case buildup  // 高い音が増えて、ドロップへ向かう場所
    case drop  // キックが戻った直後
}

/// キックが消えて、戻るところを見張る。音量の大小だけでは決めない。
///
/// ドロップは「しばらく消えていたキックが戻った」瞬間に判定するので、解析の間隔を待たない。
public struct SectionDetector: Sendable {
    public private(set) var section = SongSection.groove
    /// 今の展開になった時刻（`process` に渡した時計）
    public private(set) var since = 0.0

    /// 1小節だけキックを抜く「フィル」（間が5拍あく）は、ブレイクとみなさない
    private static let breakBeats = 5.5
    private static let dropBeats = 8.5
    private static let dropLength = 32.0

    // 60Hz帯と125Hz帯の、最近の最大と直近の平均（dB）。キックの出だしは125Hz帯に先に出る
    private var reference = [-120.0, -120.0]
    private var average = [-65.0, -65.0]
    private var lastHit: Double?
    private var highFast = -65.0
    private var highSlow = -65.0
    private var highPeak = -120.0
    /// ドロップと判定したあと、本当にキックが続くかを確かめる
    private var hitsInDrop = 0
    private var beforeDrop: (section: SongSection, since: Double)?

    public init() {}

    /// - Parameters:
    ///   - bands: `LevelAnalyzer.bandLevels`（ゲインをかける前のdB）
    ///   - tempo: 分かっていればBPM。拍の数で間を測るのに使う
    public mutating func process(bands: [Double], duration: Double, at time: Double, tempo: Double?) {
        let beat = 60 / (tempo ?? 126)
        let low = bands[0..<2].map { max(-65, $0) }
        let jump = [low[0] - average[0], low[1] - average[1]]
        for i in 0..<2 {
            average[i] += jump[i] * Self.blend(duration, 0.35)
            reference[i] = max(reference[i] - 0.1 * duration, low[i])
        }
        let below = [reference[0] - low[0], reference[1] - low[1]]
        // 低音が鳴り続けていても、出だしの跳ね上がりで見つける。スネアは60Hz帯が小さいので外れる
        let isKick = (jump[1] > 5 && below[1] < 8 && below[0] < 15) || (jump[0] > 6 && below[0] < 6)
        let isHit = isKick && max(low[0], low[1]) > -50 && time - (lastHit ?? -1) > 0.15

        let high = 10 * log10(bands[5...].reduce(1e-7) { $0 + pow(10, $1 / 10) })
        highFast += (high - highFast) * Self.blend(duration, 0.8)
        highSlow += (high - highSlow) * Self.blend(duration, 4)

        if isHit {
            let gap = lastHit.map { (time - $0) / beat } ?? 0
            lastHit = time
            switch section {
            case .breakdown, .buildup:
                if gap >= Self.dropBeats {
                    beforeDrop = (section, since)
                    hitsInDrop = 1
                    enter(.drop, time)
                } else {
                    enter(.groove, time)
                }
            case .drop: hitsInDrop += 1
            case .groove: break
            }
            return
        }

        guard let lastHit else { return }  // まだキックを一度も聞いていない
        let gap = (time - lastHit) / beat
        switch section {
        case .groove:
            if gap > Self.breakBeats { enter(.breakdown, time) }
        case .drop:
            if gap > Self.breakBeats {
                // 1発だけ鳴った効果音なら、ブレイクの続きに戻す
                if hitsInDrop < 3, let before = beforeDrop { (section, since) = before } else { enter(.breakdown, time) }
            } else if (time - since) / beat > Self.dropLength {
                enter(.groove, time)
            }
        case .breakdown:
            if time - since > 1, highFast - highSlow > 2, highFast > -60 {
                highPeak = highFast
                enter(.buildup, time)
            }
        case .buildup:
            highPeak = max(highPeak, highFast)
            if highFast < highPeak - 9 { enter(.breakdown, time) }
        }
    }

    private mutating func enter(_ new: SongSection, _ time: Double) { (section, since) = (new, time) }

    private static func blend(_ duration: Double, _ timeConstant: Double) -> Double { 1 - exp(-duration / timeConstant) }
}
