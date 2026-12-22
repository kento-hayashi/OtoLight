import OtoLightCore
import SwiftUI

/// 周波数帯ごとの生の音量を見ながら、明るさへの効き方を調整する。
struct TuningPanel: View {
    @Binding var preferences: Preferences
    @ObservedObject var meter: Meter

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("周波数帯ごとのゲイン").font(.headline)
                Spacer()
                Text("上下にドラッグ、ダブルクリックで0dB").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                ForEach(Bands.centers.indices, id: \.self) { i in
                    BandColumn(frequency: Bands.centers[i], level: meter.reading.bands[i], gain: $preferences.gains[i])
                }
            }
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Text("明るさの決め方")
                    Picker("明るさの決め方", selection: $preferences.method) {
                        Text("音の変化").tag(LevelMethod.change)
                        Text("音量").tag(LevelMethod.volume)
                    }.pickerStyle(.segmented).labelsHidden()
                }
                GridRow {
                    Text("光らせる範囲")
                    Picker("光らせる範囲", selection: $preferences.isManual) {
                        Text("自動").tag(false)
                        Text("手動").tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                }
            }
            WindowSlider(
                scale: preferences.method.scale, live: meter.recent == nil ? nil : meter.reading.span.upperBound, recent: preferences.isManual ? meter.recent : nil,
                window: Binding(
                    get: { preferences.isManual || meter.recent == nil ? preferences.window : meter.reading.range },
                    // 自動のときにつまみを動かしたら、その位置から手動に切り替える
                    set: { preferences.window = $0; preferences.isManual = true }
                ),
                isManual: preferences.isManual)
            HStack {
                number("今の値", meter.recent == nil ? "–" : decibels(meter.reading.span.upperBound, digits: 1))
                number("直近3秒の値", meter.recent.map { "\(short($0.lowerBound))〜\(short($0.upperBound)) dB" } ?? "–")
                number("直近3秒の明るさ", meter.recentBrightness.map { "\(percent($0.lowerBound))〜\(percent($0.upperBound))%" } ?? "–")
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
    }

    private func short(_ value: Double) -> String { value <= -100 ? "無音" : String(format: "%.1f", value) }
    private func percent(_ value: Double) -> Int { Int((value * 100).rounded()) }

    private func number(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.medium)).monospacedDigit().lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private func decibels(_ value: Double, digits: Int = 0) -> String { value <= -100 ? "–" : String(format: "%.\(digits)f dB", value) }

/// 明るさに直す前の値を横いっぱいに表示し、光らせる範囲の下限と上限を2つのつまみで決める。
private struct WindowSlider: View {
    let scale: ClosedRange<Double>
    let live: Double?
    let recent: ClosedRange<Double>?
    @Binding var window: ClosedRange<Double>
    let isManual: Bool

    private enum Handle { case low, high }
    @State private var dragged: Handle?
    private let height: CGFloat = 44
    private let knob: CGFloat = 8
    private let gap = 0.5

    private func position(_ value: Double, _ width: CGFloat) -> CGFloat {
        width * min(1, max(0, (value - scale.lowerBound) / (scale.upperBound - scale.lowerBound)))
    }

