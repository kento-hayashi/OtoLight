import OtoLightCore
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var updates: Updates
    @State private var showsLogin = false
    @State private var showsTiming = false
    @AppStorage("showsTuning") private var showsTuning = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            main
            if showsTuning {
                TuningPanel(preferences: $model.preferences, meter: model.meter)
                    .frame(width: 620).padding(.trailing, 20).padding(.bottom, 20)
            }
        }
        .background { Backdrop() }
        .sheet(isPresented: $showsLogin) { LoginSheet(model: model) }
        .sheet(isPresented: $showsTiming) { TimingSheet(model: model) }
    }

    private var main: some View {
        VStack(spacing: 0) {
            stage.frame(maxWidth: .infinity).frame(height: 268)
                .overlay(alignment: .topTrailing) {
                    if let version = updates.waiting {
                        Button { updates.check() } label: { Label("\(version)に更新", systemImage: "arrow.down.circle") }
                            .glassButton().controlSize(.small).padding(12)
                            .help("新しい版があります。押すと変更点を確認できます")
                    }
                }
            // お知らせの有無でウィンドウの大きさが変わらないよう、場所を空けておく
            ZStack { message }.frame(maxWidth: .infinity).frame(height: 52).padding(.horizontal, 24)
            startButton.padding(.bottom, 20)
            SettingsPanel(model: model, preferences: $model.preferences, test: $model.test, style: $model.style, showsTiming: $showsTiming)
                .padding(.horizontal, 20).padding(.bottom, 20)
        }
        .frame(width: 460)
    }

    // MARK: ランプ

    @ViewBuilder private var stage: some View {
        if model.lamps.isEmpty {
            VStack(spacing: 12) {
                if model.bluetooth == .ready || model.bluetooth == .starting {
                    ProgressView().controlSize(.small)
                    Text("ランプを探しています").font(.headline)
                    Text("SwitchBotのフロアライトかテープライトの電源を入れて、\nMacの近くに置いてください。")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                } else {
                    Image(systemName: "lightbulb.slash").font(.system(size: 34)).foregroundStyle(.secondary)
                }
            }.frame(maxHeight: .infinity)
        } else {
            ScrollView(.horizontal) {
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(model.lamps) { LampButton(model: model, glow: model.glow, lamp: $0) }
                }
                .padding(.horizontal, 20)
                .frame(minWidth: 460, maxHeight: .infinity, alignment: .bottom)
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize).scrollClipDisabled()
        }
    }

    // MARK: お知らせ（1度に1つだけ）

    @ViewBuilder private var message: some View {
        switch model.bluetooth {
        case .denied:
            notice("Bluetoothの使用が許可されていません。", settings: "Privacy_Bluetooth")
        case .off:
            notice("MacのBluetoothがオフです。オンにすると探し始めます。")
        case .unsupported:
            notice("このMacではBluetoothを使えません。")
        default:
            if let error = model.audioError {
                notice(error, settings: "Privacy_AudioCapture")
            } else if model.isRunning, model.drive == .club {
                BeatNotice(beats: model.beats, markBar: model.markBar)
            } else if model.isSilent {
                notice("音が届いていません。再生中なら、OtoLightに「システムオーディオ録音」を許可してください。", settings: "Privacy_AudioCapture")
            } else if case .failed(let reason)? = model.lamps.first(where: { if case .failed = $0.phase { true } else { false } })?.phase {
                notice(reason)
            }
        }
    }

    private func notice(_ text: String, settings pane: String? = nil) -> some View {
        HStack(spacing: 12) {
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let pane, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                Button("設定を開く") { NSWorkspace.shared.open(url) }.glassButton().controlSize(.small)
            }
        }
    }

    // MARK: 主役のボタン

    private var startTitle: String {
        switch model.drive {
        case .sound: "音に合わせる"
        case .club: "拍に合わせる"
        case .test: "テストを始める"
        }
    }

    @ViewBuilder private var startButton: some View {
        let needsKey = !model.lampsNeedingKey.isEmpty
        HStack(spacing: 12) {
            if needsKey {
                Button { showsLogin = true } label: { Text("SwitchBotにログイン").padding(.horizontal, 10) }
                    .glassButton(prominent: !model.canStart)
            }
            if model.canStart || model.isRunning || !needsKey {
                Button {
                    model.isRunning ? model.stop() : model.start()
                } label: {
                    Label(model.isRunning ? "停止" : startTitle, systemImage: model.isRunning ? "stop.fill" : model.test.isOn ? "lightbulb.max" : model.drive == .club ? "metronome" : "waveform")
                        .padding(.horizontal, 10)
                }
                .glassButton(prominent: !model.isRunning)
                .disabled(!model.isRunning && !model.canStart)
                .keyboardShortcut(.space, modifiers: [])
            }
            Button { showsTuning.toggle() } label: {
                Label(showsTuning ? "調整を閉じる" : "音の調整", systemImage: "slider.vertical.3")
            }.glassButton()
        }.controlSize(.large)
    }
}

