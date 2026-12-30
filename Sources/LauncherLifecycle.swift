import AppKit
import SwiftUI
import UserNotifications

@MainActor
final class LauncherLifecycle: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static let lossCategory = "proxy-loss"
    private static let reconnectAction = "reconnect-proxy"
    weak var model: LauncherModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = UNUserNotificationCenter.current()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        center.delegate = self
        Self.registerNotificationActions()
    }

    @objc func didWake(_ notification: Notification) {
        model?.scheduleWakeCheck()
    }

    static func registerNotificationActions() {
        let center = UNUserNotificationCenter.current()
        let reconnect = UNNotificationAction(identifier: Self.reconnectAction, title: tr("Переподключить", "Reconnect"), options: .foreground)
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.lossCategory, actions: [reconnect],
                                                                  intentIdentifiers: [], options: [])])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        await handleNotification(action)
    }

    private func handleNotification(_ action: String) async {
        guard let model, model.interruption != nil else { return }
        NSApp.activate()
        NSApp.windows.first(where: \.canBecomeMain)?.makeKeyAndOrderFront(nil)
        if action == Self.reconnectAction {
            if model.canConnect(password: "") { await model.connect() }
            else if !model.isBusy { model.notice = tr("Проверь данные подключения и нажми «Переподключить».", "Check your connection details and click Reconnect.") }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.keepsLauncherOpen || model.isInstalling else { return .terminateNow }
        model.notice = model.isInstalling ? tr("Дождись завершения настройки сервера.", "Wait for server setup to finish.") : tr("Сначала закрой Antigravity кнопкой в этом окне.", "First close Antigravity using the button in this window.")
        sender.activate()
        sender.windows.first(where: \.canBecomeMain)?.makeKeyAndOrderFront(nil)
        return .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        model?.cancelReconnect()
        model?.stopOwnedProxy()
    }
}

struct LauncherWindowGuard: NSViewRepresentable {
    let locked: Bool

    final class GuardView: NSView {
        var locked = false { didSet { updateWindow() } }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateWindow() }
        private func updateWindow() {
            guard let window, window.styleMask.contains(.closable) == locked else { return }
            if locked { window.styleMask.remove(.closable) } else { window.styleMask.insert(.closable) }
        }
    }

    func makeNSView(context: Context) -> GuardView { GuardView() }
    func updateNSView(_ view: GuardView, context: Context) { view.locked = locked }
}

struct LauncherDismissBehavior: ViewModifier {
    let locked: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 15, *) { content.windowDismissBehavior(locked ? .disabled : .automatic) }
        else { content.background(LauncherWindowGuard(locked: locked)) }
    }
}
