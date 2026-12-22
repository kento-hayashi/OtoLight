import CoreAudio
import Foundation
import os

/// Macで再生中の音を、マイクを通さずに受け取る（Core Audioのプロセスタップ）。
/// 音は明るさの計算にだけ使い、録音も送信もしない。
public final class SystemAudio {
    public struct Failure: LocalizedError {
        let step: String
        let status: OSStatus
        public var errorDescription: String? { "Macの音を取り込めませんでした（\(step): \(status)）" }
    }
    public struct Missing: LocalizedError {
        let name: String
        public var errorDescription: String? { "「\(name)」が見つかりません。つなぎ直すか、「反応する機器」を選び直してください。" }
    }

    private static let log = Logger(subsystem: "app.otolight", category: "audio")
    private let queue = DispatchQueue(label: "app.otolight.audio", qos: .userInteractive)
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?

    public init() {}
    deinit { stop() }

    /// - Parameters:
    ///   - source: 取り込む機器。nilならMacの全部の音
    ///   - handler: モノラルの音とサンプリング周波数。音声用のキューで呼ばれる。
    public func start(_ source: AudioOutput? = nil, _ handler: @escaping ([Float], Double) -> Void) throws {
        stop()
        if let source, !AudioOutput.all().contains(where: { $0.id == source.id }) { throw Missing(name: source.name) }
        do {
            let description =
                source.map { CATapDescription(excludingProcesses: [], deviceUID: $0.device, stream: UInt($0.stream)) }
                ?? CATapDescription(stereoGlobalTapButExcludeProcesses: [])
            description.uuid = UUID()
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try check("tap", AudioHardwareCreateProcessTap(description, &tap))

            let settings: [String: Any] = [
                kAudioAggregateDeviceNameKey: "OtoLight",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
                ],
            ]
            try check("device", AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device))

            var format = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout.size(ofValue: format))
            var address = Self.address(kAudioTapPropertyFormat)
            try check("format", AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format))
            let rate = format.mSampleRate

            // 遅れを減らすためバッファを短くする。断られても動作には影響しない
            var frames: UInt32 = 512
            address = Self.address(kAudioDevicePropertyBufferFrameSize)
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: frames)), &frames)

            try check("callback", AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, input, _, _, _ in
                handler(Self.mono(input, source?.channels), rate)
            })
            try check("start", AudioDeviceStart(device, proc))
            Self.log.info("started rate=\(rate) channels=\(format.mChannelsPerFrame)")
        } catch {
            Self.log.error("\(error.localizedDescription, privacy: .public)")
            stop()
            throw error
        }
    }

    public func stop() {
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
        }
        proc = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        device = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    private func check(_ step: String, _ status: OSStatus) throws {
        guard status == noErr else { throw Failure(step: step, status: status) }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    /// タップの音は32ビット小数。まとめて入っていても分かれていても平均してモノラルにする。
    static func mono(_ input: UnsafePointer<AudioBufferList>, _ wanted: Range<Int>?) -> [Float] {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var result = [Float]()
        var channels = 0  // 平均した数
        var offset = 0
        for buffer in buffers {
            let count = Int(buffer.mNumberChannels)
            guard count > 0, let data = buffer.mData else { continue }
            let frames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / count
            let samples = data.assumingMemoryBound(to: Float.self)
            if result.isEmpty { result = [Float](repeating: 0, count: frames) }
            let used = (0..<count).filter { wanted?.contains(offset + $0) ?? true }
            for f in 0..<min(frames, result.count) {
                for c in used { result[f] += samples[f * count + c] }
            }
            channels += used.count
            offset += count
        }
        guard channels > 1 else { return result }
        return result.map { $0 / Float(channels) }
    }
}
