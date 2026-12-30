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
        alert.messageText = "Первое подключение к серверу"
        let details = prompt.split(separator: "\n").dropLast().joined(separator: "\n")
        alert.informativeText = "Сверь отпечаток с панелью хостинга или консолью VPS.\n\n\(details)"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Отпечаток совпадает").keyEquivalent = ""
        alert.addButton(withTitle: "Отмена")
        app.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return EXIT_FAILURE }
        print("yes")
        return EXIT_SUCCESS
    }
}

struct ProxyLauncherApp: App {
    @NSApplicationDelegateAdaptor(LauncherLifecycle.self) private var lifecycle
    @State private var model = LauncherModel()

    var body: some Scene {
        Window("Antigravity Proxy", id: "launcher") {
            LauncherView(model: model)
                .modifier(LauncherDismissBehavior(locked: model.keepsLauncherOpen || model.isInstalling))
                .onAppear {
                    lifecycle.model = model
                    model.startMonitoring()
                }
        }
        .defaultPosition(.center)
        .defaultSize(width: 480, height: 510)
        .windowResizability(.contentMinSize)
    }
}
