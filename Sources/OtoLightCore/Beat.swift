import CLink
import Foundation

/// ある瞬間に分かっているテンポと拍。ここから先の拍は、時刻を渡して予測する。
public struct Beat: Equatable, Sendable {
    public var tempo: Double
    public var position: Double
    public var time: Double  // ProcessInfo.systemUptime と同じ時計（秒）

    public init(tempo: Double, position: Double, time: Double) { (self.tempo, self.position, self.time) = (tempo, position, time) }

    public func position(at time: Double) -> Double { position + (time - self.time) * tempo / 60 }
}

/// djayなどのDJソフトから、Ableton LinkでBPMと拍を受け取る。受け取るだけで、相手のテンポは変えない
/// （そのためのLinkの変更は Vendor/README.md を参照）。
public final class BeatLink: @unchecked Sendable {
    private let handle = clink_create(120)

    public init() {}
    deinit { clink_destroy(handle) }

    public func start() { clink_enable(handle, true) }
    public func stop() { clink_enable(handle, false) }

    /// 相手がつながっていなければ nil。
    public var beat: Beat? {
        let state = clink_state(handle, 4)
        return state.peers > 0 ? Beat(tempo: state.tempo, position: state.beat, time: state.time) : nil
    }
}

/// 拍に合わせた光り方。
public struct ClubPattern: Equatable, Codable, Sendable {
    public enum Lights: String, CaseIterable, Codable, Sendable { case together, alternate }
    public enum Colors: String, CaseIterable, Codable, Sendable { case keep, beat, bar }

    public var lights = Lights.together
    public var colors = Colors.beat
    /// 1拍あたりの点滅の回数
    public var flashes = 1.0
    /// 光を早める秒数（負なら遅らせる）。音やランプの遅れに合わせて手で直す。
    public var advance = 0.0
    public init() {}

    /// 1回の点滅のうち、光っている割合
    static let lit = 0.4

    /// - Parameters:
    ///   - position: 拍の位置
    ///   - lamp: 何台目か
    /// - Returns: 明るく光らせるか、色相
    public func frame(position: Double, lamp: Int, of count: Int) -> (isLit: Bool, hue: Double?) {
        // 拍ちょうどの時刻が計算の誤差で前の拍に入らないようにする
        let position = position + 1e-6
        let step = position * flashes
        let index = Int(step.rounded(.down))
        var isLit = step - step.rounded(.down) < Self.lit
        if lights == .alternate, count > 1 { isLit = isLit && ((index % count) + count) % count == lamp % count }
        let color: Double? = switch colors {
        case .keep: nil
        case .beat: position.rounded(.down)
        case .bar: (position / 4).rounded(.down)
        }
        // 黄金比ずつ進めると、続けて似た色になりにくい
        return (isLit, color.map { let hue = ($0 * 0.382).truncatingRemainder(dividingBy: 1); return hue < 0 ? hue + 1 : hue })
    }
}
