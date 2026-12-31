import SwiftUI

struct FullRowDisclosure: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    configuration.label
                    Spacer(minLength: 4)
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.bold()).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? tr("Развёрнуто", "Expanded") : tr("Свёрнуто", "Collapsed"))
            if configuration.isExpanded { configuration.content }
        }
    }
}

struct LocalControls: View {
    let profiles: ProfileLibrary
    @State private var confirm = false
    @State private var checking = false
    @State private var status = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(tr("Проверить подпись Antigravity", "Verify Antigravity signature")) {
                checking = true
                Task {
                    defer { checking = false }
                    do {
                        let version = try await Task.detached {
                            _ = try ProxyTransport.signedGoogleExecutable()
                            let plist = ProxyTransport.appURL.appendingPathComponent("Contents/Info.plist")
                            let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
                            return (info as? [String: Any])?["CFBundleShortVersionString"] as? String ?? ""
                        }.value
                        failed = false
                        status = tr("Antigravity \(version) · подпись Google проверена", "Antigravity \(version) · Google signature verified")
                    } catch {
                        failed = true
                        status = error.localizedDescription
                    }
                }
            }.disabled(checking || !profiles.editable)
            if checking { ProgressView().controlSize(.small) }
            if !status.isEmpty {
                Text(status).font(.caption).foregroundStyle(failed ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button(role: .destructive) { confirm = true } label: {
                Label(tr("Удалить все профили с Mac…", "Remove all profiles from Mac…"), systemImage: "trash")
            }
            .buttonStyle(.borderless)
            .tint(.red)
            .disabled(!profiles.editable || checking)
        }
        .alert(tr("Удалить все профили?", "Remove all profiles?"), isPresented: $confirm) {
            Button(tr("Удалить с Mac", "Remove from Mac"), role: .destructive) {
                Task {
                    do {
                        try await profiles.eraseProfiles { scope in
                            try await VPSKeychain(scope: scope).deletePassword()
                            let store = ManagedProxyKeychain(scope: scope)
                            for kind in ManagedProxyKind.allCases { try await store.delete(kind) }
                        }
                    } catch {
                        failed = true
                        status = tr("Очистка не завершена. Часть паролей могла удалиться. Проверь Связку ключей и повтори.", "Cleanup incomplete. Some passwords may have been removed. Check Keychain and retry.")
                    }
                }
            }
            Button(tr("Отмена", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("Удалятся настройки подключения, исключения и записи профилей в Связке ключей. Файлы SSH, службы VPS и общие настройки приложения сохранятся. Отменить удаление нельзя.", "Connection settings, bypass rules and profile Keychain items will be erased. SSH files, VPS services and general app preferences will stay. This cannot be undone."))
        }
    }
}
