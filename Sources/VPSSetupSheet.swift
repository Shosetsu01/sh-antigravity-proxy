import SwiftUI
import UniformTypeIdentifiers

struct SSHLoginFields: View {
    @Bindable var model: LauncherModel
    let mode: LauncherModel.Mode
    @Binding var draft: SSHDraft
    @Binding var choosingKey: Bool
    var showRememberPassword = true

    @ViewBuilder var body: some View {
        if mode == .password {
            passwordFields
        } else {
            keyFields
        }
    }

    private var passwordFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                labeledInput(tr("IP или домен сервера", "Server IP or domain")) {
                    TextField(tr("Например, 203.0.113.10", "Example: 203.0.113.10"), text: $draft.sshAddress)
                }
                labeledInput(tr("Порт SSH", "SSH port")) {
                    TextField("22", text: $draft.sshPort)
                }
                .frame(width: 82)
            }

            labeledInput(tr("Логин VPS", "VPS username")) {
                TextField(tr("Например, root", "Example: root"), text: $draft.sshLogin)
            }
            labeledInput(tr("Пароль VPS", "VPS password")) {
                SecureField(
                    model.hasSavedPassword(for: draft) ? tr("Сохранён в Связке ключей", "Saved in Keychain") : tr("Пароль для входа на сервер", "Server password"),
                    text: $draft.password
                )
            }
            if showRememberPassword {
                Toggle(
                    tr("Запоминать пароль в Связке ключей", "Remember password in Keychain"),
                    isOn: Binding(get: { model.rememberPassword }, set: model.setRememberPassword)
                )
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(tr("Выключи, чтобы удалить сохранённый пароль.", "Turn off to delete the saved password."))
            }

            if let error = draft.passwordFormError {
                Text(error).font(.callout).foregroundStyle(.red)
            } else if !draft.password.isEmpty && !ProxyTransport.validSSHPassword(draft.password) {
                Text(tr("Вставь пароль одной строкой.", "Paste the password on one line.")).font(.callout).foregroundStyle(.red)
            }
        }
    }

    private var keyFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            labeledInput(tr("SSH-профиль или адрес", "SSH profile or address")) {
                TextField(tr("Например, my-vps или root@203.0.113.10", "Example: my-vps or root@203.0.113.10"), text: $draft.sshProfile)
            }
            if let key = draft.sshKey {
                HStack {
                    Button(tr("Выбрать SSH-ключ…", "Choose SSH key…")) { choosingKey = true }
                    Text(key.lastPathComponent).font(.callout).lineLimit(1)
                    Button(tr("Убрать", "Remove")) { draft.sshKey = nil }
                }
            } else {
                Button(tr("Выбрать SSH-ключ…", "Choose SSH key…")) { choosingKey = true }
                    .help(tr("Ключ можно также взять из ssh-agent или SSH-профиля.", "You can also use a key from ssh-agent or an SSH profile."))
            }
        }
    }

    private func labeledInput<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.medium)).accessibilityHidden(true)
            content().accessibilityLabel(Text(title))
        }
    }
}

