import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LauncherView: View {
    private struct VPSAction: Identifiable {
        let kind: ManagedProxyKind
        let operation: VPSInstaller.Operation

        var id: String { "\(kind.rawValue)-\(operation.rawValue)" }
    }

    @Bindable var model: LauncherModel
    @AppStorage("checkGitHubAtLaunch") private var checkAtLaunch = false
    @StateObject private var updates = ReleaseCheck()
    @State private var choosingKey = false
    @State private var editingBypassHosts = false
    @State private var showingConnectionSettings = true
    @State private var showingAdvancedSettings = false
    @State private var vpsAction: VPSAction?
    @State private var reserveSetupRequest = 0
    @State private var showingReserveHelp = false
    @State private var forgetting: ManagedProxyKind?
    @State private var confirmForceClose = false
    private let downloadURL = URL(string: "https://antigravity.google/download")!
    private let authorURL = URL(string: "https://github.com/Shosetsu01")!

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView { settings }
                    .onChange(of: model.connectionPhase != nil || model.reconnectProgress != nil) { _, connecting in
                        if connecting || model.connectionError != nil { scroll.scrollTo("status", anchor: .top) }
                    }
                    .onChange(of: reserveSetupRequest) { _, _ in
                        DispatchQueue.main.async { scroll.scrollTo("reserve-setup", anchor: .top) }
                    }
            }
            Divider()
            if let version = updates.available {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Версия " + version).fontWeight(.medium)
                        Spacer()
                        Button("Позже") { updates.postpone() }
                        Button("Обновить") {
                            updates.install { [weak model = model] in model?.updateBlocked ?? true }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.updateBlocked)
                    }
                    if model.updateBlocked {
                        Text("Заверши сессию и отключи прокси перед обновлением.").font(.caption)
                    }
                }.font(.callout).padding(.horizontal, 16).padding(.top, 8)
            } else if updates.installing || updates.failed {
                HStack {
                    if updates.installing { ProgressView().controlSize(.small) }
                    Text(updates.status).font(.caption).lineLimit(3).help(updates.status)
                }.padding(.horizontal, 16).padding(.top, 8)
            }
            actionBar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(minWidth: 340, minHeight: 300)
        .background(FieldFocusDismissal())
        .disabled(updates.installing)
        .task { if checkAtLaunch && Bundle.main.bundleURL.pathExtension == "app" { updates.check() } }
        .onAppear {
            model.refreshStatus()
            editingBypassHosts = model.bypassHosts == nil
            showingAdvancedSettings = editingBypassHosts
        }
        .alert("Забыть профиль на этом Mac?", isPresented: Binding(
            get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }
        ), presenting: forgetting) { kind in
            Button("Забыть профиль", role: .destructive) { Task { await model.forgetProfile(kind) } }
            Button("Отмена", role: .cancel) {}
        } message: { kind in
            Text("Удалится запись \(kind.title) в Связке ключей. Служба на VPS останется без изменений.")
        }
        .onChange(of: model.connectionStatistics?.isActive) { _, active in
            if active == true { showingConnectionSettings = false }
            else if model.interruption == nil { showingConnectionSettings = true }
        }
        .fileImporter(isPresented: $choosingKey, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let file): model.ssh.sshKey = file
            case .failure(let error): model.notice = error.localizedDescription
            }
        }
        .sheet(item: $vpsAction, onDismiss: model.dismissInstallation) { action in
            VPSSetupSheet(model: model, kind: action.kind, operation: action.operation)
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 16) {
            ConnectionStatusCard(model: model).id("status")

            if let interruption = model.interruptionMessage {
                Label(interruption, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.medium))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }

            SettingsSection(title: "Параметры подключения", symbol: "point.topleft.down.to.point.bottomright.curvepath",
                            identifier: "connection-section", isExpanded: $showingConnectionSettings) {
                connectionFields
            }
            advancedSettings
            feedback

            HStack(spacing: 4) {
                Text("Автор").foregroundStyle(.secondary)
                Link("@Shosetsu01", destination: authorURL)
                    .help("Открыть профиль на GitHub")
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private var connectionFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            connectionMenu("Способ подключения", selection: model.mode, options: LauncherModel.Mode.allCases) {
                if let mode = $0 { model.mode = mode }
            }
            .accessibilityIdentifier("connection-mode")
            .disabled(model.keepsLauncherOpen)
            Divider()
            fields(for: model.mode)
            if model.mode.isSSH {
                Divider()
                sshReserveSetup.id("reserve-setup")
            }
        }
        .disabled(routeSettingsLocked)
    }

    private var sshReserveSetup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SOCKS5 через SSH используется по умолчанию. На VPS можно настроить резервный протокол.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Резерв на VPS").font(.callout.weight(.semibold))
            ForEach(ManagedProxyKind.allCases) { kind in
                let ready = model.hasManagedProfile(kind)
                HStack(spacing: 12) {
                    Button {
                        vpsAction = VPSAction(kind: kind, operation: .install)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: ready ? "checkmark.square.fill" : "square")
                                .foregroundStyle(ready ? Color.green : Color.secondary)
                                .accessibilityHidden(true)
                            Text(kind.title)
                            Spacer(minLength: 4)
                            Text(ready ? "Настроен" : "Установить…")
                                .foregroundStyle(ready ? Color.secondary : Color.accentColor)
                        }
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ready ? "Настроить \(kind.title) на VPS заново" : "Установить \(kind.title) на VPS")
                    .accessibilityValue(ready ? "Подключение настроено" : "Подключение требует настройки")
                    .accessibilityIdentifier("reserve-setup-\(kind.rawValue)")
                    if ready { removeButton(for: kind) }
                }
                if ready { profileDetails(kind) }
            }
        }
        .disabled(model.keepsLauncherOpen)
    }

    private var routeSettingsLocked: Bool {
        model.isBusy || model.isInstalling || model.isUpdatingPasswordStorage ||
            model.proxyPort != nil || model.reconnectProgress != nil
    }

    @ViewBuilder private func fields(for mode: LauncherModel.Mode) -> some View {
        switch mode {
        case .password, .key:
            SSHLoginFields(model: model, mode: mode, draft: $model.ssh, choosingKey: $choosingKey)
        case .local:
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("127.0.0.1")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                TextField("Порт", text: $model.localPort, prompt: Text("1080"))
                    .labelsHidden()
                    .accessibilityLabel("Порт локального SOCKS5")
                    .font(.body.monospacedDigit())
                    .multilineTextAlignment(.trailing)
                    .frame(width: 84)
                    .disabled(model.keepsLauncherOpen)
            }
        case .shadowsocks, .hysteria:
            if let kind = mode.managedKind {
                managedFields(for: kind)
                    .disabled(model.keepsLauncherOpen)
            }
        }
    }

    private func managedFields(for kind: ManagedProxyKind) -> some View {
        let configured = model.hasManagedProfile(kind)
        let link = kind == .shadowsocks ? $model.shadowsocksLink : $model.hysteriaLink
        let prompt = kind == .shadowsocks ? "ss://…" : "hysteria2://…"
        return VStack(alignment: .leading, spacing: 10) {
            if configured {
                profileDetails(kind)
                Label("Подключение сохранено", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.green)
                    .font(.callout)
            }
            HStack {
                Button {
                    vpsAction = VPSAction(kind: kind, operation: .install)
                } label: {
                    Label("Настроить на VPS…", systemImage: "server.rack")
                }
                if configured {
                    Spacer(minLength: 4)
                    removeButton(for: kind)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("setup-vps-\(kind.rawValue)")

            DisclosureGroup(configured ? "Заменить по ссылке" : "У меня есть ссылка") {
                ViewThatFits(in: .horizontal) {
                    HStack { profileLinkField(link, prompt: prompt); importButton(kind, link: link) }
                    VStack(alignment: .leading) { profileLinkField(link, prompt: prompt); importButton(kind, link: link) }
                }
                .padding(.top, 6)
            }
        }
    }

    private func profileDetails(_ kind: ManagedProxyKind) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let endpoint = model.managedEndpoints[kind.rawValue] {
                Text(endpoint).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else {
                Button("Показать адрес из Связки ключей") { Task { await model.revealEndpoint(kind) } }
            }
            Button("Забыть профиль…") { forgetting = kind }
        }
        .buttonStyle(.link)
        .font(.caption)
    }

    private func removeButton(for kind: ManagedProxyKind) -> some View {
        Button("Удалить с VPS…") {
            vpsAction = VPSAction(kind: kind, operation: .remove)
        }
        .font(.callout)
        .buttonStyle(.borderless)
        .fixedSize()
        .help("Сначала лаунчер покажет скрипт и попросит подтвердить удаление.")
        .accessibilityLabel("Удалить \(kind.title) с VPS")
        .accessibilityIdentifier("remove-vps-\(kind.rawValue)")
    }

    private func profileLinkField(_ link: Binding<String>, prompt: String) -> some View {
        SecureField("Ссылка подключения", text: link, prompt: Text(prompt))
            .labelsHidden()
            .accessibilityLabel("Ссылка подключения")
            .frame(minWidth: 140)
    }

    private func importButton(_ kind: ManagedProxyKind, link: Binding<String>) -> some View {
        Button("Импортировать") { Task { await model.importProxy(kind) } }
            .fixedSize()
            .disabled(link.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func connectionMenu(_ title: String, selection: LauncherModel.Mode?, options: [LauncherModel.Mode],
                                allowsEmpty: Bool = false, action: @escaping (LauncherModel.Mode?) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Menu {
                if allowsEmpty {
                    Button("Не использовать") { action(nil) }
                }
                ForEach(options, id: \.self) { mode in
                    Button {
                        action(mode)
                    } label: {
                        if selection == mode {
                            Label(mode.rawValue, systemImage: "checkmark")
                        } else {
                            Text(mode.rawValue)
                        }
                    }
                }
            } label: {
                if let selection {
                    Label(selection.rawValue, systemImage: selection.selectionSymbol)
                        .font(.body.weight(.medium))
                } else {
                    Text("Не используется").font(.body.weight(.medium))
                }
            }
            .menuStyle(.borderedButton)
            .menuIndicator(.visible)
            .fixedSize()
            .accessibilityLabel(title)
            .accessibilityValue(selection?.rawValue ?? "Не используется")
        }
    }

    private var advancedSettings: some View {
        SettingsSection(title: "Дополнительно", symbol: "slider.horizontal.3", identifier: "advanced-section",
                        isExpanded: $showingAdvancedSettings) {
            VStack(alignment: .leading, spacing: 12) {
                ReconnectSettings(model: model)
                Divider()
                fallbackSettings
                Divider()
                bypassSettings
                Divider()
                RouteDiagnosticsView(model: model)
                Divider()
                Toggle("Проверять обновления при запуске", isOn: $checkAtLaunch)
                Text("Проверка идёт через GitHub вне туннеля редактора. GitHub увидит IP подключения. Установка только по кнопке «Обновить».")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Проверить сейчас") { updates.check() }
                        .disabled(updates.busy || updates.available != nil)
                    if updates.busy { ProgressView().controlSize(.small) }
                    else { Text(updates.status).font(.caption) }
                }
            }
        }
        .accessibilityIdentifier("advanced-settings")
    }

    private var fallbackSettings: some View {
        let available = model.availableFallbackModes(password: model.ssh.password)
        let order = model.configuredFallbackOrder.filter(available.contains)
        let locked = routeSettingsLocked || model.keepsLauncherOpen
        let guidance = model.mode.isSSH
            ? (locked ? "Отключи прокси, чтобы настроить Shadowsocks или Hysteria 2 на VPS."
               : "Сначала настрой Shadowsocks или Hysteria 2 на VPS.")
            : "Сначала настрой другое подключение."
        return VStack(alignment: .leading, spacing: 8) {
            Toggle("Использовать резерв", isOn: Binding(
                get: { !order.isEmpty },
                set: { model.fallbackOrder = $0 ? Array(available.prefix(2)) : [] }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(locked || available.isEmpty)
            .accessibilityIdentifier("fallback-toggle")
            .overlay {
                if available.isEmpty {
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onTapGesture { showingReserveHelp = true }
                        .accessibilityHidden(true)
                }
            }
            .popover(isPresented: $showingReserveHelp, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(guidance).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if model.mode.isSSH {
                        Button("Перейти к настройке резерва", action: showReserveSetup)
                            .buttonStyle(.link)
                    }
                }
                .frame(width: 235, alignment: .leading)
                .padding(12)
            }
            if available.isEmpty {
                Text(guidance)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.mode.isSSH {
                    Button("Перейти к настройке резерва", action: showReserveSetup)
                    .buttonStyle(.link)
                    .help(guidance)
                    .accessibilityIdentifier("show-reserve-setup")
                }
            }
            if let first = order.first {
                VStack(alignment: .leading, spacing: 8) {
                    let second = order.dropFirst().first
                    connectionMenu("Первый резерв", selection: first, options: available) {
                        guard let mode = $0 else { return }
                        let next = mode == second ? first : second
                        model.fallbackOrder = [mode] + [next].compactMap { $0 }
                    }
                    .accessibilityIdentifier("fallback-mode")
                    if available.count > 1 {
                        connectionMenu("Второй резерв", selection: second,
                                       options: available.filter { $0 != first }, allowsEmpty: true) {
                            model.fallbackOrder = [first] + [$0].compactMap { $0 }
                        }
                        .accessibilityIdentifier("second-fallback-mode")
                    }
                }
                .disabled(locked)
                ForEach(order, id: \.self) { route in
                    if let endpoint = model.endpoint(for: route) {
                        Text("\(route.title) · \(endpoint)").font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("После основного маршрута лаунчер пробует резервы по порядку.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(available.isEmpty ? guidance : "")
    }

    private func showReserveSetup() {
        showingReserveHelp = false
        showingConnectionSettings = true
        reserveSetupRequest += 1
    }

    private var bypassSettings: some View {
        DisclosureGroup("Адреса без прокси", isExpanded: $editingBypassHosts) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Например, *.example.test, dev.local", text: $model.bypassHostsText, axis: .vertical)
                    .lineLimit(1...3)
                    .accessibilityLabel("Адреса без прокси")
                Text("Укажи домены или IP через запятую. *.example.test включает сам домен и все поддомены. Некоторые команды, включая curl, также пропускают поддомены без звёздочки. Изменения применятся при следующем запуске Antigravity.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.bypassHosts == nil {
                    Text("Укажи домен, IP или зону вида *.example.test. Убери протокол, порт и исключения, охватывающие вход или API Antigravity.")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            .padding(.top, 6)
        }
        .disabled(model.isBusy)
    }

    @ViewBuilder private var feedback: some View {
        if let warning = model.cleanupWarning {
            HStack(alignment: .top) {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Скрыть") { model.cleanupWarning = nil }
            }.font(.callout)
        }
        if !model.notice.isEmpty {
            Text(model.notice)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        if model.proxyPort != nil, model.appRunning, !model.launchedHere {
            Text("Закрой Antigravity через ⌘Q и открой его кнопкой «Запустить через прокси».")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                secondaryAction.fixedSize()
                Spacer(minLength: 4)
                primaryAction.fixedSize()
            }
            VStack(alignment: .trailing, spacing: 6) {
                primaryAction
                secondaryAction
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .controlSize(.large)
        .confirmationDialog("Завершить приостановленный Antigravity?", isPresented: $confirmForceClose) {
            Button("Завершить Antigravity", role: .destructive) { model.closeClient(forcePaused: true) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Несохранённые изменения могут потеряться. Чтобы сохранить их, переподключи прокси и закрой Antigravity обычным способом.")
        }
    }

    @ViewBuilder private var secondaryAction: some View {
        if model.launchedHere {
            Button("Закрыть Antigravity") {
                if model.clientPaused { confirmForceClose = true }
                else { model.closeClient() }
            }
            .disabled(model.isBusy)
            .help("После закрытия Antigravity можно выйти из лаунчера.")
            .accessibilityIdentifier("close-antigravity")
        } else if model.proxyPort != nil {
            Button("Отключить прокси") { model.disconnect() }
                .disabled(model.isBusy || model.keepsLauncherOpen)
        } else if !model.appInstalled {
            Link("Скачать Antigravity", destination: downloadURL)
        }
    }

    @ViewBuilder private var primaryAction: some View {
        if model.reconnectProgress != nil {
            Button("Остановить попытки") { model.cancelReconnect() }
                .accessibilityIdentifier("cancel-reconnect")
        } else if model.proxyPort == nil {
            Button(model.interruption == nil ? "Подключить прокси" : "Переподключить", action: connect)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canConnect(password: model.ssh.password))
                .accessibilityIdentifier("connect-proxy")
        } else if !model.appInstalled {
            Link("Скачать Antigravity", destination: downloadURL)
        } else if !model.launchedHere {
            Button("Запустить через прокси") { Task { await model.launch() } }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canLaunch)
        }
    }

    private func connect() {
        Task { await model.connect() }
    }
}

private extension LauncherModel.Mode {
    var selectionSymbol: String {
        switch self {
        case .password: "server.rack"
        case .key: "key"
        case .local: "point.topleft.down.to.point.bottomright.curvepath"
        case .shadowsocks: "lock.shield"
        case .hysteria: "bolt.horizontal"
        }
    }
}

private extension View {
    func settingsPanel() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary).allowsHitTesting(false) }
    }
}

private struct SettingsSection<Content: View>: View {
    let title: String
    let symbol: String
    let identifier: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Label(title, systemImage: symbol).font(.callout.weight(.medium))
                    Spacer(minLength: 4)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Развёрнуто" : "Свёрнуто")
            .accessibilityIdentifier(identifier)

            if isExpanded {
                Divider().padding(.horizontal, 12)
                content().padding(12)
            }
        }
        .settingsPanel()
    }
}

struct FieldFocusDismissal: NSViewRepresentable {
    final class ClickObserver: NSView {
        private var monitor: Any?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            stopMonitoring()
            guard let newWindow else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak newWindow] event in
                if let newWindow, event.window === newWindow {
                    FieldFocusDismissal.dismiss(in: newWindow, at: event.locationInWindow)
                }
                return event
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        }
    }

    func makeNSView(context: Context) -> ClickObserver { ClickObserver() }
    func updateNSView(_ view: ClickObserver, context: Context) {}

    static func dismantleNSView(_ view: ClickObserver, coordinator: ()) { view.stopMonitoring() }

    static func dismiss(in window: NSWindow, at point: NSPoint) {
        guard let editor = window.firstResponder as? NSTextView,
              editor.isFieldEditor || editor.isEditable else { return }
        let field: NSView
        if editor.isFieldEditor {
            field = editor.delegate as? NSView ?? editor
        } else if let scroll = editor.enclosingScrollView, scroll.documentView === editor {
            field = scroll
        } else {
            field = editor
        }
        if !field.convert(field.bounds, to: nil).contains(point) {
            window.makeFirstResponder(nil)
        }
    }
}

struct ReconnectSettings: View {
    @Bindable var model: LauncherModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Переподключаться автоматически", isOn: $model.autoReconnectEnabled)
                .toggleStyle(.switch)
                .controlSize(.small)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("auto-reconnect")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Попыток на маршрут").font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Picker("Попыток на маршрут", selection: $model.autoReconnectLimit) {
                    ForEach(LauncherModel.reconnectLimits, id: \.self) {
                        Text(String($0)).tag($0)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 128)
                .disabled((!model.autoReconnectEnabled && model.configuredFallbackOrder.isEmpty) || model.reconnectProgress != nil)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("reconnect-limit")
            }
            if (model.mode == .password || model.configuredFallbackOrder.contains(.password)) &&
                (model.autoReconnectEnabled || !model.configuredFallbackOrder.isEmpty) {
                Text("Для повторного входа лаунчер держит пароль в памяти до отключения или окончания попыток. Сохранять его в Связке ключей необязательно.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
