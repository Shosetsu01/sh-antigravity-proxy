import AppKit
import CryptoKit
import Darwin
import Observation
import UserNotifications

@MainActor
@Observable
final class LauncherModel {
    enum Mode: String, CaseIterable {
        case password = "Пароль VPS"
        case key = "SSH-ключ или профиль"
        case local = "Локальный SOCKS5"
        case shadowsocks = "Shadowsocks"
        case hysteria = "Hysteria 2"

        var managedKind: ManagedProxyKind? {
            switch self {
            case .shadowsocks: .shadowsocks
            case .hysteria: .hysteria
            default: nil
            }
        }

        var title: String { rawValue }
        var isSSH: Bool { self == .password || self == .key }
    }

    static let bypassHostsKey = "proxyBypassHosts"
    static let reconnectLimits = [5, 10, 15]
    private static let autoReconnectKey = "autoReconnect"
    private static let reconnectLimitKey = "reconnectLimit"

    struct ReconnectProgress {
        let attempt: Int
        let limit: Int
        let mode: Mode
    }

    struct VPSInstallation: Identifiable {
        let id = UUID()
        let script: String
        let target: String
        let kind: ManagedProxyKind
        let port: UInt16
        let operation: VPSInstaller.Operation
        let removalTarget: (host: String, credentialSHA256: String)?
    }

    var mode: Mode = .password {
        didSet {
            guard mode != oldValue else { return }
            ssh.password = ""
            defaults.set(mode.rawValue, forKey: "activeProxyMode")
            fallbackOrder = []
        }
    }

    // Only non-secret route identifiers belong in preferences. Legacy mode-only queues need confirmation.
    private var routeBindings: [[String]] = []
    var fallbackOrder: [Mode] {
        get {
            guard routeBindings.first == binding(for: mode) else { return [] }
            return routeBindings.dropFirst().compactMap { entry in
                guard let name = entry.first, let route = Mode(rawValue: name), binding(for: route) == entry else { return nil }
                return route
            }
        }
        set {
            routeBindings = newValue.isEmpty ? [] : ([mode] + newValue).map(binding(for:))
            defaults.set(routeBindings, forKey: "fallbackRouteBindings")
        }
    }

    private func discardStaleBindings() {
        let remaining = fallbackOrder
        fallbackOrder = remaining
    }

    private func binding(for route: Mode) -> [String] {
        var fields = [route.rawValue, endpoint(for: route) ?? ""]
        if route == .key { fields.append(sshKey?.path ?? "") }
        return fields
    }

    func endpoint(for route: Mode) -> String? {
        switch route {
        case .password: return currentVPS.map { "\($0.login)@\($0.address):\($0.port)" }
        case .key: return profile.isEmpty ? nil : profile
        case .local: return "127.0.0.1:\(localPort)"
        case .hysteria, .shadowsocks: return route.managedKind.flatMap { managedEndpoints[$0.rawValue] }
        }
    }

    private(set) var activeMode: Mode?
    var shadowsocksLink = ""
    var hysteriaLink = ""
    private(set) var installation: VPSInstallation?
    private(set) var installationProgress: [String] = []
    private(set) var installationError: String?
    private(set) var isInstalling = false
    private(set) var managedKinds: Set<ManagedProxyKind>
    @ObservationIgnored private var installedProfiles: [ManagedProxyKind: RemoteProxyProfile] = [:]
    private(set) var managedEndpoints: [String: String]
    @ObservationIgnored private let managedKeychain: any ManagedProxyStore
    @ObservationIgnored private let verifyProfile: ((RemoteProxyProfile) async throws -> Void)?
    @ObservationIgnored private var connectionPasswordTarget: VPSProfile?
    @ObservationIgnored private var installationAccess: VPSInstaller.Access?
    var ssh: SSHDraft {
        didSet {
            if oldValue.sshProfile != ssh.sshProfile { defaults.set(ssh.sshProfile, forKey: "sshProfileName") }
            if oldValue.sshKey != ssh.sshKey { defaults.set(ssh.sshKey?.path, forKey: "sshPrivateKeyPath") }
            if oldValue.currentVPS != currentVPS || oldValue.profile != profile || oldValue.sshKey != sshKey {
                discardStaleBindings()
            }
        }
    }
    var localPort = "1080" {
        didSet {
            defaults.set(localPort, forKey: "localProxyPort")
            if oldValue != localPort { discardStaleBindings() }
        }
    }
    var probeDomain: String {
        didSet { defaults.set(probeDomain, forKey: "probeDomain") }
    }
    var probeHost: String {
        let value = probeDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value.isEmpty ? ProxyTransport.healthHost : value
    }
    private(set) var routeStats = RouteStats()
    private(set) var lastProbe: String?
    var bypassHostsText: String {
        didSet { defaults.set(bypassHostsText, forKey: Self.bypassHostsKey) }
    }
    var notice = ""
    var cleanupWarning: String?
    var autoReconnectEnabled: Bool {
        didSet {
            defaults.set(autoReconnectEnabled, forKey: Self.autoReconnectKey)
            if !autoReconnectEnabled { cancelReconnect() }
        }
    }
    var autoReconnectLimit: Int {
        didSet { defaults.set(autoReconnectLimit, forKey: Self.reconnectLimitKey) }
    }
    private(set) var reconnectProgress: ReconnectProgress?
    private(set) var connectionPhase: String?
    private(set) var connectionError: String?
    private(set) var isBusy = false
    private(set) var isUpdatingPasswordStorage = false
    private(set) var rememberPassword: Bool
    private(set) var proxyPort: UInt16?
    private(set) var connectionStatistics: ConnectionStatistics?
    private(set) var confirmedSSHConnections = 0
    private(set) var appInstalled = false
    private(set) var appRunning = false
    private(set) var launchedHere = false
    private(set) var isStartingClient = false
    private(set) var clientPaused = false
    private(set) var interruption: String?
    var keepsLauncherOpen: Bool { isStartingClient || launchedHere || client?.process.isRunning == true }

