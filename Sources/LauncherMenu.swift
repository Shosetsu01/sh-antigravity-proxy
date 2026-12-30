import AppKit
import SwiftUI

extension LauncherModel {
    var menuSymbol: String {
        if waitingForNetwork || startupPending { return "wifi.slash" }
        if reconnectProgress != nil || connectionPhase != nil { return "arrow.triangle.2.circlepath" }
        if interruption != nil || connectionError != nil { return "exclamationmark.triangle.fill" }
        return proxyPort == nil ? "shield" : "checkmark.shield.fill"
    }
}

struct LauncherMenu: View {
    let model: LauncherModel
    @ObservedObject var updates: ReleaseCheck
    let openLauncher: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            ConnectionStatusCard(model: model, compact: true)
            LauncherActions(model: model)
                .disabled(updates.installing || model.isInstalling || NSApp.modalWindow != nil
                          || NSApp.windows.contains { $0.attachedSheet != nil })
            Divider()
            HStack {
                Button(action: openLauncher) {
                    Label(tr("Открыть лаунчер", "Open launcher"), systemImage: "macwindow")
                }
                .accessibilityIdentifier("open-launcher")
                Spacer()
                Button(tr("Выйти", "Quit")) { NSApp.terminate(nil) }
                    .disabled(updates.installing)
                    .accessibilityIdentifier("quit-launcher")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 360)
    }
}
