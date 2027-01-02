import ServiceManagement
import SwiftUI

struct StartupSettings: View {
    @Bindable var model: LauncherModel
    @Environment(\.scenePhase) private var phase
    @State private var status = SMAppService.mainApp.status
    @State private var changing = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            SettingsSwitch(tr("Открывать лаунчер при входе в macOS", "Open launcher at login"),
                   isOn: Binding(get: { status == .enabled || status == .requiresApproval }, set: changeLogin))
                .disabled(changing)
            if status == .requiresApproval || failure != nil {
                Text(failure ?? tr("Разреши запуск в настройках macOS.", "Allow the launcher in macOS Settings."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(tr("Открыть объекты входа", "Open Login Items")) { SMAppService.openSystemSettingsLoginItems() }
            }
            SettingsSwitch(tr("Запуск в один клик", "One-click launch"), isOn: $model.oneClick)
                .disabled(model.isBusy || model.reconnectProgress != nil)
                .accessibilityIdentifier("one-click")
            if model.oneClick {
                Text(tr("Открой SH Gravity Proxy из Dock. После проверки профиля и маршрута откроется Antigravity, а окно лаунчера скроется. При автозапуске лаунчера редактор откроется и при входе в macOS.", "Open SH Gravity Proxy from the Dock. After checking the profile and route, it opens Antigravity and hides this window. Opening the launcher at login also starts the editor."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                SettingsSwitch(tr("Подключаться при запуске лаунчера", "Connect when the launcher opens"), isOn: $model.connectAtStartup)
                    .accessibilityIdentifier("connect-at-startup")
                if model.connectAtStartup {
                    Text(tr("Используется последний проверенный основной профиль. После изменения адреса подключись вручную.", "Uses the last verified primary profile. Connect manually after changing the address."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                SettingsSwitch(tr("Запускать Antigravity после подключения", "Launch Antigravity after connecting"), isOn: $model.quickLaunch)
                    .disabled(model.isBusy || model.reconnectProgress != nil)
                    .accessibilityIdentifier("quick-launch")
                SettingsSwitch(tr("Скрывать окно после запуска Antigravity", "Hide window after launching Antigravity"), isOn: $model.hideAfterLaunch)
            }
            SettingsSwitch(tr("Закрывать лаунчер вместе с Antigravity", "Quit launcher when Antigravity quits"), isOn: $model.quitOnExit)
                .accessibilityIdentifier("quit-on-exit")
            if !model.quitOnExit {
                SettingsSwitch(tr("Отключать прокси при выходе из Antigravity", "Disconnect proxy when Antigravity quits"), isOn: $model.disconnectOnExit)
                    .accessibilityIdentifier("disconnect-on-exit")
            }
        }
        .onChange(of: phase) { _, value in
            if value == .active { status = SMAppService.mainApp.status }
        }
    }

    private func changeLogin(_ enabled: Bool) {
        guard !changing else { return }
        changing = true
        failure = nil
        Task { @MainActor in
            defer { status = SMAppService.mainApp.status; changing = false }
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
            } catch {
                failure = tr("Не удалось изменить автозапуск. Проверь установку в «Программах» и настройки macOS.",
                             "Could not change login settings. Check the installation in Applications and macOS Settings.")
            }
        }
    }
}

struct SettingsSwitch: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    }
}