struct VPSSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: LauncherModel
    let kind: ManagedProxyKind
    let operation: VPSInstaller.Operation
    @State private var sshMode: LauncherModel.Mode
    @State private var draft: SSHDraft
    @State private var port: String
    @State private var choosingKey = false
    @State private var showingHelp = false
    @State private var preparing = false
    @State private var executing = false
    @State private var started = false
    @State private var loadingRemovalProfile = true

    init(model: LauncherModel, kind: ManagedProxyKind,
         operation: VPSInstaller.Operation = .install) {
        self.model = model
        self.kind = kind
        self.operation = operation
        _sshMode = State(initialValue: model.mode == .key ? .key : .password)
        _draft = State(initialValue: model.ssh)
        _port = State(initialValue: operation == .remove ? "" : String(VPSInstaller.defaultPort(for: kind)))
    }

    private var isRemoval: Bool { operation == .remove }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if started {
                        operationProgress
                    } else if let installation = model.installation {
                        scriptPreview(installation.script, target: installation.target, port: installation.port)
                    } else {
                        serverFields
                    }
                    if let error = model.installationError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("vps-setup-error")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
            Divider()
            footer
        }
        .frame(minWidth: 340, idealWidth: 510, maxWidth: 560, minHeight: 340, idealHeight: 430, maxHeight: 510)
        .background(FieldFocusDismissal())
        .onChange(of: sshMode) { _, _ in draft.password = "" }
        .interactiveDismissDisabled(preparing || executing)
        .task {
            guard isRemoval else { return }
            if let storedPort = await model.configuredProxyPort(for: kind) {
                port = String(storedPort)
            }
            loadingRemovalProfile = false
        }
        .fileImporter(isPresented: $choosingKey, allowedContentTypes: [.data]) { result in
            if case .success(let file) = result { draft.sshKey = file }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: isRemoval ? "trash" : "server.rack")
                .font(.title2.weight(.medium))
                .foregroundStyle(isRemoval ? Color.red : Color.accentColor)
                .frame(width: 38, height: 38)
                .background((isRemoval ? Color.red : Color.accentColor).opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title).font(.title3.weight(.semibold))
                Text(isRemoval ? tr("Удаление прокси с VPS", "Remove proxy from VPS") : tr("Настройка прокси на VPS", "Set up proxy on VPS"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button {
                showingHelp.toggle()
            } label: {
                Image(systemName: "questionmark.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(tr("Что изменится на VPS", "Changes on the VPS"))
            .help(tr("Что изменится на VPS", "Changes on the VPS"))
            .popover(isPresented: $showingHelp) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("Что изменится на VPS", "Changes on the VPS")).font(.headline)
                    if isRemoval {
                        Text(tr("Лаунчер сверит сервер, порт, отпечаток ключа и файлы службы. После удаления локальный профиль исчезнет из очереди резерва.", "The launcher checks the server, port, key fingerprint and service files. Removal also takes the local profile out of the fallback list."))
                    } else {
                        Text(tr("Лаунчер проверит сервер и выбранный порт, скачает прокси с проверкой SHA‑256, создаст ключ и запустит отдельную службу systemd.", "The launcher checks the server and port, downloads the proxy, verifies SHA-256, creates a key and starts a dedicated systemd service."))
                    }
                    Text(tr("Поддерживаются Ubuntu 22.04 и 24.04 с systemd. Войди как root или используй учётную запись с sudo без запроса пароля.", "Requires Ubuntu 22.04 or 24.04 with systemd. Sign in as root or use an account with passwordless sudo."))
                    if !isRemoval {
                        Text(tr("Если правила VPS или панели хостинга закрывают входящий порт, открой выбранный порт \(protocolTransport). Лаунчер сам правила доступа не меняет.", "If your VPS or hosting firewall blocks incoming connections, open the selected \(protocolTransport) port. The launcher leaves firewall rules unchanged."))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding(14)
            }
        }
        .padding(16)
    }

    private var serverFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(tr("Доступ к VPS", "VPS access"), selection: $sshMode) {
                Text(tr("Пароль VPS", "VPS password")).tag(LauncherModel.Mode.password)
                Text(tr("SSH-ключ или профиль", "SSH key or profile")).tag(LauncherModel.Mode.key)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel(tr("Доступ к VPS", "VPS access"))
            Text(tr("Ubuntu 22.04 или 24.04. Нужен вход как root или доступ к sudo без запроса пароля.", "Ubuntu 22.04 or 24.04. Sign in as root or use passwordless sudo."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SSHLoginFields(model: model, mode: sshMode, draft: $draft, choosingKey: $choosingKey, showRememberPassword: false)
            Divider()
            HStack {
                Text(tr("Порт прокси · \(protocolTransport)", "Proxy port · \(protocolTransport)")).font(.callout)
                Spacer(minLength: 4)
                if isRemoval {
                    if loadingRemovalProfile {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(port.isEmpty ? tr("Профиль недоступен", "Profile unavailable") : port)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    TextField(tr("Порт прокси", "Proxy port"), text: $port)
                        .labelsHidden()
                        .accessibilityLabel(tr("Порт прокси", "Proxy port"))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                }
            }
        }
        .disabled(preparing)
    }

    private var protocolTransport: String { kind == .shadowsocks ? "TCP" : "UDP" }

    private func scriptPreview(_ script: String, target: String, port: UInt16) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(isRemoval ? tr("Проверь перед удалением", "Review before removal") : tr("Проверь перед запуском", "Review before running")).font(.headline)
            Label(target, systemImage: "server.rack")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Text(tr("Порт \(port)/\(protocolTransport). Лаунчер запустит приведённый скрипт через /bin/bash с правами root.", "Port \(port)/\(protocolTransport). The launcher will run the script below as root using /bin/bash."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isRemoval {
                Label(tr("Служба \(kind.title) на этом VPS остановится, а созданные для неё файлы будут удалены.", "The \(kind.title) service will stop on this VPS and its files will be removed."),
                      systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(tr("Аргументы: \(kind.rawValue) \(port)\(isRemoval ? " <отпечаток ключа>" : "")", "Arguments: \(kind.rawValue) \(port)\(isRemoval ? " <key fingerprint>" : "")"))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: script)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(10)
            }
            .frame(height: 182)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
            .accessibilityLabel(isRemoval ? tr("Скрипт удаления с VPS", "VPS removal script") : tr("Скрипт установки на VPS", "VPS setup script"))
        }
    }

    private var operationProgress: some View {
        VStack(alignment: .leading, spacing: 10) {
            if executing || model.isInstalling {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(isRemoval ? tr("Удаляем \(kind.title)…", "Removing \(kind.title)…") : tr("Настраиваем \(kind.title)…", "Setting up \(kind.title)…")).font(.headline)
                }
            } else if model.installationError == nil {
                Label(isRemoval ? tr("Прокси удалён", "Proxy removed") : tr("Сервис запущен", "Service running"), systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(Color.green)
            } else {
                Text(isRemoval ? tr("Удаление не завершилось", "Removal incomplete") : tr("Настройка остановлена", "Setup stopped")).font(.headline)
            }
            ForEach(Array(model.installationProgress.enumerated()), id: \.offset) { _, step in
                Label(step, systemImage: "circle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("vps-setup-progress")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if !started && model.installation != nil {
                Button(tr("Назад", "Back")) { model.dismissInstallation() }
            }
            if started, !executing, !model.isInstalling, model.installationError != nil {
                Button(tr("Изменить параметры", "Edit settings")) {
                    model.dismissInstallation()
                    started = false
                }
            }
            Spacer(minLength: 4)
            if started {
                Button(tr("Закрыть", "Close")) { dismiss() }
                    .disabled(executing || model.isInstalling)
            } else {
                Button(tr("Отмена", "Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(preparing)
                if model.installation == nil {
                    Button(tr("Показать скрипт", "Show script"), action: prepare)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(preparing || (isRemoval && (loadingRemovalProfile || port.isEmpty)))
                        .accessibilityIdentifier("preview-vps-setup")
                } else if isRemoval {
                    Button(tr("Удалить с VPS", "Remove from VPS"), role: .destructive, action: execute)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("confirm-vps-removal")
                } else {
                    Button(tr("Выполнить на VPS", "Run on VPS"), action: execute)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("confirm-vps-setup")
                }
            }
        }
        .padding(14)
    }

    private func prepare() {
        preparing = true
        Task {
            defer { preparing = false }
            await model.prepareInstallation(kind: kind, port: port, sshMode: sshMode, draft: draft, operation: operation)
        }
    }

    private func execute() {
        guard model.installation?.operation == operation, !executing else { return }
        started = true
        executing = true
        draft.password = ""
        Task {
            defer { executing = false }
            await model.executePreparedVPSAction()
        }
    }
}
