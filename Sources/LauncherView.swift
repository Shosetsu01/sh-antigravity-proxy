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
    @AppStorage("checkGitHubAtLaunch") private var checkAtLaunch = true
    @ObservedObject var updates: ReleaseCheck
    var profiles: ProfileLibrary? = nil
    @State private var guide: SetupStage?
    @State private var choosingKey = false
    @State private var editingBypassHosts = false
    @State private var showingConnectionSettings = true
    @State private var showingAdvancedSettings = false
    @State private var showingDiagnostics = false
    @State private var vpsAction: VPSAction?
    @State private var reserveSetupRequest = 0
    @State private var showingReserveHelp = false
    @State private var forgetting: ManagedProxyKind?
    private let authorURL = URL(string: "https://github.com/Shosetsu01")!

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    if let guide {
                        VStack(alignment: .leading, spacing: 16) {
                            GuideHeader(stage: guide).id("guide-start")
                            if guide == .details { connectionFields }
                            if guide == .check {
                                ConnectionStatusCard(model: model).id("status")
                                if model.proxyPort == nil {
                                    Text(model.mode.title).font(.headline)
                                }
                                feedback
                            }
                        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    } else { settings }
                }
                    .onChange(of: guide) { _, step in
                        scroll.scrollTo(step == nil ? "status" : "guide-start", anchor: .top)
                    }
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
                        Text(tr("Версия ", "Version ") + version).fontWeight(.medium)
                        Spacer()
                        Button(tr("Позже", "Later")) { updates.postpone() }
                        Button(tr("Обновить", "Update")) {
                            updates.install { [weak model = model] in model?.updateBlocked ?? true }
                        }
                        .modifier(ActionStyle())
                        .disabled(model.updateBlocked)
                    }
                    if model.updateBlocked {
                        Text(tr("Заверши сессию и отключи прокси перед обновлением.", "End the session and disconnect the proxy before updating.")).font(.caption)
                    }
                }.font(.callout).padding(.horizontal, 16).padding(.top, 8)
            } else if updates.installing || updates.failed {
                HStack {
                    if updates.installing { ProgressView().controlSize(.small) }
                    Text(updates.status).font(.caption).lineLimit(3).help(updates.status)
                }.padding(.horizontal, 16).padding(.top, 8)
            }
            Group {
                if guide != nil {
                    GuideActions(model: model, stage: $guide) {
                        profiles?.dismissGuide()
                        guide = nil
                    }
                } else { LauncherActions(model: model) }
            }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(minWidth: 340, minHeight: 300)
        .disclosureGroupStyle(FullRowDisclosure())
        .background(FieldFocusDismissal())
        .background { LauncherBackdrop() }
        .disabled(updates.installing)
        .task { if checkAtLaunch && Bundle.main.bundleURL.pathExtension == "app" { updates.checkAtStartup() } }
        .onAppear {
            model.refreshStatus()
            if profiles?.shouldOfferGuide == true && model.canChangeProfile && guide == nil {
                guide = .route
            }
            editingBypassHosts = model.bypassHosts == nil
            showingAdvancedSettings = editingBypassHosts
        }
        .onChange(of: model.keepsLauncherOpen) { _, active in
            if active { guide = nil }
        }
        .onChange(of: model.proxyPort) { _, port in
            if guide != nil && port != nil { guide = .check }
        }
        .alert(tr("Забыть профиль на этом Mac?", "Forget this profile on this Mac?"), isPresented: Binding(
            get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }
        ), presenting: forgetting) { kind in
            Button(tr("Забыть профиль", "Forget profile"), role: .destructive) { Task { await model.forgetProfile(kind) } }
            Button(tr("Отмена", "Cancel"), role: .cancel) {}
        } message: { kind in
            Text(tr("Удалится запись \(kind.title) в Связке ключей. Служба на VPS останется без изменений.", "This removes the \(kind.title) entry from Keychain. The service on your VPS will stay unchanged."))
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
        VStack(alignment: .leading, spacing: 12) {
            ConnectionStatusCard(model: model).id("status")
            if let profiles { ProfileControls(profiles: profiles) }

            if let interruption = model.interruptionMessage {
                Label(interruption, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.medium))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }

            SettingsSection(title: tr("Параметры подключения", "Connection settings"), symbol: "point.topleft.down.to.point.bottomright.curvepath",
                            identifier: "connection-section", isExpanded: $showingConnectionSettings) {
                connectionFields
            }
            advancedSettings
            SettingsSection(title: tr("Диагностика", "Diagnostics"), symbol: "waveform.path.ecg",
                            identifier: "diagnostics-section", isExpanded: $showingDiagnostics) {
                RouteDiagnosticsView(model: model)
            }
            feedback

            HStack(spacing: 4) {
                Text(tr("Автор", "Author")).foregroundStyle(.secondary)
                Link("@Shosetsu01", destination: authorURL)
                    .help(tr("Открыть профиль на GitHub", "Open GitHub profile"))
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private var connectionFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            connectionMenu(tr("Способ подключения", "Connection method"), selection: model.mode, options: LauncherModel.Mode.allCases) {
                if let mode = $0 { model.mode = mode }
            }
            .accessibilityIdentifier("connection-mode")
            .disabled(model.keepsLauncherOpen)
            Divider()
            fields(for: model.mode)
                .controlSize(.large)
            if model.mode.isSSH {
                Divider()
                sshReserveSetup.id("reserve-setup")
            }
        }
        .disabled(routeSettingsLocked)
    }

    private var sshReserveSetup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("SOCKS5 через SSH используется по умолчанию. На VPS можно настроить резервный протокол.", "SOCKS5 over SSH is the default. You can set up a fallback protocol on your VPS."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(tr("Резерв на VPS", "VPS fallback")).font(.callout.weight(.semibold))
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
                            Text(ready ? tr("Настроен", "Configured") : tr("Установить…", "Install…"))
                                .foregroundStyle(ready ? Color.secondary : Color.accentColor)
                        }
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ready ? tr("Настроить \(kind.title) на VPS заново", "Set up \(kind.title) again on the VPS") : tr("Установить \(kind.title) на VPS", "Install \(kind.title) on the VPS"))
                    .accessibilityValue(ready ? tr("Подключение настроено", "Connection configured") : tr("Подключение требует настройки", "Setup required"))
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
                TextField(tr("Порт", "Port"), text: $model.localPort, prompt: Text("1080"))
                    .labelsHidden()
                    .accessibilityLabel(tr("Порт локального SOCKS5", "Local SOCKS5 port"))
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
                Label(tr("Подключение сохранено", "Connection saved"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.green)
                    .font(.callout)
            }
            HStack {
                Button {
                    vpsAction = VPSAction(kind: kind, operation: .install)
                } label: {
                    Label(tr("Настроить на VPS…", "Set up on VPS…"), systemImage: "server.rack")
                }
                if configured {
                    Spacer(minLength: 4)
                    removeButton(for: kind)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("setup-vps-\(kind.rawValue)")

            DisclosureGroup(configured ? tr("Заменить по ссылке", "Replace using a link") : tr("У меня есть ссылка", "I have a link")) {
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
                Button(tr("Показать адрес из Связки ключей", "Show address from Keychain")) { Task { await model.revealEndpoint(kind) } }
            }
            Button(tr("Забыть профиль…", "Forget profile…")) { forgetting = kind }
        }
        .buttonStyle(.link)
        .font(.caption)
    }

    private func removeButton(for kind: ManagedProxyKind) -> some View {
        Button(tr("Удалить с VPS…", "Remove from VPS…")) {
            vpsAction = VPSAction(kind: kind, operation: .remove)
        }
        .font(.callout)
        .buttonStyle(.borderless)
        .fixedSize()
        .help(tr("Сначала лаунчер покажет скрипт и попросит подтвердить удаление.", "The launcher will show the script and ask you to confirm removal first."))
        .accessibilityLabel(tr("Удалить \(kind.title) с VPS", "Remove \(kind.title) from the VPS"))
        .accessibilityIdentifier("remove-vps-\(kind.rawValue)")
    }

    private func profileLinkField(_ link: Binding<String>, prompt: String) -> some View {
        SecureField(tr("Ссылка подключения", "Connection link"), text: link, prompt: Text(prompt))
            .labelsHidden()
            .accessibilityLabel(tr("Ссылка подключения", "Connection link"))
            .frame(minWidth: 140)
    }

    private func importButton(_ kind: ManagedProxyKind, link: Binding<String>) -> some View {
        Button(tr("Импортировать", "Import")) { Task { await model.importProxy(kind) } }
            .fixedSize()
            .disabled(link.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func connectionMenu(_ title: String, selection: LauncherModel.Mode?, options: [LauncherModel.Mode],
                                allowsEmpty: Bool = false, action: @escaping (LauncherModel.Mode?) -> Void) -> some View {
        let picker = Menu {
            if allowsEmpty {
                Button(tr("Не использовать", "None")) { action(nil) }
            }
            ForEach(options, id: \.self) { mode in
                Button {
                    action(mode)
                } label: {
                    if selection == mode {
                        Label(mode.title, systemImage: "checkmark")
                    } else {
                        Text(mode.title)
                    }
                }
            }
        } label: {
            if let selection {
                Label(selection.title, systemImage: selection.selectionSymbol)
                    .font(.body.weight(.medium))
            } else {
                Text(tr("Не используется", "Not in use")).font(.body.weight(.medium))
            }
        }
        .menuStyle(.borderedButton)
        .menuIndicator(.visible)
        .controlSize(.large)
        .accessibilityLabel(title)
        .accessibilityValue(selection?.title ?? tr("Не используется", "Not in use"))
        let label = Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
        return ViewThatFits(in: .horizontal) {
            HStack { label.fixedSize(); Spacer(minLength: 8); picker.fixedSize() }
            VStack(alignment: .leading, spacing: 6) { label; picker }
        }
    }

    private func sectionHeading(_ title: String, _ symbol: String) -> some View {
        Label {
            Text(title).font(.headline)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 18)
        }
        .accessibilityAddTraits(.isHeader)
    }

    private var advancedSettings: some View {
        SettingsSection(title: tr("Дополнительно", "Advanced"), symbol: "slider.horizontal.3", identifier: "advanced-section",
                        isExpanded: $showingAdvancedSettings) {
            VStack(alignment: .leading, spacing: 12) {
                LanguagePicker()
                Button { guide = .route } label: {
                    Label(tr("Мастер подключения", "Connection guide"), systemImage: "wand.and.stars")
                }
                .buttonStyle(.link)
                .disabled(!model.canChangeProfile)
                Divider()
                sectionHeading(tr("Запуск и выход", "Startup and exit"), "power")
                StartupSettings(model: model)
                Divider()
                sectionHeading(tr("Соединение", "Connection"), "network")
                ReconnectSettings(model: model)
                Divider()
                fallbackSettings
                if let profiles, profiles.entries.count > 1 {
                    Divider()
                    ProfileReserveSettings(profiles: profiles)
                }
                Divider()
                bypassSettings
                Divider()
                HStack {
                    sectionHeading(tr("Обновления", "Updates"), "arrow.triangle.2.circlepath")
                    Spacer()
                    Text(verbatim: "v" + LauncherVersion.current)
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                SettingsSwitch(tr("Проверять обновления при запуске", "Check for updates at launch"), isOn: $checkAtLaunch)
                Text(tr("Проверка идёт через GitHub вне туннеля редактора. GitHub увидит IP подключения. Установка только по кнопке «Обновить».", "Checks contact GitHub outside the editor tunnel. GitHub sees your IP address. Installation requires clicking Update."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(tr("Проверить сейчас", "Check now")) { updates.check() }
                        .disabled(updates.busy || updates.available != nil)
                    if updates.busy { ProgressView().controlSize(.small) }
                    else { Text(updates.status).font(.caption) }
                }
                Divider()
                DisclosureGroup {
                    TransferPanel(model: model)
                } label: {
                    sectionHeading(tr("Перенос настроек", "Transfer settings"), "square.and.arrow.up")
                }
                if let profiles {
                    Divider()
                    DisclosureGroup {
                        LocalControls(profiles: profiles)
                    } label: {
                        sectionHeading(tr("Проверка и очистка", "Verification and cleanup"), "macwindow")
                    }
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
            ? (locked ? tr("Отключи прокси, чтобы настроить Shadowsocks или Hysteria 2 на VPS.", "Disconnect the proxy to set up Shadowsocks or Hysteria 2 on your VPS.")
               : tr("Сначала настрой Shadowsocks или Hysteria 2 на VPS.", "Set up Shadowsocks or Hysteria 2 on your VPS first."))
            : tr("Сначала настрой другое подключение.", "Set up another connection first.")
        return VStack(alignment: .leading, spacing: 8) {
            SettingsSwitch(tr("Использовать резерв", "Use fallback"), isOn: Binding(
                get: { !order.isEmpty },
                set: { model.fallbackOrder = $0 ? Array(available.prefix(2)) : [] }
            ))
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
                        Button(tr("Перейти к настройке резерва", "Set up fallback"), action: showReserveSetup)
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
                    Button(tr("Перейти к настройке резерва", "Set up fallback"), action: showReserveSetup)
                    .buttonStyle(.link)
                    .help(guidance)
                    .accessibilityIdentifier("show-reserve-setup")
                }
            }
            if let first = order.first {
                VStack(alignment: .leading, spacing: 8) {
                    let second = order.dropFirst().first
                    connectionMenu(tr("Первый резерв", "First fallback"), selection: first, options: available) {
                        guard let mode = $0 else { return }
                        let next = mode == second ? first : second
                        model.fallbackOrder = [mode] + [next].compactMap { $0 }
                    }
                    .accessibilityIdentifier("fallback-mode")
                    if available.count > 1 {
                        connectionMenu(tr("Второй резерв", "Second fallback"), selection: second,
                                       options: available.filter { $0 != first }, allowsEmpty: true) {
                            model.fallbackOrder = [first] + [$0].compactMap { $0 }
                        }
                        .accessibilityIdentifier("second-fallback-mode")
                    }
                }
                .disabled(locked)
                if order.count == 2 {
                    List {
                        ForEach(order, id: \.self) { route in
                            HStack {
                                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                                Text(route.title + " · " + (model.endpoint(for: route) ?? ""))
                                    .font(.caption).lineLimit(1).truncationMode(.middle)
                                    .help(model.endpoint(for: route) ?? "")
                            }
                        }
                        .onMove { indices, offset in
                            guard !locked, model.configuredFallbackOrder == order else { return }
                            var updated = order
                            updated.move(fromOffsets: indices, toOffset: offset)
                            model.fallbackOrder = updated
                        }
                    }
                    .listStyle(.plain).frame(height: 68).disabled(locked)
                } else if let endpoint = model.endpoint(for: first) {
                    Text(first.title + " · " + endpoint).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
                Text(tr("После основного маршрута лаунчер пробует резервы по порядку.", "If the primary route fails, the launcher tries the fallback routes in order."))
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
        DisclosureGroup(tr("Адреса без прокси", "Bypass proxy for"), isExpanded: $editingBypassHosts) {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(tr("Только локальные исключения", "Loopback exceptions only"), isOn: $model.strictBypass)
                Text(tr("В этом режиме список ниже игнорируется со следующего запуска редактора. Дочерние программы могут игнорировать параметры прокси.", "When enabled, the list below is ignored on the next editor launch. Child processes can ignore proxy settings."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField(tr("Например, *.example.test, dev.local", "Example: *.example.test, dev.local"), text: $model.bypassHostsText, axis: .vertical)
                    .lineLimit(1...3)
                    .disabled(model.strictBypass)
                    .accessibilityLabel(tr("Адреса без прокси", "Bypass proxy for"))
                Text(tr("Укажи домены или IP через запятую. *.example.test включает сам домен и все поддомены. Некоторые команды, включая curl, также пропускают поддомены без звёздочки. Изменения применятся при следующем запуске Antigravity.", "Separate domains or IP addresses with commas. *.example.test includes the domain and all its subdomains. Some tools, including curl, also bypass subdomains without an asterisk. Changes apply the next time you launch Antigravity."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.bypassHosts == nil {
                    Text(tr("Укажи домен, IP или зону вида *.example.test. Убери протокол, порт и исключения, охватывающие вход или API Antigravity.", "Enter a domain, IP address or wildcard such as *.example.test. Remove schemes, ports and rules that include Antigravity sign-in or API endpoints."))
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
                Button(tr("Скрыть", "Hide")) { model.cleanupWarning = nil }
            }.font(.callout)
        }
        if !model.notice.isEmpty {
            Text(model.notice)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        if model.proxyPort != nil, model.appRunning, !model.launchedHere {
            Text(tr("Закрой Antigravity через ⌘Q и открой его кнопкой «Запустить через прокси».", "Quit Antigravity with ⌘Q, then click Launch via proxy."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

}

struct LauncherActions: View {
    let model: LauncherModel
    var inMenu = false
    @State private var confirmForceClose = false
    private let downloadURL = URL(string: "https://antigravity.google/download")!

    var body: some View {
        Group {
            if inMenu {
                VStack(spacing: 8) {
                    primaryAction
                    secondaryAction
                }
                .frame(maxWidth: .infinity)
            } else {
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
            }
        }
        .controlSize(.large)
        .confirmationDialog(tr("Завершить приостановленный Antigravity?", "Force quit paused Antigravity?"), isPresented: $confirmForceClose) {
            Button(tr("Завершить Antigravity", "Force quit Antigravity"), role: .destructive) { model.closeClient(forcePaused: true) }
            Button(tr("Отмена", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("Несохранённые изменения могут потеряться. Чтобы сохранить их, переподключи прокси и закрой Antigravity обычным способом.", "You may lose unsaved changes. To save them, reconnect the proxy and quit Antigravity normally."))
        }
    }

    @ViewBuilder private var secondaryAction: some View {
        if model.launchedHere {
            Button(tr("Закрыть Antigravity", "Quit Antigravity")) {
                if model.clientPaused { confirmForceClose = true }
                else { model.closeClient() }
            }
            .disabled(model.isBusy)
            .help(tr("После закрытия Antigravity можно выйти из лаунчера.", "You can quit the launcher once Antigravity closes."))
            .accessibilityIdentifier("close-antigravity")
        } else if model.proxyPort != nil {
            Button(tr("Отключить прокси", "Disconnect proxy")) { model.disconnect() }
                .disabled(model.isBusy || model.keepsLauncherOpen)
        } else if !model.appInstalled {
            Link(tr("Скачать Antigravity", "Download Antigravity"), destination: downloadURL)
        }
    }

    @ViewBuilder private var primaryAction: some View {
        if model.reconnectProgress != nil {
            Button(tr("Остановить попытки", "Stop retrying")) { model.cancelReconnect() }
                .accessibilityIdentifier("cancel-reconnect")
        } else if model.proxyPort == nil {
            Button(action: connect) {
                Label(connectTitle, systemImage: model.interruption == nil ? "power" : "arrow.clockwise")
                    .frame(maxWidth: inMenu ? .infinity : nil)
            }
                .modifier(ActionStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canConnect(password: model.ssh.password))
                .accessibilityIdentifier("connect-proxy")
        } else if !model.appInstalled {
            Link(tr("Скачать Antigravity", "Download Antigravity"), destination: downloadURL)
        } else if !model.launchedHere {
            Button { Task { await model.launch() } } label: {
                Label(tr("Запустить через прокси", "Launch via proxy"), systemImage: "play.fill")
                    .frame(maxWidth: inMenu ? .infinity : nil)
            }
                .modifier(ActionStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canLaunch)
        }
    }

    private var connectTitle: String {
        if model.interruption != nil { return tr("Переподключить", "Reconnect") }
        if model.offersQuickLaunch { return tr("Подключить и запустить", "Connect and launch") }
        return tr("Подключить прокси", "Connect proxy")
    }

    private func connect() {
        let quickLaunch = model.offersQuickLaunch
        Task { await model.connect(launchAfterConnection: quickLaunch) }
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
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28, height: 28)
                        .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityHidden(true)
                    Text(title).font(.body.weight(.semibold))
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
            .accessibilityValue(isExpanded ? tr("Развёрнуто", "Expanded") : tr("Свёрнуто", "Collapsed"))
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
            SettingsSwitch(tr("Переподключаться автоматически", "Reconnect automatically"), isOn: $model.autoReconnectEnabled)
                .accessibilityIdentifier("auto-reconnect")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(tr("Попыток на маршрут", "Attempts per route")).font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Picker(tr("Попыток на маршрут", "Attempts per route"), selection: $model.autoReconnectLimit) {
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
                Text(tr("Для повторного входа лаунчер держит пароль в памяти до отключения или окончания попыток. Сохранять его в Связке ключей необязательно.", "The launcher keeps your password in memory until you disconnect or retries end. Saving it in Keychain is optional."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