    private var savedVPS: SavedVPS?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keychain = VPSKeychain()
    @ObservationIgnored private var sshProcess: ManagedTransport?
    @ObservationIgnored private var embeddedProxy: EmbeddedProxyRun?
    @ObservationIgnored private var sshTraffic: SSHTrafficMeter?
    @ObservationIgnored private var connectionMeter: ConnectionMeter?
    @ObservationIgnored private var client: ManagedClient?
    @ObservationIgnored private var clientPort: UInt16?
    @ObservationIgnored private var clientProxyMode: Mode?
    @ObservationIgnored private var router: RoutingProxy?
    @ObservationIgnored private var sessionBypass: [String] = []
    @ObservationIgnored private var sessionActivity: NSObjectProtocol?
    @ObservationIgnored private var connectionGeneration = 0
    @ObservationIgnored private var nextHealthCheck = ContinuousClock.now
    @ObservationIgnored private var previousHealthFailure = false
    @ObservationIgnored private var monitoring: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var sessionPassword = ""
    @ObservationIgnored private let healthFailure: @Sendable (UInt16, String) -> String?
    @ObservationIgnored private let retryDelay: @Sendable (Int) -> Duration
    @ObservationIgnored private let attention: ((String) -> Void)?
    @ObservationIgnored private let sshConfiguration: URL?
    @ObservationIgnored private let appURL: URL

    init(defaults: UserDefaults = .standard,
         managedKeychain: any ManagedProxyStore = ManagedProxyKeychain(),
         verifyProfile: ((RemoteProxyProfile) async throws -> Void)? = nil,
         healthCheck: (@Sendable (UInt16) -> Bool)? = nil,
         retryDelay: @escaping @Sendable (Int) -> Duration = { .seconds(min($0 * 2, 15)) },
         attention: ((String) -> Void)? = nil,
         sshConfiguration: URL? = nil, appURL: URL = ProxyTransport.appURL) {
        let saved = SavedVPS.read(from: defaults)
        self.defaults = defaults
        self.managedKeychain = managedKeychain
        self.verifyProfile = verifyProfile
        managedEndpoints = defaults.dictionary(forKey: "managedEndpoints") as? [String: String] ?? [:]
        if let healthCheck {
            self.healthFailure = { port, _ in healthCheck(port) ? nil : "Проверка соединения через прокси не прошла." }
        } else {
            self.healthFailure = ProxyTransport.proxyCheckFailure
        }
        self.retryDelay = retryDelay
        self.attention = attention
        self.sshConfiguration = sshConfiguration
        self.appURL = appURL
        savedVPS = saved
        rememberPassword = (defaults.object(forKey: SavedVPS.rememberPasswordKey) as? Bool) ?? true
        probeDomain = defaults.string(forKey: "probeDomain") ?? ""
        bypassHostsText = defaults.string(forKey: Self.bypassHostsKey) ?? ""
        autoReconnectEnabled = defaults.bool(forKey: Self.autoReconnectKey)
        let savedMode = defaults.string(forKey: "activeProxyMode").flatMap(Mode.init(rawValue:)) ?? .password
        mode = savedMode
        routeBindings = defaults.array(forKey: "fallbackRouteBindings") as? [[String]] ?? []
        if defaults.object(forKey: "fallbackRouteBindings") == nil,
           !(defaults.stringArray(forKey: "fallbackProxyOrder") ?? []).isEmpty {
            notice = "После обновления выбери резерв заново в разделе «Дополнительно». Проверь адрес каждого сервера."
        }
        managedKinds = Set((defaults.stringArray(forKey: "savedManagedProxyKinds") ?? []).compactMap(ManagedProxyKind.init(rawValue:)))
        let storedLimit = defaults.integer(forKey: Self.reconnectLimitKey)
        autoReconnectLimit = Self.reconnectLimits.contains(storedLimit) ? storedLimit : Self.reconnectLimits[0]
        localPort = defaults.string(forKey: "localProxyPort") ?? "1080"
        ssh = SSHDraft(sshAddress: saved?.profile.address ?? "", sshLogin: saved?.profile.login ?? "",
                       sshPort: String(saved?.profile.port ?? 22), sshProfile: defaults.string(forKey: "sshProfileName") ?? "",
                       sshKey: defaults.string(forKey: "sshPrivateKeyPath").map { URL(fileURLWithPath: $0) })
    }

    private var currentVPS: VPSProfile? { ssh.currentVPS }
    private var profile: String { ssh.profile }
    private var sshKey: URL? { ssh.sshKey }

    var hasSavedPassword: Bool { hasSavedPassword(for: ssh) }

    func hasSavedPassword(for draft: SSHDraft) -> Bool {
        guard rememberPassword, let currentVPS = draft.currentVPS, let savedVPS else { return false }
        return savedVPS.hasPassword && savedVPS.profile == currentVPS
    }

    func canConnect(password: String) -> Bool {
        guard reconnectProgress == nil, !isBusy, !isInstalling, !isUpdatingPasswordStorage, proxyPort == nil else { return false }
        return hasConnectionInput(mode, password: password) ||
            configuredFallbackOrder.contains { hasConnectionInput($0, password: password) }
    }

    var configuredFallbackOrder: [Mode] {
        var seen = Set<Mode>()
        return Array(fallbackOrder.filter { allowsFallback($0) && seen.insert($0).inserted }.prefix(2))
    }

    func availableFallbackModes(password: String) -> [Mode] {
        Mode.allCases.filter { candidate in
            guard allowsFallback(candidate) else { return false }
            return hasConnectionInput(candidate, password: password)
        }
    }

