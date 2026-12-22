import OtoLightCore
import SwiftUI

/// 画面の光とランプの光を見比べて、ランプの遅れを測る。
///
/// 玉は1秒に1回、真ん中を通る。ランプが光った瞬間に玉が真ん中より右にいれば、その分だけ遅れている。
struct TimingSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var mac: String?
    private let frozen: Double?

    /// - Parameter time: 見た目の確認用に、止めて表示する時刻
    init(model: AppModel, lamp: String? = nil, time: Double? = nil) {
        self.model = model
        _mac = State(initialValue: lamp)
        frozen = time
    }

    private var lamp: AppModel.Lamp? { model.calibratable.first { $0.mac == mac } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("ランプの遅れを合わせる").font(.title3.bold())
            if model.calibratable.count > 1 {
                Picker("ランプ", selection: $mac) {
                    ForEach(model.calibratable) { Text($0.model.name).tag(String?.some($0.mac)) }
                }.pickerStyle(.segmented).labelsHidden()
            }
            Text("画面とランプが同時に光れば、合っています。\nずれていたら、**ランプが光った瞬間に玉があった場所**をクリックしてください。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // 画面に出るまでの遅れ（約1〜2コマ）の分だけ、先の時刻を描く
            TimelineView(.animation(paused: frozen != nil)) { _ in
                TimingScale(time: frozen ?? ProcessInfo.processInfo.systemUptime + 0.02) { offset in
                    if let mac { model.adjustDelay(mac, by: offset) }
                }
            }
            .frame(height: 170)
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("ランプの遅れ").font(.caption).foregroundStyle(.secondary)
                    Text(total).font(.title2.weight(.semibold)).monospacedDigit()
                    Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button("5ms 遅く光らせる") { nudge(-0.005) }.glassButton()
                Button("5ms 早く光らせる") { nudge(0.005) }.glassButton()
            }
            HStack {
                Button("自動に戻す") { if let mac { model.preferences.delays[mac] = nil } }.glassButton()
                    .disabled(mac.flatMap { model.preferences.delays[$0] } == nil)
                Spacer()
                Button("完了") { dismiss() }.keyboardShortcut(.defaultAction).glassButton(prominent: true)
            }
        }
        .padding(22).frame(width: 500)
        .onAppear {
            guard frozen == nil else { return }
            mac = mac ?? model.calibratable.first?.mac
            model.calibrate(mac)
        }
        .onChange(of: mac) { if frozen == nil { model.calibrate(mac) } }
        .onDisappear { if frozen == nil { model.calibrate(nil) } }
    }

    private func nudge(_ seconds: Double) { if let mac { model.adjustDelay(mac, by: seconds) } }

    private var manual: Double { mac.flatMap { model.preferences.delays[$0] } ?? 0 }

    private var total: String {
        guard let lamp, lamp.phase == .running else { return "接続中" }
        guard let latency = lamp.stats.latency else { return "測定中" }
        return "\(Self.ms(latency + manual)) ミリ秒"
    }

    private var detail: String {
        guard let latency = lamp?.stats.latency else { return " " }
        return "通信 \(Self.ms(latency))（自動）、目で合わせた分 \(manual < 0 ? "" : "+")\(Self.ms(manual))"
    }

    private static func ms(_ seconds: Double) -> Int { Int((seconds * 1000).rounded()) }
}

private struct TimingScale: View {
    let time: Double
    let pick: (Double) -> Void

    var body: some View {
        let offset = Metronome.offset(at: time)
        VStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 14)
                .fill(Metronome.isLit(at: time) ? Color.white : Color.black)
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.15)) }
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)).frame(height: 40)
                    ForEach(-4...4, id: \.self) { i in
                        let x = width * (0.5 + Double(i) / 10)
                        Rectangle().fill(Color.primary.opacity(i == 0 ? 0.7 : 0.18)).frame(width: i == 0 ? 2 : 1, height: 40)
                            .position(x: x, y: 20)
                        if i % 2 == 0 {
                            Text(i == 0 ? "0" : String(format: "%+d", i * 100)).font(.caption2).foregroundStyle(.secondary)
                                .position(x: x, y: 50)
                        }
                    }
                    Circle().fill(Color.accentColor).frame(width: 18, height: 18).position(x: width * (0.5 + offset), y: 20)
                }
                .contentShape(Rectangle())
                .onTapGesture { pick(Double($0.x / width) - 0.5) }
            }
            .frame(height: 58)
            .accessibilityLabel("ランプが光った瞬間の位置（ミリ秒）")
        }
    }
}
