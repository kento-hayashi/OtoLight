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