    private func allowsFallback(_ candidate: Mode) -> Bool {
        guard candidate != mode else { return false }
        if let kind = candidate.managedKind { return hasManagedProfile(kind) && endpoint(for: candidate) != nil }
        guard !mode.isSSH else { return false }
        switch candidate {
        case .local:
            guard let port = ProxyTransport.localPort(localPort) else { return false }
            return defaults.integer(forKey: "confirmedLocalProxyPort") == Int(port) || fallbackOrder.contains(.local)
        case .key: return ProxyTransport.validSSHHost(profile)
        case .password: return currentVPS != nil
        case .shadowsocks, .hysteria: return false
        }
    }

    private func hasConnectionInput(_ target: Mode, password: String) -> Bool {
        switch target {
        case .password:
            return currentVPS != nil && (password.isEmpty ? hasSavedPassword : ProxyTransport.validSSHPassword(password))
        case .key: return ProxyTransport.validSSHHost(profile)
        case .local:
            guard let port = ProxyTransport.localPort(localPort) else { return false }
            return clientPort == nil || clientPort == port || !configuredFallbackOrder.isEmpty
        case .shadowsocks: return hasManagedProfile(.shadowsocks)
        case .hysteria: return hasManagedProfile(.hysteria)
        }
    }

    func hasManagedProfile(_ kind: ManagedProxyKind) -> Bool { managedKinds.contains(kind) }

    func importProxy(_ kind: ManagedProxyKind) async {
        guard !isBusy, !isInstalling, reconnectProgress == nil, !keepsLauncherOpen, proxyPort == nil else { return }
        isBusy = true
        defer { isBusy = false }
        connectionError = nil
        do {
            let link = kind == .shadowsocks ? shadowsocksLink : hysteriaLink
            let profile = try RemoteProxyProfile.parse(link, kind: kind)
            connectionPhase = "Проверяю маршрут через \(profile.endpoint)…"
            defer { connectionPhase = nil }
            try await verifyRoute(profile)
            try await remember(profile)
            if kind == .shadowsocks { shadowsocksLink = "" } else { hysteriaLink = "" }
            notice = "Подключение \(kind.title) сохранено в Связке ключей."
        } catch {
            connectionError = error.localizedDescription
        }
    }

    private func verifyRoute(_ profile: RemoteProxyProfile) async throws {
        if let verifyProfile { return try await verifyProfile(profile) }
        defer { stopOwnedProxy() }
        let generation = connectionGeneration
        let port = try await connectEmbedded(profile)
        if let failure = await checkRoute(port) { throw LauncherError.message(embeddedProxy?.failure ?? failure) }
        try confirmAttempt(generation: generation)
    }

    private func remember(_ profile: RemoteProxyProfile) async throws {
        do { try await managedKeychain.save(profile) }
        catch { throw LauncherError.message("Связка ключей не сохранила профиль. Подключение не заменено.") }
        invalidateRoute(profile.kind)
        installedProfiles[profile.kind] = profile
        managedKinds.insert(profile.kind)
        managedEndpoints[profile.kind.rawValue] = profile.endpoint
        persistProfiles()
    }

    private func persistProfiles() {
        defaults.set(managedKinds.map(\.rawValue).sorted(), forKey: "savedManagedProxyKinds")
        defaults.set(managedEndpoints, forKey: "managedEndpoints")
    }

    private func invalidateRoute(_ kind: ManagedProxyKind) {
        if mode.managedKind == kind { fallbackOrder = [] }
        else { fallbackOrder.removeAll { $0.managedKind == kind } }
    }

    func revealEndpoint(_ kind: ManagedProxyKind) async {
        guard hasManagedProfile(kind), !isBusy, !isInstalling, proxyPort == nil, reconnectProgress == nil else { return }
        isBusy = true
        defer { isBusy = false }
        guard let saved = try? await managedKeychain.profile(for: kind) else {
            connectionError = "Не удалось прочитать профиль из Связки ключей."
            return
        }
        managedEndpoints[kind.rawValue] = saved.endpoint
        persistProfiles()
    }

    func configuredProxyPort(for kind: ManagedProxyKind) async -> UInt16? {
        if let profile = installedProfiles[kind] { return profile.port }
        return (try? await managedKeychain.profile(for: kind))?.port
    }

    func prepareInstallation(kind: ManagedProxyKind, port: String, sshMode: Mode, draft: SSHDraft,
                             operation: VPSInstaller.Operation = .install) async {
        guard !isBusy, !isInstalling, !isUpdatingPasswordStorage, !keepsLauncherOpen, proxyPort == nil, reconnectProgress == nil else { return }
        isBusy = true
        defer { isBusy = false }
        installation = nil
        installationAccess = nil
        installationProgress = []
        installationError = nil
        do {
            guard let port = UInt16(port.trimmingCharacters(in: .whitespacesAndNewlines)), port >= 1024 else {
                throw LauncherError.message("Укажи порт от 1024 до 65535.")
            }
            let script = try VPSInstaller.script(for: operation)
            let removalTarget: (host: String, credentialSHA256: String)?
            if operation == .remove {
                let saved: RemoteProxyProfile?
                if let profile = installedProfiles[kind] { saved = profile }
                else { saved = try? await managedKeychain.profile(for: kind) }
                guard let saved else {
                    throw LauncherError.message("Сохранённый профиль недоступен. Проверь Связку ключей.")
                }
                guard saved.port == port else {
                    throw LauncherError.message("Для удаления укажи порт сохранённого подключения — \(saved.port).")
                }
                let digest = SHA256.hash(data: Data((saved.secret + "\n").utf8))
                removalTarget = (saved.host, digest.map { String(format: "%02x", $0) }.joined())
            } else {
                removalTarget = nil
            }
            let access: VPSInstaller.Access
            let target: String
            let password = draft.password
            let profile = draft.profile
            switch sshMode {
            case .password:
                guard let server = draft.currentVPS, password.isEmpty ? hasSavedPassword(for: draft) : ProxyTransport.validSSHPassword(password) else {
                    throw LauncherError.message("Проверь адрес, логин и пароль для SSH.")
                }
                if let expectedHost = removalTarget?.host, expectedHost.caseInsensitiveCompare(server.address) != .orderedSame {
                    throw LauncherError.message("Сохранённый профиль указывает на \(expectedHost). Введи SSH-данные этого VPS.")
                }
                let secret = try await passwordForVPS(server, enteredPassword: password)
                access = .password(server, secret)
                target = "\(server.login)@\(server.address):\(server.port)"
            case .key:
                guard ProxyTransport.validSSHHost(profile) else { throw LauncherError.message("Укажи SSH-профиль или адрес.") }
                access = .key(profile, draft.sshKey)
                target = profile
            default:
                throw LauncherError.message("Выбери пароль VPS или SSH-ключ.")
            }
            installationAccess = access
            installation = .init(script: script, target: target, kind: kind, port: port, operation: operation, removalTarget: removalTarget)
        } catch {
            installationError = error.localizedDescription
        }
    }

