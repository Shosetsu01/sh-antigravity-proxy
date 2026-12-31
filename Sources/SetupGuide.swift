import SwiftUI

enum SetupStage: Int, CaseIterable {
    case route = 1, details, check

    var title: String {
        switch self {
        case .route: tr("Как пойдёт трафик", "How traffic is routed")
        case .details: tr("Настрой подключение", "Set up a connection")
        case .check: tr("Проверь маршрут", "Test the route")
        }
    }

    var explanation: String {
        switch self {
        case .route:
            tr("Лаунчер задаёт прокси для запущенного через него Antigravity. Остальные приложения сохраняют свои настройки. Локальные адреса и исключения идут напрямую. Некоторые дочерние программы могут игнорировать прокси.",
               "The launcher sets a proxy for Antigravity when you start it here. Other apps keep their settings. Local and excluded addresses connect directly. Some child processes can ignore proxy settings.")
        case .details:
            tr("Есть VPS? Укажи адрес, логин и пароль SSH или выбери ключ. Установка резервных протоколов необязательна.", "Have a VPS? Enter its address, SSH login and password or choose a key. Installing fallback protocols is optional.")
        case .check:
            tr("При подключении лаунчер проверяет HTTPS через прокси. Этот шаг не запускает редактор.", "The launcher checks HTTPS through the proxy when connecting. This step does not launch the editor.")
        }
    }
}

struct GuideHeader: View {
    let stage: SetupStage

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(tr("Шаг \(stage.rawValue) из 3", "Step \(stage.rawValue) of 3")).font(.caption.weight(.medium))
                ForEach(SetupStage.allCases, id: \.rawValue) { item in
                    Capsule().fill(item.rawValue <= stage.rawValue ? Color.accentColor : Color.secondary.opacity(0.18))
                        .frame(height: 4)
                }
            }
            Text(stage.title).font(.title3.bold())
            Text(stage.explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct GuideActions: View {
    let model: LauncherModel
    @Binding var stage: SetupStage?
    let finish: () -> Void

    var body: some View {
        HStack {
            Button(tr("Закрыть", "Close"), action: finish)
            Spacer()
            if stage != .route && model.proxyPort == nil {
                Button(tr("Назад", "Back")) { stage = stage == .check ? .details : .route }
                    .disabled(!model.canChangeProfile)
            }
            Group {
                if model.proxyPort != nil {
                    Button(tr("Готово", "Done"), action: finish)
                } else if model.reconnectProgress != nil {
                    Button(tr("Остановить", "Stop")) { model.cancelReconnect() }
                } else if stage == .check {
                    Button(tr("Подключить", "Connect")) { Task { await model.connect() } }
                        .disabled(!model.canConnect(password: model.ssh.password))
                } else {
                    Button(tr("Далее", "Next")) { stage = stage == .route ? .details : .check }
                        .disabled(stage == .details && !model.canConnect(password: model.ssh.password))
                }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("guide-next")
        }
    }
}
