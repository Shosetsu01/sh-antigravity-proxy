import AppKit
import Sparkle

extension LauncherModel {
    var updateBlocked: Bool {
        keepsLauncherOpen || isBusy || isInstalling || isUpdatingPasswordStorage
            || proxyPort != nil || reconnectProgress != nil
    }
}

// One driver owns the entire check, including the user's decision and the final relaunch.
@MainActor
final class ReleaseCheck: NSObject, ObservableObject, SPUUserDriver {
    @Published private(set) var available: String?
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    @Published private(set) var installing = false
    @Published private(set) var failed = false
    private var updater: SPUUpdater?
    private var choice: ((SPUUserUpdateChoice) -> Void)?
    private var blocked: () -> Bool = { true }

    func check() {
        guard !busy, available == nil else { return }
        failed = false
        if updater == nil {
            let engine = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: nil)
            do {
                try engine.start()
                updater = engine
            } catch {
                report(error)
                return
            }
        }
        guard let updater, updater.canCheckForUpdates else { return }
        busy = true
        status = "Проверяю обновления…"
        updater.checkForUpdates()
    }

    func install(whenBlocked: @escaping () -> Bool) {
        guard !whenBlocked(), let reply = choice else { return }
        blocked = whenBlocked
        choice = nil
        available = nil
        installing = true
        busy = true
        status = "Подготовка обновления…"
        reply(.install)
    }

    func postpone() {
        guard let reply = choice else { return }
        choice = nil
        available = nil
        status = "Установка отложена"
        reply(.dismiss)
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        available = item.displayVersionString
        status = "Доступно обновление"
        busy = false
        choice = reply
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        status = "Установлена актуальная версия"
        acknowledgement()
    }

    private func report(_ error: Error) {
        let issue = error as NSError
        status = "Ошибка обновления (\(issue.code)). \(issue.localizedDescription)"
        failed = true
        busy = false
        installing = false
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        report(error)
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) { status = "Загружаю обновление…" }
    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) {}
    func showDownloadDidReceiveData(ofLength length: UInt64) {}
    func showDownloadDidStartExtractingUpdate() { status = "Проверяю и распаковываю…" }
    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard installing, !blocked() else {
            status = "Заверши активную сессию и повтори обновление."
            failed = true
            reply(.skip)
            return
        }
        status = "Перезапускаю приложение…"
        reply(.install)
    }

    func showInstallingUpdate(withApplicationTerminated terminated: Bool,
                              retryTerminatingApplication retry: @escaping () -> Void) {
        status = "Устанавливаю обновление…"
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        choice = nil
        available = nil
        busy = false
        installing = false
        blocked = { true }
    }
}