    func executePreparedVPSAction() async {
        guard !isInstalling, !isBusy, !keepsLauncherOpen, proxyPort == nil, reconnectProgress == nil,
              let installation, let access = installationAccess else { return }
        isInstalling = true
        installationError = nil
        installationProgress = ["Подключаюсь к VPS по SSH…"]
        defer { isInstalling = false; installationAccess = nil }
        do {
            if installation.operation == .remove {
                try await removePreparedProxy(installation, access: access)
                return
            }
            let profile = try await VPSInstaller.install(kind: installation.kind, port: installation.port, access: access, script: installation.script) {
                self.installationProgress.append($0)
            }
            installationProgress.append("Проверяю маршрут с этого Mac…")
            do {
                try await verifyRoute(profile)
            } catch {
                let transport = profile.kind == .hysteria ? "UDP" : "TCP"
                throw LauncherError.message("Сервис запущен, но проверка с Mac не прошла. \(error.localizedDescription) Проверь порт \(profile.port)/\(transport).")
            }
            installationProgress.append("Сервис запущен, маршрут проверен.")
            try await remember(profile)
            notice = "Профиль \(profile.kind.title) сохранён."
            installationProgress.append(notice)
        } catch {
            installationError = error.localizedDescription
        }
    }

    private func removePreparedProxy(_ installation: VPSInstallation, access: VPSInstaller.Access) async throws {
        guard let removalTarget = installation.removalTarget else {
            throw LauncherError.message("Не удалось подтвердить адрес сохранённого подключения.")
        }
        let kind = installation.kind
        try await VPSInstaller.remove(kind: kind, port: installation.port, access: access,
                                      expectedHost: removalTarget.host, expectedCredentialSHA256: removalTarget.credentialSHA256,
                                      script: installation.script,
                                      sshConfiguration: sshConfiguration) {
            self.installationProgress.append($0)
        }
        clearProfile(kind)
        let ready = "Служба \(kind.title) удалена. Профиль исключён из подключений."
        installationProgress.append(ready)
        notice = ready
        do {
            try await managedKeychain.delete(kind)
        } catch {
            installationProgress.append("Связка ключей не удалила старую запись \(kind.title). Её можно удалить вручную.")
        }
    }

    private func clearProfile(_ kind: ManagedProxyKind) {
        invalidateRoute(kind)
        installedProfiles.removeValue(forKey: kind)
        managedKinds.remove(kind)
        managedEndpoints.removeValue(forKey: kind.rawValue)
        persistProfiles()
    }

