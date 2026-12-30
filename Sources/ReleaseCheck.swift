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

    private var checkedAtStartup = false

    func checkAtStartup() {
        guard !checkedAtStartup else { return }
        checkedAtStartup = true
        check()
    }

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
        status = tr("Проверяю обновления…", "Checking for updates…")
        updater.checkForUpdates()
    }

    func install(whenBlocked: @escaping () -> Bool) {
        guard !whenBlocked(), let reply = choice else { return }
        blocked = whenBlocked
        choice = nil
        available = nil
        installing = true
        busy = true
        status = tr("Подготовка обновления…", "Preparing update…")
        reply(.install)
    }

    func postpone() {
        guard let reply = choice else { return }
        choice = nil
        available = nil
        status = tr("Установка отложена", "Installation postponed")
        reply(.dismiss)
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        available = item.displayVersionString
        status = tr("Доступно обновление", "Update available")
        busy = false
        choice = reply
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        status = tr("Установлена актуальная версия", "You’re up to date")
        acknowledgement()
    }

    private func report(_ error: Error) {
        let issue = error as NSError
        let detail = Self.updateErrorDetail(issue)
        status = tr("Ошибка обновления (\(issue.code)). \(detail)", "Update error (\(issue.code)). \(detail)")
        failed = true
        busy = false
        installing = false
    }

    // Sparkle's descriptions follow the OS language, which may differ from the launcher.
    private static func updateErrorDetail(_ issue: NSError) -> String {
        guard issue.domain == SUSparkleErrorDomain else { return issue.localizedDescription }
        switch issue.code {
        case 1000:
            return tr("Не удалось прочитать или проверить список обновлений.",
                      "Could not read or verify the update feed.")
        case 1002, 2001:
            return tr("Не удалось загрузить обновление. Проверь доступ к GitHub.",
                      "Could not download the update. Check your connection to GitHub.")
        case 1003:
            return tr("Перенеси приложение из DMG в «Программы» и открой его оттуда.",
                      "Move the app from the DMG to Applications and open it there.")
        case 3000:
            return tr("Не удалось распаковать обновление.", "Could not extract the update.")
        case 3001, 3002, 4009:
            return tr("Обновление не прошло проверку.", "Update verification failed.")
        case 4004:
            return tr("Не удалось перезапустить приложение.", "Could not relaunch the app.")
        case 4005:
            return tr("Не удалось проверить или установить обновление.",
                      "Could not verify or install the update.")
        case 4012:
            return tr("Нет прав на замену приложения.", "Permission denied when replacing the app.")
        default:
            return issue.localizedDescription
        }
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        report(error)
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) { status = tr("Загружаю обновление…", "Downloading update…") }
    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) {}
    func showDownloadDidReceiveData(ofLength length: UInt64) {}
    func showDownloadDidStartExtractingUpdate() { status = tr("Проверяю и распаковываю…", "Verifying and extracting…") }
    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard installing, !blocked() else {
            status = tr("Заверши активную сессию и повтори обновление.", "End the active session and retry the update.")
            failed = true
            reply(.skip)
            return
        }
        status = tr("Перезапускаю приложение…", "Relaunching…")
        reply(.install)
    }

    func showInstallingUpdate(withApplicationTerminated terminated: Bool,
                              retryTerminatingApplication retry: @escaping () -> Void) {
        status = tr("Устанавливаю обновление…", "Installing update…")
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
