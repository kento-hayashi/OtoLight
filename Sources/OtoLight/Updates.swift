import Sparkle
import SwiftUI

/// 新しい版を探して、入れ替えるかを聞く（Sparkle）。
@MainActor final class Updates: NSObject, ObservableObject, SPUStandardUserDriverDelegate {
    /// 見つかったが、ランプを動かしている最中なのでまだ聞いていない版
    @Published private(set) var waiting: String?
    private var controller: SPUStandardUpdaterController?
    private let isBusy: @MainActor () -> Bool

    /// - Parameter isBusy: trueの間は画面を割り込ませず、`waiting` に入れるだけにする（DJの最中に出さないため）
    init(isBusy: @escaping @MainActor () -> Bool) {
        self.isBusy = isBusy
        super.init()
        // 公開鍵を入れずに作った開発用のアプリとテストでは、何もしない
        guard Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
    }

    /// 見た目の確認用
    init(waiting: String) {
        isBusy = { true }
        super.init()
        self.waiting = waiting
    }

    var isAvailable: Bool { controller != nil }

    /// 待たせている版があれば、その画面を出す。
    func check() { controller?.checkForUpdates(nil) }

    // MARK: SPUStandardUserDriverDelegate（すべてメインスレッドで呼ばれる）

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        MainActor.assumeIsolated { !isBusy() }
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        let version = update.displayVersionString
        MainActor.assumeIsolated { waiting = handleShowingUpdate ? nil : version }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { waiting = nil }
    }
}