private extension SongSection {
    var name: String {
        switch self {
        case .groove: "通常"
        case .breakdown: "ブレイク"
        case .buildup: "ビルドアップ"
        case .drop: "ドロップ"
        }
    }
    var tint: Color {
        switch self {
        case .groove: .gray
        case .breakdown: .blue
        case .buildup: .orange
        case .drop: .red
        }
    }
}

/// DJソフトとのつながりと、今の拍。
private struct BeatNotice: View {
    @ObservedObject var beats: BeatMeter
    let markBar: () -> Void

    var body: some View {
        if let tempo = beats.tempo {
            HStack(spacing: 14) {
                Text(String(format: "%.1f BPM", tempo)).font(.title3.weight(.medium)).monospacedDigit()
                Text(beats.section.name).font(.callout.weight(.medium))
                    .frame(width: 88).padding(.vertical, 4)
                    .background(beats.section.tint.opacity(0.22), in: Capsule())
                HStack(spacing: 6) {
                    ForEach(0..<4, id: \.self) { i in
                        Circle().fill(i == beats.count ? Color.accentColor : Color.primary.opacity(0.15)).frame(width: 10, height: 10)
                    }
                }.accessibilityHidden(true)
                Button("今が1拍目", action: markBar).glassButton().controlSize(.small)
            }
        } else {
            Text("DJソフトを待っています。djayの音量メニューでAbleton Linkをオンにしてください。つながるまでは音に合わせます。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LampButton: View {
    @ObservedObject var model: AppModel
    @ObservedObject var glow: Glow
    let lamp: AppModel.Lamp

    private var included: Bool { model.isIncluded(lamp) }

    private var color: Color {
        guard let c = (lamp.phase == .running ? glow.each[lamp.id]?.color ?? glow.color : nil) ?? lamp.color else { return Color(red: 1, green: 0.78, blue: 0.45) }
        return Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
    }

    private var status: String {
        guard included else { return "連動しない" }
        switch lamp.phase {
        case .badKey: return "ログインし直してください"
        case .failed: return "接続できません"
        case .connecting: return "接続中"
        case .running:
            guard let sent = lamp.stats.brightness, lamp.stats.updatesPerSecond >= 0.5 else { return "連動中" }
            return "送信 \(sent)%・毎秒\(Int(lamp.stats.updatesPerSecond.rounded()))回"
        case .idle:
            if !lamp.hasKey { return "ログインが必要" }
            return lamp.signal < -85 ? "電波が弱い" : "準備完了"
        }
    }

    private var sameModelCount: Int { model.lamps.filter { $0.model == lamp.model }.count }

    var body: some View {
        Button { model.toggle(lamp) } label: {
            VStack(spacing: 4) {
                LampFigure(model: lamp.model, brightness: lamp.phase == .running ? glow.each[lamp.id]?.brightness ?? glow.brightness : 0, color: color)
                    .frame(width: 180, height: 176, alignment: .bottom)
                    .padding(.bottom, 14)
                // 同じ機種が複数あるときだけ、見分けるための番号を付ける
                Text(lamp.model.name + (sameModelCount > 1 ? " \(lamp.mac.suffix(4))" : "")).font(.headline)
                Text(status).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .opacity(included ? 1 : 0.4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(included ? "クリックすると連動から外します" : "クリックすると連動させます")
        .accessibilityValue(status)
        .accessibilityAddTraits(included ? .isSelected : [])
    }
}

private struct SettingsPanel: View {
    @ObservedObject var model: AppModel
    @Binding var preferences: Preferences
    @Binding var test: LampTest
    @Binding var style: LampStyle
    @Binding var showsTiming: Bool

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 14) {
            choice("動かし方", selection: $model.drive) {
                Text("音量").tag(Drive.sound)
                Text("Ableton Link").tag(Drive.club)
                Text("テスト").tag(Drive.test)
            }
            if model.drive == .club { clubChoices } else {
            choice("命令の送り方", selection: $style) {
                Text("明るさ").tag(LampStyle.level)
                Text("明るさ＋色").tag(LampStyle.levelAndColor)
                Text("色だけ").tag(LampStyle.colorOnly)
            }
            choice("色", selection: $preferences.coloring) {
                Text("そのまま").tag(Coloring.keep)
                Text("音の高さ").tag(Coloring.pitch)
                Text("音が跳ねるたび").tag(Coloring.hit)
            }
            }
            if model.drive == .club {
            } else if test.isOn {
                choice("光り方", selection: $test.blinks) {
                    Text("点滅").tag(true)
                    Text("手動").tag(false)
                }
            } else {
                // ゲインを手で変えたときは、どちらも選ばれていない状態になる
                choice("反応する音", selection: Binding(
                    get: { Band.allCases.first { $0.gains == preferences.gains } },
                    set: { if let band = $0 { preferences.gains = band.gains } }
                )) {
                    Text("全体").tag(Band?.some(.all))
                    Text("低音だけ").tag(Band?.some(.bass))
                }
            }
            if !test.isOn { sourcePicker }
            if test.isOn, !test.blinks {
                slider("明るさ", value: $test.level, in: 0.01...1, label: percent(test.level))
            } else {
            slider("暗いとき", value: Binding(
                get: { preferences.darkest },
                set: { preferences.darkest = $0; preferences.brightest = max(preferences.brightest, $0 + 0.1) }
            ), in: 0.01...0.9, label: percent(preferences.darkest))
            slider("明るいとき", value: Binding(
                get: { preferences.brightest },
                set: { preferences.brightest = $0; preferences.darkest = min(preferences.darkest, $0 - 0.1) }
            ), in: 0.11...1, label: percent(preferences.brightest))
            }
            if test.isOn, test.blinks {
                slider("点滅の速さ", value: $test.hertz, in: 0.2...8, label: String(format: "%.1f回/秒", test.hertz))
            } else if model.drive == .club {
                slider("音とのずれ", value: $preferences.club.advance, in: -0.25...0.25, label: timing)
                GridRow {
                    Text("ランプの遅れ")
                    HStack {
                        Text(delays).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                        Spacer()
                        Button("目で合わせる") { showsTiming = true }.glassButton().controlSize(.small)
                            .disabled(!model.canStart && !model.isRunning)
                    }
                }
            } else if !test.isOn {
            slider("小さい音への反応", value: $preferences.sensitivity, in: 0...1, label: percent(preferences.sensitivity))
            slider("光の余韻", value: $preferences.release, in: 0.03...0.8, label: String(format: "%.2f秒", preferences.release))
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
    }

    private var timing: String {
        let ms = Int((preferences.club.advance * 1000).rounded())
        return ms == 0 ? "0ミリ秒" : "\(abs(ms))ms\(ms > 0 ? "早く" : "遅く")"
    }

    /// 通信の遅れは、動かしている間しか分からない
    private var delays: String {
        let lamps = model.calibratable
        guard lamps.contains(where: { preferences.delays[$0.mac] != nil || $0.stats.latency != nil }) else { return "自動" }
        return lamps.map { "\(Int((((preferences.delays[$0.mac] ?? 0) + ($0.stats.latency ?? 0.05)) * 1000).rounded()))" }.joined(separator: "・") + "ミリ秒"
    }

    @ViewBuilder private var clubChoices: some View {
        GridRow(alignment: .top) {
            Text("光り方").padding(.top, 5)
            VStack(alignment: .leading, spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(ClubPattern.Kind.allCases, id: \.self) { kind in
                        KindButton(kind: kind, isOn: preferences.club.kind == kind) { preferences.club.kind = kind }
                    }
                }
                Text(preferences.club.kind.explanation).font(.caption).foregroundStyle(.secondary)
            }
        }
        if [.flash, .fade].contains(preferences.club.kind) {
            choice("2台の動き", selection: $preferences.club.lights) {
                Text("一斉").tag(ClubPattern.Lights.together)
                Text("交互").tag(ClubPattern.Lights.alternate)
            }
            choice("速さ", selection: $preferences.club.flashes) {
                Text("2拍に1回").tag(0.5)
                Text("1拍に1回").tag(1.0)
                Text("1拍に2回").tag(2.0)
            }
        }
        choice("色", selection: $preferences.club.colors) {
            Text("そのまま").tag(ClubPattern.Colors.keep)
            Text("拍ごと").tag(ClubPattern.Colors.beat)
            Text("小節ごと").tag(ClubPattern.Colors.bar)
        }
    }

    private var sourcePicker: some View {
        GridRow {
            Text("反応する機器")
            Picker("反応する機器", selection: $preferences.source) {
                Text("すべての音").tag(AudioOutput?.none)
                ForEach(model.outputs) { Text($0.name).tag(AudioOutput?.some($0)) }
                // 外してある機器も、選んだことが分かるように残す
                if let source = preferences.source, !model.outputs.contains(source) {
                    Text("\(source.name)（未接続）").tag(AudioOutput?.some(source))
                }
            }.labelsHidden()
        }
    }

    private func choice<Value: Hashable>(_ title: String, selection: Binding<Value>, @ViewBuilder options: () -> some View) -> some View {
        GridRow {
            Text(title)
            Picker(title, selection: selection, content: options).pickerStyle(.segmented).labelsHidden()
        }
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, label: String) -> some View {
        GridRow {
            Text(title)
            HStack(spacing: 10) {
                Slider(value: value, in: range).accessibilityLabel(title).accessibilityValue(label)
                Text(label).foregroundStyle(.secondary).monospacedDigit().frame(width: 72, alignment: .trailing)
            }
        }
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
}

private extension ClubPattern.Kind {
    var name: String {
        switch self {
        case .auto: "おまかせ"
        case .flash: "点滅"
        case .fade: "余韻"
        case .rhythm: "はねる"
        case .duet: "かけあい"
        case .wave: "ゆらぎ"
        case .rainbow: "色めぐり"
        }
    }
    var explanation: String {
        switch self {
        case .auto: "ブレイクやドロップを聞き分けて、光り方を変えます"
        case .flash: "拍の頭でパッと光って消えます"
        case .fade: "拍の頭で光り、すっと消えます"
        case .rhythm: "3・3・2のリズムで、ランプを移りながら光ります"
        case .duet: "2拍ずつ、ランプが順番にたたみかけます"
        case .wave: "ランプの間を、光がゆっくり行き来します"
        case .rainbow: "光ったまま、色が流れます"
        }
    }
}

private struct KindButton: View {
    let kind: ClubPattern.Kind
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(kind.name).font(.callout.weight(isOn ? .semibold : .regular)).lineLimit(1)
                .frame(maxWidth: .infinity).padding(.vertical, 6)
                .background(isOn ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct LoginSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("SwitchBotにログイン").font(.title3.bold())
            Text("ランプの暗号キーを受け取るために、1回だけ使います。パスワードはSwitchBotのサーバーにだけ送り、保存しません。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 10) {
                TextField("メールアドレス", text: $email).textContentType(.username)
                SecureField("パスワード", text: $password).textContentType(.password)
            }.textFieldStyle(.roundedBorder).controlSize(.large).disabled(isWorking)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction).glassButton()
                Button("キーを受け取る") { submit() }.keyboardShortcut(.defaultAction).glassButton(prominent: true)
                    .disabled(email.isEmpty || password.isEmpty || isWorking)
            }
        }
        .padding(22).frame(width: 380)
    }

    private func submit() {
        isWorking = true
        error = nil
        Task {
            do {
                try await model.fetchKeys(email: email.trimmingCharacters(in: .whitespaces), password: password)
                password = ""
                dismiss()
            } catch { self.error = error.localizedDescription }
            isWorking = false
        }
    }
}