    func forgetProfile(_ kind: ManagedProxyKind) async {
        guard !isBusy, !isInstalling, !keepsLauncherOpen, proxyPort == nil, reconnectProgress == nil else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await managedKeychain.delete(kind)
            clearProfile(kind)
            connectionError = nil
            notice = "Профиль \(kind.title) удалён с Mac. Служба на VPS не изменена."
        } catch {
            connectionError = "Связка ключей не удалила профиль. Попробуй ещё раз."
        }
    }

    func dismissInstallation() {
        guard !isInstalling else { return }
        installation = nil
        installationAccess = nil
        installationProgress = []
        installationError = nil
    }

    var bypassHosts: [String]? { ProxyTransport.parseBypassHosts(bypassHostsText) }

    var canLaunch: Bool { !isBusy && proxyPort != nil && appInstalled && !appRunning && bypassHosts != nil }

    func setRememberPassword(_ enabled: Bool) {
        guard !isBusy, !isUpdatingPasswordStorage else { return }
        rememberPassword = enabled
        defaults.set(enabled, forKey: SavedVPS.rememberPasswordKey)
        guard !enabled else { return }

        isUpdatingPasswordStorage = true
        Task {
            defer { isUpdatingPasswordStorage = false }
            do {
                try await keychain.deletePassword()
                if let savedVPS { try saveProfile(savedVPS.profile, hasPassword: false) }
                notice = "Сохранённый пароль удалён из Связки ключей."
            } catch {
                notice = "Не удалось удалить запись из Связки ключей. Её можно удалить в приложении «Связка ключей»."
            }
        }
    }

    func startMonitoring() {
        guard monitoring == nil else { return }
        monitoring = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.refreshStatus()
                await self?.monitorProxy()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func refreshStatus() {
        if let router { routeStats = router.stats }
        appInstalled = FileManager.default.fileExists(atPath: appURL.path)
        let installedURL = appURL.resolvingSymlinksInPath()
        let runningInWorkspace = NSWorkspace.shared.runningApplications.contains {
            !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath() == installedURL
        }
        launchedHere = client?.reconcile() == true
        appRunning = runningInWorkspace || launchedHere

        if let client, !launchedHere {
            self.client = nil
            clientPort = nil
            clientProxyMode = nil
            clientPaused = false
            router?.stop()
            router = nil
            sessionBypass = []
            if let sessionActivity { ProcessInfo.processInfo.endActivity(sessionActivity); self.sessionActivity = nil }
            if interruption == nil {
                switch client.process.terminationStatus {
                case 0: notice = "Antigravity закрыт."
                case ManagedClient.signatureFailure: notice = "Не удалось проверить подпись Google. Проверь установку Antigravity в Программах."
                case let status: notice = "Antigravity завершился с кодом \(status)."
                }
            }
        }
        refreshStatistics()
    }

    private func refreshStatistics() {
        guard let connectionMeter, var current = connectionStatistics else { return }
        (current.sentBytes, current.receivedBytes) = connectionMeter.snapshot
        if current != connectionStatistics { connectionStatistics = current }
        let confirmed = sshTraffic?.confirmedConnections ?? 0
        if confirmed != confirmedSSHConnections { confirmedSSHConnections = confirmed }
    }

    func connect() async {
        let password = ssh.password
        guard canConnect(password: password) else { return }
        connectionPasswordTarget = currentVPS
        ssh.password = ""
        let primary = mode
        let reserves = configuredFallbackOrder
        let secret = await loadConnectionInputs(password: password, modes: [primary] + reserves)
        do {
            guard hasConnectionInput(primary, password: secret) else {
                throw SSHFailure(message: "Заполни данные для подключения «\(primary.title)».", requiresUser: true)
            }
            try await connectOnce(using: primary, password: secret, automatic: false, usesKeychain: password.isEmpty)
        } catch {
            connectionError = "\(primary.title) — \(error.localizedDescription)"
            let available = reserves.filter { canRetry($0, password: secret) }
            if !available.isEmpty {
                let retryPrimary = (error as? SSHFailure)?.requiresUser != true
                beginRetries(retryPrimary ? [primary] + available : available, password: secret, startingAt: retryPrimary ? 2 : 1)
            }
        }
    }

    private func loadConnectionInputs(password: String, modes: [Mode]) async -> String {
        isBusy = true
        defer { isBusy = false }
        for kind in modes.compactMap(\.managedKind) where installedProfiles[kind] == nil && hasManagedProfile(kind) {
            if let profile = try? await managedKeychain.profile(for: kind) {
                guard managedEndpoints[kind.rawValue].map({ $0 == profile.endpoint }) ?? true else { continue }
                installedProfiles[kind] = profile
                managedEndpoints[kind.rawValue] = profile.endpoint
                persistProfiles()
            }
        }
        if password.isEmpty, modes.contains(.password), let server = currentVPS, hasSavedPassword,
           let secret = try? await keychain.password(for: server) { return secret }
        return password
    }

    private func connectOnce(using target: Mode, password: String, automatic: Bool, usesKeychain: Bool = false) async throws {
        isBusy = true
        connectionPhase = target.isSSH ? "Открываю SSH-туннель…" : "Подключаю \(target.title)…"
        notice = ""
        if !automatic { connectionError = nil }
        defer { connectionPhase = nil; isBusy = false }

        do {
            let port: UInt16
            var vps: (server: VPSProfile, password: String)?
            switch target {
            case .password:
                guard let currentVPS, currentVPS == connectionPasswordTarget else { throw LauncherError.message("Проверь данные VPS.") }
                let secret = try await passwordForVPS(currentVPS, enteredPassword: password)
                vps = (currentVPS, secret)
                port = try await connectSSH(host: "\(currentVPS.login)@\(currentVPS.address)",
                                            authentication: .password(sshPort: currentVPS.port),
                                            password: secret, automatic: automatic)
            case .key:
                port = try await connectSSH(host: profile, authentication: .key(sshKey), automatic: automatic)
            case .local:
                guard let local = ProxyTransport.localPort(localPort), await checkSOCKS(local) else {
                    throw LauncherError.message("На указанном локальном порту не отвечает SOCKS5 без пароля. Проверь, что внешний прокси запущен.")
                }
                port = local
            case .shadowsocks, .hysteria:
                guard let kind = target.managedKind, let saved = installedProfiles[kind] else {
                    throw SSHFailure(message: "Профиль недоступен. Проверь Связку ключей или импортируй подключение заново.", requiresUser: true)
                }
                port = try await connectEmbedded(saved)
            }
            try Task.checkCancellation()
            let generation = connectionGeneration
            connectionPhase = "Проверяю маршрут через прокси…"
            let routeFailure = await checkRoute(port)
            try confirmAttempt(generation: generation)
            if let routeFailure {
                throw sshTraffic?.failure ?? SSHFailure(message: embeddedProxy?.failure ?? routeFailure, requiresUser: false)
            }
            refreshStatus()
            var saveWarning: String?
            if !automatic, let vps {
                connectionPhase = "Сохраняю настройки подключения…"
                saveWarning = await saveVPS(vps.server, password: vps.password, usesKeychain: usesKeychain)
                try confirmAttempt(generation: generation)
            }
            let meter = ConnectionMeter()
            let resuming = clientPaused
            if clientPaused, let client {
                guard let previousRouter = router else {
                    throw LauncherError.message("Потерян локальный адрес сеанса Antigravity.")
                }
                if !previousRouter.resume(upstreamPort: port, meter: meter) {
                    let listeningPort = previousRouter.port
                    previousRouter.stop()
                    let replacement = try await RoutingProxy.start(upstreamPort: port, bypassHosts: sessionBypass, listeningPort: listeningPort, meter: meter)
                    if self.client === client { router = replacement }
                    else { replacement.stop() }
                }
                try confirmAttempt(generation: generation)
                refreshStatus()
                if self.client === client {
                    guard client.process.isRunning, router?.isReady == true else {
                        throw LauncherError.message("Локальный прокси не готов возобновить сессию.")
                    }
                    guard client.setPaused(false) else {
                        client.finish()
                        throw SSHFailure(message: "Не удалось возобновить Antigravity. Запусти её снова после завершения сессии.", requiresUser: true)
                    }
                    clientPaused = false
                    clientPort = port
                    clientProxyMode = target
                }
            }
            connectionMeter = meter
            connectionStatistics = ConnectionStatistics(usesSSH: sshProcess != nil, startedAt: .now)
            proxyPort = port
            activeMode = target
            if target == .local { defaults.set(Int(port), forKey: "confirmedLocalProxyPort") }
            // Only the current connection can reuse its password without opening a background Keychain dialog.
            sessionPassword = vps?.password ?? password
            refreshStatistics()
            let restored = interruption != nil
            interruption = nil
            connectionError = nil
            notice = restored ? (resuming && launchedHere ? "Соединение восстановлено. Antigravity продолжает работу." : "Соединение восстановлено.") : "Прокси подключён."
            if target != mode { notice += " Работает резерв — \(target.title)." }
            if let saveWarning { notice += " " + saveWarning }
            nextHealthCheck = .now + .seconds(10)
            previousHealthFailure = false
            if Bundle.main.bundleURL.pathExtension == "app" {
                NSApp.dockTile.badgeLabel = nil
                let center = UNUserNotificationCenter.current()
                center.removeDeliveredNotifications(withIdentifiers: ["proxy-interrupted"])
                Task { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
            }
        } catch {
            stopOwnedProxy()
            throw error
        }
    }

    private func confirmAttempt(generation: Int) throws {
        try Task.checkCancellation()
        guard connectionGeneration == generation else {
            throw LauncherError.message("Попытка подключения прервана.")
        }
        if let ssh = sshProcess, !ssh.process.isRunning { throw sshFailure(ssh.process) }
        if let embeddedProxy, !embeddedProxy.process.isRunning {
            throw LauncherError.message(embeddedProxy.failure ?? "Процесс прокси завершился (код \(embeddedProxy.process.terminationStatus)).")
        }
    }

    private func passwordForVPS(_ server: VPSProfile, enteredPassword: String) async throws -> String {
        if !enteredPassword.isEmpty { return enteredPassword }
        guard let saved = try? await keychain.password(for: server) else {
            try? saveProfile(server, hasPassword: false)
            throw SSHFailure(message: "Пароль в Связке ключей недоступен. Введи его вручную.", requiresUser: true)
        }
        return saved
    }

    private func saveVPS(_ server: VPSProfile, password: String, usesKeychain: Bool) async -> String? {
        var passwordSaved = usesKeychain
        var warning: String?
        if rememberPassword && !usesKeychain {
            do {
                try await keychain.save(password, for: server)
                passwordSaved = true
            } catch {
                warning = "Связка ключей не сохранила пароль."
            }
        }
        do {
            try saveProfile(server, hasPassword: passwordSaved)
        } catch {
            return "Не удалось сохранить настройки VPS."
        }
        return warning
    }

    private func saveProfile(_ server: VPSProfile, hasPassword: Bool) throws {
        let record = SavedVPS(profile: server, hasPassword: hasPassword)
        try record.write(to: defaults)
        savedVPS = record
    }

    func launch() async {
        refreshStatus()
        guard canLaunch, let port = proxyPort, let bypassHosts else { return }
        isBusy = true
        isStartingClient = true
        notice = "Проверяю подпись Google и прокси…"
        defer { isBusy = false; isStartingClient = false }

        do {
            if let failure = await checkRoute(port) { throw LauncherError.message(failure) }
            refreshStatus()
            guard !appRunning else {
                throw LauncherError.message("Закрой уже открытый Antigravity перед новым запуском.")
            }
            guard proxyPort == port else {
                throw LauncherError.message("Прокси отключился перед запуском.")
            }

            // Electron applies a sandbox to its helpers. A launcher sandbox prevents that on macOS.
            guard let supervisor = Bundle.main.executableURL else { throw LauncherError.message("Открой лаунчер из приложения.") }
            try await startClient(supervisor: supervisor, port: port, bypassHosts: bypassHosts)
            notice = "Запускаю Antigravity через локальный SOCKS5."
            refreshStatus()
        } catch {
            notice = error.localizedDescription
        }
    }

    func startClient(supervisor: URL, port: UInt16, bypassHosts: [String]) async throws {
        let generation = connectionGeneration
        guard let connectionMeter else { throw LauncherError.message("Прокси отключился перед запуском.") }
        let server = try await RoutingProxy.start(upstreamPort: port, bypassHosts: bypassHosts, meter: connectionMeter)
        let managed: ManagedClient
        do {
            managed = try await ManagedClient.start(
                supervisor: supervisor, arguments: ProxyTransport.clientArguments(port: server.port, bypassHosts: bypassHosts),
                environment: ProxyTransport.clientEnvironment(port: server.port, inherited: ProcessInfo.processInfo.environment, bypassHosts: bypassHosts)
            ) {
                self.refreshStatus()
                return self.connectionGeneration == generation && self.proxyPort == port && !self.appRunning && server.isReady
            }
        } catch {
            server.stop()
            throw error
        }
        router = server
        routeStats = RouteStats()
        sessionBypass = bypassHosts
        client = managed
        clientPort = port
        clientProxyMode = activeMode
        launchedHere = true
        sessionActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "Контроль соединения Antigravity")
        managed.process.terminationHandler = { [weak self] _ in Task { @MainActor in self?.refreshStatus() } }
    }

    func closeClient(forcePaused: Bool = false) {
        guard let client, client.process.isRunning else { return }
        if clientPaused {
            if forcePaused { client.finish() }
        } else if client.rootIsAlive, let app = NSRunningApplication(processIdentifier: client.pid), app.terminate() {
            notice = "Запрошено закрытие Antigravity. Если появится окно сохранения, ответь в нём."
        } else {
            notice = "Antigravity пока не принял запрос на закрытие. Попробуй ещё раз."
        }
    }

    func disconnect() {
        refreshStatus()
        guard !keepsLauncherOpen, !isBusy else { return }
        stopOwnedProxy()
        connectionError = nil
        guard cleanupWarning == nil else { notice = ""; return }
        notice = mode == .local ? "Подключение к внешнему SOCKS5 отключено." : "Прокси остановлен."
    }

    func monitorProxy(now: ContinuousClock.Instant = .now) async {
        guard (!isBusy || isStartingClient), let port = proxyPort, now >= nextHealthCheck else { return }
        let generation = connectionGeneration
        nextHealthCheck = now + .seconds(10)
        if let router, !router.isReady {
            connectionLost("Локальный прокси перестал принимать соединения.")
            return
        }
        let failure = await checkRoute(port)
        guard generation == connectionGeneration, proxyPort == port else { return }
        if let failure, previousHealthFailure {
            connectionLost(sshTraffic?.failure?.message ?? embeddedProxy?.failure ?? failure)
        } else {
            previousHealthFailure = failure != nil
        }
    }

    private func connectionLost(_ reason: String) {
        guard proxyPort != nil else { return }
        let lostAt = ContinuousClock.now
        router?.setEnabled(false)
        var detail = reason
        if let client, client.process.isRunning {
            if client.setPaused(true) {
                clientPaused = true
            } else {
                client.finish()
                detail += " Сессию пришлось завершить."
            }
        }
        let password = sessionPassword
        stopOwnedProxy(at: lostAt)
        interruption = detail
        connectionError = nil
        notice = ""
        let reserves = configuredFallbackOrder
        let routes = ([mode] + reserves).filter { canRetry($0, password: password) }
        if (autoReconnectEnabled || !reserves.isEmpty), !routes.isEmpty {
            beginRetries(routes, password: password)
        } else {
            notifyInterruption()
        }
    }

    func cancelReconnect() {
        reconnectTask?.cancel()
    }

    private func canRetry(_ target: Mode, password: String) -> Bool {
        if let kind = target.managedKind { return installedProfiles[kind] != nil }
        return (target != .password || !password.isEmpty) && hasConnectionInput(target, password: password)
    }

    private func beginRetries(_ routes: [Mode], password: String, startingAt: Int = 1) {
        guard reconnectTask == nil, let first = routes.first else { return }
        let limit = Self.reconnectLimits.contains(autoReconnectLimit) ? autoReconnectLimit : Self.reconnectLimits[0]
        reconnectProgress = .init(attempt: startingAt, limit: limit, mode: first)
        reconnectTask = Task { [weak self] in
            await self?.retryConnection(routes, password: password, limit: limit, startingAt: startingAt)
        }
    }

    private func retryConnection(_ routes: [Mode], password: String, limit: Int, startingAt: Int) async {
        defer { reconnectProgress = nil; connectionPhase = nil; reconnectTask = nil }
        var exhausted: [String] = []
        do {
            for (index, route) in routes.enumerated() {
                let firstAttempt = index == 0 ? startingAt : 1
                for attempt in firstAttempt...limit {
                    reconnectProgress = .init(attempt: attempt, limit: limit, mode: route)
                    connectionPhase = index > 0 && attempt == 1
                        ? "Перехожу на резерв — \(route.title)…"
                        : "Жду перед следующей попыткой…"
                    try await Task.sleep(for: retryDelay(attempt))
                    while isBusy || isUpdatingPasswordStorage { try await Task.sleep(for: .milliseconds(100)) }
                    try Task.checkCancellation()
                    do {
                        try await connectOnce(using: route, password: password, automatic: true)
                        return
                    } catch {
                        try Task.checkCancellation()
                        let detail = "\(route.title) — \(error.localizedDescription)"
                        connectionError = detail
                        if let failure = error as? SSHFailure, failure.requiresUser {
                            exhausted.append(detail)
                            break
                        }
                        if attempt == limit {
                            exhausted.append("Исчерпано \(limit) попыток. \(detail)")
                        }
                    }
                }
            }
        } catch {
            notice = "Автопереподключение остановлено."
            return
        }
        connectionError = exhausted.joined(separator: "\n")
        // The notification uses the inactive state so it can offer a manual retry.
        reconnectProgress = nil
        notifyInterruption()
    }

    private func notifyInterruption() {
        let message = [interruptionMessage, connectionError].compactMap { $0 }.joined(separator: "\n")
        guard !message.isEmpty else { return }
        attention?(message)
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        NSApp.dockTile.badgeLabel = "!"
        NSApp.requestUserAttention(.informationalRequest)
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = LauncherLifecycle.lossCategory
        content.title = "Antigravity Proxy потерял соединение"
        content.body = message
        content.sound = .default
        let request = UNNotificationRequest(identifier: "proxy-interrupted", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    var interruptionMessage: String? {
        interruption.map { reason in
            guard clientPaused else { return reason }
            return reason + (reconnectProgress == nil ? " Antigravity на паузе. Переподключись, чтобы продолжить." : " Antigravity на паузе.")
        }
    }

    func stopOwnedProxy(at instant: ContinuousClock.Instant = .now) {
        router?.setEnabled(false)
        if connectionMeter != nil {
            refreshStatistics()
            connectionStatistics?.endedAt = instant
            connectionMeter = nil
        }
        connectionGeneration += 1
        sessionPassword = ""
        let owned = sshProcess ?? embeddedProxy?.transport
        sshProcess = nil
        sshTraffic = nil
        embeddedProxy = nil
        if let owned, !owned.stop(port: proxyPort) {
            cleanupWarning = "Не удалось подтвердить остановку предыдущего транспорта или удаление его настроек. Проверь процессы и локальный порт."
        }
        proxyPort = nil
        activeMode = nil
    }

    private func checkRoute(_ port: UInt16) async -> String? {
        let check = healthFailure
        let host = probeHost
        let generation = connectionGeneration
        let result = await Task.detached { check(port, host) }.value
        if connectionGeneration == generation {
            lastProbe = result ?? "HTTPS · 204"
        }
        return result
    }
}


// Keep transport startup separate from routing and retry decisions.
extension LauncherModel {
    private func connectEmbedded(_ profile: RemoteProxyProfile) async throws -> UInt16 {
        guard let port = await Task.detached(operation: ProxyTransport.freeLoopbackPort).value else {
            throw LauncherError.message("Не удалось подобрать свободный локальный порт.")
        }
        try Task.checkCancellation()
        let generation = connectionGeneration
        let run = try await Task.detached { try EmbeddedProxy.start(profile, port: port) }.value
        guard generation == connectionGeneration, !Task.isCancelled else {
            run.transport.stop()
            throw CancellationError()
        }
        embeddedProxy = run
        run.process.terminationHandler = { [weak self] process in
            Task { @MainActor in
                guard let self, let current = self.embeddedProxy, current.process === process, self.proxyPort != nil else { return }
                self.connectionLost(current.failure ?? "Процесс \(profile.kind.title) завершился (код \(process.terminationStatus)).")
            }
        }
        let deadline = ContinuousClock.now + .seconds(15)
        while run.process.isRunning, ContinuousClock.now < deadline {
            if await checkSOCKS(port) {
                let pid = run.transport.pid
                let ownsPort = await Task.detached { ProxyTransport.sshOwnsPort(port, pid: pid) }.value
                if ownsPort && run.transport.isAlive {
                    try run.transport.removeConfiguration()
                    return port
                }
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        let detail = run.process.isRunning ? "Локальный SOCKS5 не ответил вовремя." :
            "Процесс прокси завершился (код \(run.process.terminationStatus))."
        throw LauncherError.message(run.failure ?? detail)
    }

    private func connectSSH(host: String, authentication: ProxyTransport.SSHAuthentication, password: String? = nil,
                            automatic: Bool) async throws -> UInt16 {
        let selectedPort: UInt16?
        if let clientPort, clientProxyMode?.isSSH == true { selectedPort = clientPort }
        else { selectedPort = await Task.detached(operation: ProxyTransport.freeLoopbackPort).value }
        guard let port = selectedPort else {
            throw LauncherError.message("Не удалось подобрать свободный локальный порт.")
        }
        let config = sshConfiguration.map { ["-F", $0.path] } ?? []
        let arguments = ["ssh"] + config + ProxyTransport.sshArguments(
            host: host, port: port, authentication: authentication, automatic: automatic,
            hasExplicitConfig: sshConfiguration != nil
        )
        let diagnostics = Pipe()
        let meter = SSHTrafficMeter(port: port, healthHost: probeHost)
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        if password != nil {
            guard let executable = Bundle.main.executableURL else {
                throw LauncherError.message("Не удалось передать пароль. Запусти лаунчер из файла .app.")
            }
            environment = ProxyTransport.passwordSSHEnvironment(executable: executable, inherited: environment)
        }
        try Task.checkCancellation()
        let generation = connectionGeneration
        let transport = try await Task.detached { [environment] in
            try ManagedTransport.start(arguments: arguments, environment: environment,
                                       payload: Data((password ?? "").utf8), diagnostics: diagnostics)
        }.value
        guard generation == connectionGeneration, !Task.isCancelled else {
            transport.stop()
            throw CancellationError()
        }
        let process = transport.process
        process.terminationHandler = { [weak self] ssh in
            Task { @MainActor in
                await Self.waitForSSHDiagnostics(meter)
                guard let self, self.sshProcess?.process === ssh, self.proxyPort != nil else { return }
                self.connectionLost(self.sshFailure(ssh).message)
            }
        }
        sshProcess = transport
        sshTraffic = meter
        diagnostics.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                meter.finish()
            } else {
                meter.consume(data)
            }
        }
        let deadline = ContinuousClock.now + .seconds(password == nil || automatic ? 12 : 120)
        while ContinuousClock.now < deadline && process.isRunning {
            if await checkSOCKS(port) {
                let pid = transport.pid
                let ownsPort = await Task.detached { ProxyTransport.sshOwnsPort(port, pid: pid) }.value
                if ownsPort && transport.isAlive { return port }
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        if !process.isRunning {
            await Self.waitForSSHDiagnostics(meter)
            throw sshFailure(process)
        }
        throw sshTraffic?.failure ?? SSHFailure(message: "SSH не открыл локальный SOCKS5 до истечения времени ожидания.", requiresUser: false)
    }

    private func sshFailure(_ process: Process) -> SSHFailure {
        sshTraffic?.failure ?? SSHFailure(message: "SSH-соединение с VPS завершилось (код \(process.terminationStatus)).", requiresUser: false)
    }

    private static func waitForSSHDiagnostics(_ meter: SSHTrafficMeter) async {
        let deadline = ContinuousClock.now + .milliseconds(150)
        while !meter.isFinished && ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(15)) } catch { return }
        }
    }

    private func checkSOCKS(_ port: UInt16) async -> Bool {
        await Task.detached { ProxyTransport.acceptsLocalSOCKS(port: port) }.value
    }
}
