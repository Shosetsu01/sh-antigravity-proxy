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
                labeledInput("IP или домен сервера") {
                    TextField("Например, 203.0.113.10", text: $draft.sshAddress)
                }
                labeledInput("Порт SSH") {
                    TextField("22", text: $draft.sshPort)
                }
                .frame(width: 82)
            }

            labeledInput("Логин VPS") {
                TextField("Например, root", text: $draft.sshLogin)
            }
            labeledInput("Пароль VPS") {
                SecureField(
                    model.hasSavedPassword(for: draft) ? "Сохранён в Связке ключей" : "Пароль для входа на сервер",
                    text: $draft.password
                )
            }
            if showRememberPassword {
                Toggle(
                    "Запоминать пароль в Связке ключей",
                    isOn: Binding(get: { model.rememberPassword }, set: model.setRememberPassword)
                )
                .toggleStyle(.switch)
                .controlSize(.small)
                .help("Выключи, чтобы удалить сохранённый пароль.")
            }

            if let error = draft.passwordFormError {
                Text(error).font(.callout).foregroundStyle(.red)
            } else if !draft.password.isEmpty && !ProxyTransport.validSSHPassword(draft.password) {
                Text("Вставь пароль одной строкой.").font(.callout).foregroundStyle(.red)
            }
        }
    }

    private var keyFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            labeledInput("SSH-профиль или адрес") {
                TextField("Например, my-vps или root@203.0.113.10", text: $draft.sshProfile)
            }
            if let key = draft.sshKey {
                HStack {
                    Button("Выбрать SSH-ключ…") { choosingKey = true }
                    Text(key.lastPathComponent).font(.callout).lineLimit(1)
                    Button("Убрать") { draft.sshKey = nil }
                }
            } else {
                Button("Выбрать SSH-ключ…") { choosingKey = true }
                    .help("Ключ можно также взять из ssh-agent или SSH-профиля.")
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
                Text(isRemoval ? "Удаление прокси с VPS" : "Настройка прокси на VPS")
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
            .accessibilityLabel("Что изменится на VPS")
            .help("Что изменится на VPS")
            .popover(isPresented: $showingHelp) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Что изменится на VPS").font(.headline)
                    if isRemoval {
                        Text("Лаунчер сверит сервер, порт, отпечаток ключа и файлы службы. После удаления локальный профиль исчезнет из очереди резерва.")
                    } else {
                        Text("Лаунчер проверит сервер и выбранный порт, скачает прокси с проверкой SHA‑256, создаст ключ и запустит отдельную службу systemd.")
                    }
                    Text("Поддерживаются Ubuntu 22.04 и 24.04 с systemd. Войди как root или используй учётную запись с sudo без запроса пароля.")
                    if !isRemoval {
                        Text("Если правила VPS или панели хостинга закрывают входящий порт, открой выбранный порт \(protocolTransport). Лаунчер сам правила доступа не меняет.")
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
            Picker("Доступ к VPS", selection: $sshMode) {
                Text("Пароль VPS").tag(LauncherModel.Mode.password)
                Text("SSH-ключ или профиль").tag(LauncherModel.Mode.key)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Доступ к VPS")
            Text("Ubuntu 22.04 или 24.04. Нужен вход как root или доступ к sudo без запроса пароля.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SSHLoginFields(model: model, mode: sshMode, draft: $draft, choosingKey: $choosingKey, showRememberPassword: false)
            Divider()
            HStack {
                Text("Порт прокси · \(protocolTransport)").font(.callout)
                Spacer(minLength: 4)
                if isRemoval {
                    if loadingRemovalProfile {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(port.isEmpty ? "Профиль недоступен" : port)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    TextField("Порт прокси", text: $port)
                        .labelsHidden()
                        .accessibilityLabel("Порт прокси")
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
            Text(isRemoval ? "Проверь перед удалением" : "Проверь перед запуском").font(.headline)
            Label(target, systemImage: "server.rack")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Text("Порт \(port)/\(protocolTransport). Лаунчер запустит приведённый скрипт через /bin/bash с правами root.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isRemoval {
                Label("Служба \(kind.title) на этом VPS остановится, а созданные для неё файлы будут удалены.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Аргументы: \(kind.rawValue) \(port)\(isRemoval ? " <отпечаток ключа>" : "")")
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
            .accessibilityLabel(isRemoval ? "Скрипт удаления с VPS" : "Скрипт установки на VPS")
        }
    }

    private var operationProgress: some View {
        VStack(alignment: .leading, spacing: 10) {
            if executing || model.isInstalling {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(isRemoval ? "Удаляем \(kind.title)…" : "Настраиваем \(kind.title)…").font(.headline)
                }
            } else if model.installationError == nil {
                Label(isRemoval ? "Прокси удалён" : "Сервис запущен", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(Color.green)
            } else {
                Text(isRemoval ? "Удаление не завершилось" : "Настройка остановлена").font(.headline)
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
                Button("Назад") { model.dismissInstallation() }
            }
            if started, !executing, !model.isInstalling, model.installationError != nil {
                Button("Изменить параметры") {
                    model.dismissInstallation()
                    started = false
                }
            }
            Spacer(minLength: 4)
            if started {
                Button("Закрыть") { dismiss() }
                    .disabled(executing || model.isInstalling)
            } else {
                Button("Отмена", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(preparing)
                if model.installation == nil {
                    Button("Показать скрипт", action: prepare)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(preparing || (isRemoval && (loadingRemovalProfile || port.isEmpty)))
                        .accessibilityIdentifier("preview-vps-setup")
                } else if isRemoval {
                    Button("Удалить с VPS", role: .destructive, action: execute)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("confirm-vps-removal")
                } else {
                    Button("Выполнить на VPS", action: execute)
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
