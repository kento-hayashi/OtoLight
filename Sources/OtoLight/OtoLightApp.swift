import SwiftUI

@main struct OtoLightApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("OtoLight", id: "main") {
            ContentView(model: delegate.model, updates: delegate.updates).onAppear { delegate.model.activate() }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("アップデートを確認…") { delegate.updates.check() }.disabled(!delegate.updates.isAvailable)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel.make()
    private(set) lazy var updates = Updates { [model] in model.isRunning || model.isStopping }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// ランプを元の明るさに戻してから終了する。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.isRunning || model.isStopping else { return .terminateNow }
        model.stop { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}
