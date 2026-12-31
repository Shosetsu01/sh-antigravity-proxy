import AppKit
import SwiftUI

extension LauncherModel {
    var menuRoute: String {
        guard proxyPort != nil, let activeMode else {
            return tr("Нет активного маршрута", "No active route")
        }
        let transport: String = switch activeMode {
        case .password, .key: "SSH"
        case .local: "SOCKS5"
        case .hysteria, .shadowsocks: activeMode.title
        }
        let role: String
        if !usingFallback {
            role = tr("Основной", "Primary")
        } else if let index = configuredFallbackOrder.firstIndex(of: activeMode) {
            role = tr("Резерв \(index + 1)", "Fallback \(index + 1)")
        } else {
            role = tr("Резерв", "Fallback")
        }
        return role + " · " + transport
    }

    var menuState: MenuState {
        if waitingForNetwork || startupPending { return .offline }
        if reconnectProgress != nil || connectionPhase != nil { return .connecting }
        if interruption != nil || connectionError != nil { return .failed }
        return proxyPort == nil ? .idle : .connected
    }
}

struct LauncherMenu: View {
    let model: LauncherModel
    let profileName: String
    @ObservedObject var updates: ReleaseCheck
    let openLauncher: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Label(tr("Профиль", "Profile"), systemImage: "person.crop.circle")
                    .foregroundStyle(.secondary).fixedSize().accessibilityHidden(true)
                Text(profileName).lineLimit(1).truncationMode(.middle).fontWeight(.semibold)
                    .help(profileName)
                    .accessibilityLabel(Text(verbatim: tr("Профиль", "Profile") + " · " + profileName))
                    .accessibilityIdentifier("menu-profile")
                Spacer(minLength: 0)
            }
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
