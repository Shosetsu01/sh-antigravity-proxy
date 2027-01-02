import AppKit
import Darwin
import SwiftUI

@main
enum LauncherEntry {
    @MainActor
    static func main() {
        switch CommandLine.arguments.dropFirst().first {
        case ManagedTransport.supervisorArgument:
            exit(ManagedTransport.supervise(arguments: Array(CommandLine.arguments.dropFirst(2))))
        case ManagedClient.supervisorArgument:
            guard let bootstrap = Bundle.main.executableURL else { exit(EXIT_FAILURE) }
            exit(ManagedClient.supervise(bootstrap: bootstrap, arguments: Array(CommandLine.arguments.dropFirst(2))))
        case ManagedClient.executeArgument:
            exit(ManagedClient.executeAfterRelease(arguments: Array(CommandLine.arguments.dropFirst(2)), executable: ProxyTransport.signedGoogleExecutable))
        default: break
        }
        if ProcessInfo.processInfo.environment[ProxyTransport.askpassMode] == "1" {
            exit(SSHPasswordPrompt.run())
        }
        ProxyLauncherApp.main()
    }
}

@MainActor
private enum SSHPasswordPrompt {
    static func run() -> Int32 {
        guard CommandLine.arguments.count == 2,
              let prompt = CommandLine.arguments.last,
              let challenge = ProxyTransport.SSHChallenge(prompt) else { return EXIT_FAILURE }

        if challenge == .password {
            guard let password = try? ProxyTransport.readSSHPassword(from: .standardInput) else { return EXIT_FAILURE }
            print(password)
            return EXIT_SUCCESS
        }

        // Убираем диалог, если SSH завершился до ответа пользователя.
        let sshPID = getppid()
        guard sshPID > 1 else { return EXIT_FAILURE }
        let sshExit = DispatchSource.makeProcessSource(identifier: sshPID, eventMask: .exit, queue: .global())
        sshExit.setEventHandler { _exit(EXIT_FAILURE) }
        sshExit.activate()
        defer { sshExit.cancel() }
        guard getppid() == sshPID else { return EXIT_FAILURE }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let alert = NSAlert()
        alert.messageText = tr("Первое подключение к серверу", "First connection to this server")
        let details = prompt.split(separator: "\n").dropLast().joined(separator: "\n")
        alert.informativeText = tr("Сверь отпечаток с панелью хостинга или консолью VPS.\n\n\(details)", "Compare the fingerprint with the one in your hosting panel or VPS console.\n\n\(details)")
        alert.alertStyle = .warning
        alert.addButton(withTitle: tr("Отпечаток совпадает", "Fingerprint matches")).keyEquivalent = ""
        alert.addButton(withTitle: tr("Отмена", "Cancel"))
        app.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return EXIT_FAILURE }
        print("yes")
        return EXIT_SUCCESS
    }
}

struct ProxyLauncherApp: App {
    @NSApplicationDelegateAdaptor(LauncherLifecycle.self) private var lifecycle
    @State private var profiles = ProfileLibrary()
    private var model: LauncherModel { profiles.model }
    @StateObject private var updates = ReleaseCheck()
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window(Text(verbatim: LauncherVersion.title), id: "launcher") {
            LauncherView(model: model, updates: updates, profiles: profiles)
                .environment(\.locale, AppLanguage.shared.locale)
                .onChange(of: AppLanguage.shared.selection) { _, _ in
                    LauncherLifecycle.registerNotificationActions()
                }
                .modifier(LauncherDismissBehavior(locked: model.isInstalling || updates.installing))
                .onAppear {
                    lifecycle.updates = updates
                    lifecycle.openLauncher = { [openWindow] in openWindow(id: "launcher") }
                    profiles.didActivate = { [weak lifecycle = lifecycle, dismissWindow] current in
                        lifecycle?.model = current
                        current.hideLauncher = { dismissWindow(id: "launcher") }
                        current.startMonitoring()
                    }
                    profiles.didActivate?(model)
                    Task { [model] in await model.runStartup() }
                }
                .id(profiles.modelID)
        }
        .defaultPosition(.center)
        .defaultSize(width: 480, height: 510)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            LauncherMenu(model: model, profileName: profiles.selectedTitle, updates: updates) {
                lifecycle.showLauncher()
            }
            .environment(\.locale, AppLanguage.shared.locale)
        } label: {
            let state = model.menuState
            Image(nsImage: state.icon)
                .renderingMode(.template)
                .accessibilityLabel(Text(verbatim: LauncherVersion.name))
                .accessibilityValue(state.title)
                .help(LauncherVersion.name + " · " + state.title)
        }
        .menuBarExtraStyle(.window)
    }
}
