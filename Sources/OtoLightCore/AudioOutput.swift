import CoreAudio
import Foundation

/// 音の出力先。チャンネルの多い機器は、本番（1-2）とヘッドホン（3-4）などを分けて選べるようにする。
public struct AudioOutput: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let device: String
    public let stream: Int
    /// ストリームの中のチャンネル。nilなら全部
    public let channels: Range<Int>?
    public let name: String

    public var id: String { "\(device)/\(stream)/\(channels?.lowerBound ?? -1)" }

    /// - Parameter streams: ストリームごとのチャンネル数
    static func split(device: String, name: String, streams: [Int]) -> [AudioOutput] {
        guard streams.reduce(0, +) > 2 else {
            return streams.isEmpty ? [] : [AudioOutput(device: device, stream: 0, channels: nil, name: name)]
        }
        var first = 1
        return streams.enumerated().flatMap { stream, count in
            defer { first += count }
            return stride(from: 0, to: count, by: 2).map { c in
                let end = min(c + 2, count)
                let label = end - c == 2 ? "\(first + c)-\(first + c + 1)" : "\(first + c)"
                return AudioOutput(device: device, stream: stream, channels: c..<end, name: "\(name)（\(label)ch）")
            }
        }
    }

    public static func all() -> [AudioOutput] {
        let devices: [AudioObjectID] = array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
        return devices.flatMap { device -> [AudioOutput] in
            let streams: [AudioObjectID] = array(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
            let hidden: UInt32 = array(device, kAudioDevicePropertyIsHidden).first ?? 0
            guard !streams.isEmpty, hidden == 0, let uid = string(device, kAudioDevicePropertyDeviceUID),
                let name = string(device, kAudioObjectPropertyName)
            else { return [] }
            let counts = streams.map { stream -> Int in
                let format: [AudioStreamBasicDescription] = array(stream, kAudioStreamPropertyVirtualFormat)
                return Int(format.first?.mChannelsPerFrame ?? 0)
            }
            return split(device: uid, name: name, streams: counts)
        }
    }

    /// 機器の抜き差しのたびに、メインスレッドで呼ぶ。
    public static func onChange(_ handler: @escaping @Sendable () -> Void) {
        var address = address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in handler() }
    }

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func array<T>(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [T] {
        var address = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        return [T](unsafeUninitializedCapacity: count) { buffer, filled in
            filled = AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!) == noErr
                ? Int(size) / MemoryLayout<T>.stride : 0
        }
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector, kAudioObjectPropertyScopeGlobal)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