    private func move(_ handle: Handle, to value: Double) {
        let value = min(scale.upperBound, max(scale.lowerBound, (value * 10).rounded() / 10))
        // 狭めすぎたら、もう片方は動かさずに止める
        switch handle {
        case .low: window = min(value, window.upperBound - gap)...window.upperBound
        case .high: window = window.lowerBound...max(value, window.lowerBound + gap)
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("0%  \(decibels(window.lowerBound, digits: 1))")
                Spacer()
                Text("100%  \(decibels(window.upperBound, digits: 1))")
            }.font(.callout.weight(.medium)).monospacedDigit()
            GeometryReader { proxy in
                let width = proxy.size.width
                let low = position(window.lowerBound, width)
                let high = position(window.upperBound, width)
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.primary.opacity(0.07))
                    // 切り出す範囲。暗い→明るいを濃さで示す
                    LinearGradient(colors: [.orange.opacity(0.08), .orange.opacity(0.4)], startPoint: .leading, endPoint: .trailing)
                        .frame(width: max(0, high - low)).offset(x: low)
                    if let recent {
                        let start = position(recent.lowerBound, width)
                        Rectangle().fill(Color.accentColor.opacity(0.3))
                            .frame(width: max(2, position(recent.upperBound, width) - start), height: 14).offset(x: start)
                    }
                    if let live {
                        Rectangle().fill(Color.accentColor).frame(width: position(live, width), height: 14)
                    }
                    handle(at: low, width)
                    handle(at: high, width)
                }
                .frame(height: height).clipShape(RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let target = dragged ?? (abs(drag.startLocation.x - low) < abs(drag.startLocation.x - high) ? .low : .high)
                    dragged = target
                    move(target, to: scale.lowerBound + drag.location.x / width * (scale.upperBound - scale.lowerBound))
                }.onEnded { _ in dragged = nil })
            }.frame(height: height)
            HStack {
                Text(decibels(scale.lowerBound))
                Spacer()
                Text(isManual ? "濃い青: 今の値　薄い青: 直近3秒" : "青: 今の値　上限は音の最大に合わせて動きます")
                Spacer()
                Text(decibels(scale.upperBound))
            }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("光らせる範囲")
        .accessibilityChildren {
            adjustable("0%にする値", .low, window.lowerBound)
            adjustable("100%にする値", .high, window.upperBound)
        }
    }

    private func handle(at x: CGFloat, _ width: CGFloat) -> some View {
        Capsule().fill(Color.primary.opacity(isManual ? 0.85 : 0.35))
            .frame(width: knob, height: height - 8)
            .offset(x: min(width - knob, max(0, x - knob / 2)))
    }

    private func adjustable(_ title: String, _ handle: Handle, _ value: Double) -> some View {
        Rectangle().accessibilityLabel(title).accessibilityValue(decibels(value, digits: 1))
            .accessibilityAdjustableAction { move(handle, to: value + ($0 == .increment ? 0.5 : -0.5)) }
    }
}

/// 1つの周波数帯。塗りが今の音量、つまみがゲイン。
private struct BandColumn: View {
    let frequency: Double
    let level: Double
    @Binding var gain: Double

    private let height: CGFloat = 150
    private let knob: CGFloat = 8
    private var isOff: Bool { gain <= Bands.off }
    private var position: CGFloat { (gain - Bands.off) / (Bands.most - Bands.off) }
    private var name: String { frequency < 1000 ? "\(Int(frequency))" : "\(Int(frequency / 1000))k" }
    private var gainText: String { isOff ? "オフ" : String(format: "%+.0f", gain) }

    var body: some View {
        VStack(spacing: 5) {
            Text(gainText).font(.callout.weight(.medium)).monospacedDigit()
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.07))
                // -70〜0dBを下から上に表す
                Rectangle().fill(Color.accentColor.opacity(isOff ? 0.12 : 0.45))
                    .frame(height: height * min(1, max(0, (level + 70) / 70)))
                Capsule().fill(Color.primary.opacity(isOff ? 0.3 : 0.8))
                    .frame(height: knob).padding(.horizontal, 5)
                    .offset(y: -position * (height - knob))
            }
            .frame(height: height).clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2).onChanged { drag in
                let p = 1 - (drag.location.y - knob / 2) / (height - knob)
                gain = (Bands.off + min(1, max(0, p)) * (Bands.most - Bands.off)).rounded()
            })
            .simultaneousGesture(TapGesture(count: 2).onEnded { gain = 0 })
            Text(name + "Hz").font(.caption)
            Text(decibels(level)).font(.caption2).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name)Hzのゲイン").accessibilityValue(gainText)
        .accessibilityAdjustableAction { gain = min(Bands.most, max(Bands.off, gain + ($0 == .increment ? 1 : -1))) }
    }
}
