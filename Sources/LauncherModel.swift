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

        // Keep the original raw values for persisted connection and fallback settings.
        var title: String {
            switch self {
            case .password: tr(rawValue, "VPS password")
            case .key: tr(rawValue, "SSH key or profile")
            case .local: tr(rawValue, "Local SOCKS5")
            case .shadowsocks, .hysteria: rawValue
            }
        }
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
    var quickLaunch: Bool {
        didSet { defaults.set(quickLaunch, forKey: "quickLaunch") }
    }
    var offersQuickLaunch: Bool {
        quickLaunch && interruption == nil && appInstalled && !appRunning && !keepsLauncherOpen && bypassHosts != nil
    }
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
            self.healthFailure = { port, _ in healthCheck(port) ? nil : tr("Проверка соединения через прокси не прошла.", "The proxy connection check failed.") }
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
        quickLaunch = defaults.bool(forKey: "quickLaunch")
        autoReconnectEnabled = defaults.bool(forKey: Self.autoReconnectKey)
        let savedMode = defaults.string(forKey: "activeProxyMode").flatMap(Mode.init(rawValue:)) ?? .password
        mode = savedMode
        routeBindings = defaults.array(forKey: "fallbackRouteBindings") as? [[String]] ?? []
        if defaults.object(forKey: "fallbackRouteBindings") == nil,
           !(defaults.stringArray(forKey: "fallbackProxyOrder") ?? []).isEmpty {
            notice = tr("После обновления выбери резерв заново в разделе «Дополнительно». Проверь адрес каждого сервера.", "Select your fallback routes again under Advanced after updating. Check each server address.")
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
            connectionPhase = tr("Проверяю маршрут через \(profile.endpoint)…", "Checking the route through \(profile.endpoint)…")
            defer { connectionPhase = nil }
            try await verifyRoute(profile)
            try await remember(profile)
            if kind == .shadowsocks { shadowsocksLink = "" } else { hysteriaLink = "" }
            notice = tr("Подключение \(kind.title) сохранено в Связке ключей.", "Saved the \(kind.title) connection in Keychain.")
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
        catch { throw LauncherError.message(tr("Связка ключей не сохранила профиль. Подключение не заменено.", "Could not save the profile in Keychain. The existing connection is unchanged.")) }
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
            connectionError = tr("Не удалось прочитать профиль из Связки ключей.", "Could not read the profile from Keychain.")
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
                throw LauncherError.message(tr("Укажи порт от 1024 до 65535.", "Enter a port from 1024 to 65535."))
            }
            let script = try VPSInstaller.script(for: operation)
            let removalTarget: (host: String, credentialSHA256: String)?
            if operation == .remove {
                let saved: RemoteProxyProfile?
                if let profile = installedProfiles[kind] { saved = profile }
                else { saved = try? await managedKeychain.profile(for: kind) }
                guard let saved else {
                    throw LauncherError.message(tr("Сохранённый профиль недоступен. Проверь Связку ключей.", "Saved profile unavailable. Check Keychain."))
                }
                guard saved.port == port else {
                    throw LauncherError.message(tr("Для удаления укажи порт сохранённого подключения — \(saved.port).", "To remove this service, enter the saved port (\(saved.port))."))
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
                    throw LauncherError.message(tr("Проверь адрес, логин и пароль для SSH.", "Check the SSH address, username and password."))
                }
                if let expectedHost = removalTarget?.host, expectedHost.caseInsensitiveCompare(server.address) != .orderedSame {
                    throw LauncherError.message(tr("Сохранённый профиль указывает на \(expectedHost). Введи SSH-данные этого VPS.", "The saved profile points to \(expectedHost). Enter the SSH credentials for that VPS."))
                }
                let secret = try await passwordForVPS(server, enteredPassword: password)
                access = .password(server, secret)
                target = "\(server.login)@\(server.address):\(server.port)"
            case .key:
                guard ProxyTransport.validSSHHost(profile) else { throw LauncherError.message(tr("Укажи SSH-профиль или адрес.", "Enter an SSH profile or address.")) }
                access = .key(profile, draft.sshKey)
                target = profile
            default:
                throw LauncherError.message(tr("Выбери пароль VPS или SSH-ключ.", "Choose a VPS password or SSH key."))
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
        installationProgress = [tr("Подключаюсь к VPS по SSH…", "Connecting to the VPS over SSH…")]
        defer { isInstalling = false; installationAccess = nil }
        do {
            if installation.operation == .remove {
                try await removePreparedProxy(installation, access: access)
                return
            }
            let profile = try await VPSInstaller.install(kind: installation.kind, port: installation.port, access: access, script: installation.script) {
                self.installationProgress.append($0)
            }
            installationProgress.append(tr("Проверяю маршрут с этого Mac…", "Checking the route from this Mac…"))
            do {
                try await verifyRoute(profile)
            } catch {
                let transport = profile.kind == .hysteria ? "UDP" : "TCP"
                throw LauncherError.message(tr("Сервис запущен, но проверка с Mac не прошла. \(error.localizedDescription) Проверь порт \(profile.port)/\(transport).", "The service is running, but the check from this Mac failed. \(error.localizedDescription) Check port \(profile.port)/\(transport)."))
            }
            installationProgress.append(tr("Сервис запущен, маршрут проверен.", "Service running. Route verified."))
            try await remember(profile)
            notice = tr("Профиль \(profile.kind.title) сохранён.", "Saved the \(profile.kind.title) profile.")
            installationProgress.append(notice)
        } catch {
            installationError = error.localizedDescription
        }
    }

    private func removePreparedProxy(_ installation: VPSInstallation, access: VPSInstaller.Access) async throws {
        guard let removalTarget = installation.removalTarget else {
            throw LauncherError.message(tr("Не удалось подтвердить адрес сохранённого подключения.", "Could not confirm the saved connection address."))
        }
        let kind = installation.kind
        try await VPSInstaller.remove(kind: kind, port: installation.port, access: access,
                                      expectedHost: removalTarget.host, expectedCredentialSHA256: removalTarget.credentialSHA256,
                                      script: installation.script,
                                      sshConfiguration: sshConfiguration) {
            self.installationProgress.append($0)
        }
        clearProfile(kind)
        let ready = tr("Служба \(kind.title) удалена. Профиль исключён из подключений.", "Removed the \(kind.title) service and excluded its profile from connections.")
        installationProgress.append(ready)
        notice = ready
        do {
            try await managedKeychain.delete(kind)
        } catch {
            installationProgress.append(tr("Связка ключей не удалила старую запись \(kind.title). Её можно удалить вручную.", "Could not delete the old \(kind.title) entry from Keychain. You can remove it manually."))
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
            notice = tr("Профиль \(kind.title) удалён с Mac. Служба на VPS не изменена.", "Removed the \(kind.title) profile from this Mac. The VPS service is unchanged.")
        } catch {
            connectionError = tr("Связка ключей не удалила профиль. Попробуй ещё раз.", "Could not delete the profile from Keychain. Try again.")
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
                notice = tr("Сохранённый пароль удалён из Связки ключей.", "Removed the saved password from Keychain.")
            } catch {
                notice = tr("Не удалось удалить запись из Связки ключей. Её можно удалить в приложении «Связка ключей».", "Could not remove the entry from Keychain. You can delete it in Keychain Access.")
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
                case 0: notice = tr("Antigravity закрыт.", "Antigravity closed.")
                case ManagedClient.signatureFailure: notice = tr("Не удалось проверить подпись Google. Проверь установку Antigravity в Программах.", "Could not verify the Google signature. Check the Antigravity installation in Applications.")
                case let status: notice = tr("Antigravity завершился с кодом \(status).", "Antigravity exited with code \(status).")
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

    func connect(launchAfterConnection: Bool = false) async {
        let password = ssh.password
        guard canConnect(password: password) else { return }
        let shouldLaunch = launchAfterConnection && offersQuickLaunch
        connectionPasswordTarget = currentVPS
        ssh.password = ""
        let primary = mode
        let reserves = configuredFallbackOrder
        let secret = await loadConnectionInputs(password: password, modes: [primary] + reserves)
        do {
            guard hasConnectionInput(primary, password: secret) else {
                throw SSHFailure(message: tr("Заполни данные для подключения «\(primary.title)».", "Enter the connection details for \(primary.title)."), requiresUser: true)
            }
            try await connectOnce(using: primary, password: secret, automatic: false, usesKeychain: password.isEmpty)
            if shouldLaunch { await launch() }
        } catch {
            connectionError = "\(primary.title) — \(error.localizedDescription)"
            let available = reserves.filter { canRetry($0, password: secret) }
            if !available.isEmpty {
                let retryPrimary = (error as? SSHFailure)?.requiresUser != true
                beginRetries(retryPrimary ? [primary] + available : available, password: secret, startingAt: retryPrimary ? 2 : 1, launchAfterConnection: shouldLaunch)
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
        connectionPhase = target.isSSH ? tr("Открываю SSH-туннель…", "Opening SSH tunnel…") : tr("Подключаю \(target.title)…", "Connecting to \(target.title)…")
        notice = ""
        if !automatic { connectionError = nil }
        defer { connectionPhase = nil; isBusy = false }

        do {
            let port: UInt16
            var vps: (server: VPSProfile, password: String)?
            switch target {
            case .password:
                guard let currentVPS, currentVPS == connectionPasswordTarget else { throw LauncherError.message(tr("Проверь данные VPS.", "Check your VPS details.")) }
                let secret = try await passwordForVPS(currentVPS, enteredPassword: password)
                vps = (currentVPS, secret)
                port = try await connectSSH(host: "\(currentVPS.login)@\(currentVPS.address)",
                                            authentication: .password(sshPort: currentVPS.port),
                                            password: secret, automatic: automatic)
            case .key:
                port = try await connectSSH(host: profile, authentication: .key(sshKey), automatic: automatic)
            case .local:
                guard let local = ProxyTransport.localPort(localPort), await checkSOCKS(local) else {
                    throw LauncherError.message(tr("На указанном локальном порту не отвечает SOCKS5 без пароля. Проверь, что внешний прокси запущен.", "No passwordless SOCKS5 proxy responded on the specified local port. Check that the external proxy is running."))
                }
                port = local
            case .shadowsocks, .hysteria:
                guard let kind = target.managedKind, let saved = installedProfiles[kind] else {
                    throw SSHFailure(message: tr("Профиль недоступен. Проверь Связку ключей или импортируй подключение заново.", "Profile unavailable. Check Keychain or import the connection again."), requiresUser: true)
                }
                port = try await connectEmbedded(saved)
            }
            try Task.checkCancellation()
            let generation = connectionGeneration
            connectionPhase = tr("Проверяю маршрут через прокси…", "Checking the proxy route…")
            let routeFailure = await checkRoute(port)
            try confirmAttempt(generation: generation)
            if let routeFailure {
                throw sshTraffic?.failure ?? SSHFailure(message: embeddedProxy?.failure ?? routeFailure, requiresUser: false)
            }
            refreshStatus()
            var saveWarning: String?
            if !automatic, let vps {
                connectionPhase = tr("Сохраняю настройки подключения…", "Saving connection settings…")
                saveWarning = await saveVPS(vps.server, password: vps.password, usesKeychain: usesKeychain)
                try confirmAttempt(generation: generation)
            }
            let meter = ConnectionMeter()
            let resuming = clientPaused
            if clientPaused, let client {
                guard let previousRouter = router else {
                    throw LauncherError.message(tr("Потерян локальный адрес сеанса Antigravity.", "Lost the local address of the Antigravity session."))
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
                        throw LauncherError.message(tr("Локальный прокси не готов возобновить сессию.", "The local proxy is not ready to resume the session."))
                    }
                    guard client.setPaused(false) else {
                        client.finish()
                        throw SSHFailure(message: tr("Не удалось возобновить Antigravity. Запусти её снова после завершения сессии.", "Could not resume Antigravity. Relaunch it after the session ends."), requiresUser: true)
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
            notice = restored ? (resuming && launchedHere ? tr("Соединение восстановлено. Antigravity продолжает работу.", "Connection restored. Antigravity has resumed.") : tr("Соединение восстановлено.", "Connection restored.")) : tr("Прокси подключён.", "Proxy connected.")
            if target != mode { notice += tr(" Работает резерв — \(target.title).", " Using fallback via \(target.title).") }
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
            throw LauncherError.message(tr("Попытка подключения прервана.", "Connection attempt interrupted."))
        }
        if let ssh = sshProcess, !ssh.process.isRunning { throw sshFailure(ssh.process) }
        if let embeddedProxy, !embeddedProxy.process.isRunning {
            throw LauncherError.message(embeddedProxy.failure ?? tr("Процесс прокси завершился (код \(embeddedProxy.process.terminationStatus)).", "The proxy process exited with code \(embeddedProxy.process.terminationStatus)."))
        }
    }

    private func passwordForVPS(_ server: VPSProfile, enteredPassword: String) async throws -> String {
        if !enteredPassword.isEmpty { return enteredPassword }
        guard let saved = try? await keychain.password(for: server) else {
            try? saveProfile(server, hasPassword: false)
            throw SSHFailure(message: tr("Пароль в Связке ключей недоступен. Введи его вручную.", "Password unavailable in Keychain. Enter it manually."), requiresUser: true)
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
                warning = tr("Связка ключей не сохранила пароль.", "Could not save the password in Keychain.")
            }
        }
        do {
            try saveProfile(server, hasPassword: passwordSaved)
        } catch {
            return tr("Не удалось сохранить настройки VPS.", "Could not save VPS settings.")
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
        notice = tr("Проверяю подпись Google и прокси…", "Verifying the Google signature and proxy…")
        defer { isBusy = false; isStartingClient = false }

        do {
            if let failure = await checkRoute(port) { throw LauncherError.message(failure) }
            refreshStatus()
            guard !appRunning else {
                throw LauncherError.message(tr("Закрой уже открытый Antigravity перед новым запуском.", "Quit the running instance of Antigravity before launching it again."))
            }
            guard proxyPort == port else {
                throw LauncherError.message(tr("Прокси отключился перед запуском.", "The proxy disconnected before launch."))
            }

            // Electron applies a sandbox to its helpers. A launcher sandbox prevents that on macOS.
            guard let supervisor = Bundle.main.executableURL else { throw LauncherError.message(tr("Открой лаунчер из приложения.", "Open the launcher from its app bundle.")) }
            try await startClient(supervisor: supervisor, port: port, bypassHosts: bypassHosts)
            notice = tr("Запускаю Antigravity через локальный SOCKS5.", "Starting Antigravity through local SOCKS5.")
            refreshStatus()
        } catch {
            notice = error.localizedDescription
        }
    }

    func startClient(supervisor: URL, port: UInt16, bypassHosts: [String]) async throws {
        let generation = connectionGeneration
        guard let connectionMeter else { throw LauncherError.message(tr("Прокси отключился перед запуском.", "The proxy disconnected before launch.")) }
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
        sessionActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: tr("Контроль соединения Antigravity", "Monitor the Antigravity connection"))
        managed.process.terminationHandler = { [weak self] _ in Task { @MainActor in self?.refreshStatus() } }
    }

    func closeClient(forcePaused: Bool = false) {
        guard let client, client.process.isRunning else { return }
        if clientPaused {
            if forcePaused { client.finish() }
        } else if client.rootIsAlive, let app = NSRunningApplication(processIdentifier: client.pid), app.terminate() {
            notice = tr("Запрошено закрытие Antigravity. Если появится окно сохранения, ответь в нём.", "Asked Antigravity to quit. Respond to any prompts to save changes.")
        } else {
            notice = tr("Antigravity пока не принял запрос на закрытие. Попробуй ещё раз.", "Antigravity has not accepted the quit request yet. Try again.")
        }
    }

    func disconnect() {
        refreshStatus()
        guard !keepsLauncherOpen, !isBusy else { return }
        stopOwnedProxy()
        connectionError = nil
        guard cleanupWarning == nil else { notice = ""; return }
        notice = mode == .local ? tr("Подключение к внешнему SOCKS5 отключено.", "Disconnected from the external SOCKS5 proxy.") : tr("Прокси остановлен.", "Proxy stopped.")
    }

    private(set) var networkAvailable = true
    private var networkLossCount = 0
    var waitingForNetwork: Bool { !networkAvailable && reconnectProgress != nil }

    func networkDidChange(available: Bool) {
        if networkAvailable && !available { networkLossCount += 1 }
        networkAvailable = available
        scheduleWakeCheck()
    }

    func scheduleWakeCheck() {
        if proxyPort != nil { nextHealthCheck = .now }
    }

    func monitorProxy(now: ContinuousClock.Instant = .now) async {
        guard (!isBusy || isStartingClient), let port = proxyPort, now >= nextHealthCheck else { return }
        let generation = connectionGeneration
        nextHealthCheck = now + .seconds(10)
        if let router, !router.isReady {
            connectionLost(tr("Локальный прокси перестал принимать соединения.", "The local proxy stopped accepting connections."))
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
                detail += tr(" Сессию пришлось завершить.", " The session had to be terminated.")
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

    private func beginRetries(_ routes: [Mode], password: String, startingAt: Int = 1, launchAfterConnection: Bool = false) {
        guard reconnectTask == nil, let first = routes.first else { return }
        let limit = Self.reconnectLimits.contains(autoReconnectLimit) ? autoReconnectLimit : Self.reconnectLimits[0]
        reconnectProgress = .init(attempt: startingAt, limit: limit, mode: first)
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            await retryConnection(routes, password: password, limit: limit, startingAt: startingAt)
            if launchAfterConnection && !Task.isCancelled && proxyPort != nil { await launch() }
        }
    }

    private func retryConnection(_ routes: [Mode], password: String, limit: Int, startingAt: Int) async {
        defer { reconnectProgress = nil; connectionPhase = nil; reconnectTask = nil }
        var exhausted: [String] = []
        do {
            for (index, route) in routes.enumerated() {
                let firstAttempt = index == 0 ? startingAt : 1
                var attempt = firstAttempt
                while attempt <= limit {
                    reconnectProgress = .init(attempt: attempt, limit: limit, mode: route)
                    connectionPhase = index > 0 && attempt == 1
                        ? tr("Перехожу на резерв — \(route.title)…", "Switching to fallback via \(route.title)…")
                        : tr("Жду перед следующей попыткой…", "Waiting to retry…")
                    if networkAvailable { try await Task.sleep(for: retryDelay(attempt)) }
                    while !networkAvailable || isBusy || isUpdatingPasswordStorage {
                        try await Task.sleep(for: .milliseconds(networkAvailable ? 100 : 500))
                    }
                    try Task.checkCancellation()
                    let lossesBeforeAttempt = networkLossCount
                    do {
                        try await connectOnce(using: route, password: password, automatic: true)
                        return
                    } catch {
                        try Task.checkCancellation()
                        if networkLossCount != lossesBeforeAttempt && (error as? SSHFailure)?.requiresUser != true {
                            continue
                        }
                        let detail = "\(route.title) — \(error.localizedDescription)"
                        connectionError = detail
                        if let failure = error as? SSHFailure, failure.requiresUser {
                            exhausted.append(detail)
                            break
                        }
                        if attempt == limit {
                            exhausted.append(tr("Исчерпано \(limit) попыток. \(detail)", "All \(limit) attempts failed. \(detail)"))
                        }
                        attempt += 1
                    }
                }
            }
        } catch {
            notice = tr("Автопереподключение остановлено.", "Automatic reconnection stopped.")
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
        content.title = tr("Antigravity Proxy потерял соединение", "Antigravity Proxy lost its connection")
        content.body = message
        content.sound = .default
        let request = UNNotificationRequest(identifier: "proxy-interrupted", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    var interruptionMessage: String? {
        interruption.map { reason in
            guard clientPaused else { return reason }
            return reason + (reconnectProgress == nil ? tr(" Antigravity на паузе. Переподключись, чтобы продолжить.", " Antigravity is paused. Reconnect to continue.") : tr(" Antigravity на паузе.", " Antigravity is paused."))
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
            cleanupWarning = tr("Не удалось подтвердить остановку предыдущего транспорта или удаление его настроек. Проверь процессы и локальный порт.", "Could not confirm that the previous transport stopped or its settings were removed. Check running processes and the local port.")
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
            throw LauncherError.message(tr("Не удалось подобрать свободный локальный порт.", "Could not find a free local port."))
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
                self.connectionLost(current.failure ?? tr("Процесс \(profile.kind.title) завершился (код \(process.terminationStatus)).", "The \(profile.kind.title) process exited with code \(process.terminationStatus)."))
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
        let detail = run.process.isRunning ? tr("Локальный SOCKS5 не ответил вовремя.", "Local SOCKS5 timed out.") :
            tr("Процесс прокси завершился (код \(run.process.terminationStatus)).", "The proxy process exited with code \(run.process.terminationStatus).")
        throw LauncherError.message(run.failure ?? detail)
    }

    private func connectSSH(host: String, authentication: ProxyTransport.SSHAuthentication, password: String? = nil,
                            automatic: Bool) async throws -> UInt16 {
        let selectedPort: UInt16?
        if let clientPort, clientProxyMode?.isSSH == true { selectedPort = clientPort }
        else { selectedPort = await Task.detached(operation: ProxyTransport.freeLoopbackPort).value }
        guard let port = selectedPort else {
            throw LauncherError.message(tr("Не удалось подобрать свободный локальный порт.", "Could not find a free local port."))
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
                throw LauncherError.message(tr("Не удалось передать пароль. Запусти лаунчер из файла .app.", "Could not pass the password. Open the launcher from its .app bundle."))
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
        throw sshTraffic?.failure ?? SSHFailure(message: tr("SSH не открыл локальный SOCKS5 до истечения времени ожидания.", "SSH timed out while opening the local SOCKS5 proxy."), requiresUser: false)
    }

    private func sshFailure(_ process: Process) -> SSHFailure {
        sshTraffic?.failure ?? SSHFailure(message: tr("SSH-соединение с VPS завершилось (код \(process.terminationStatus)).", "The SSH connection to the VPS ended with code \(process.terminationStatus)."), requiresUser: false)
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
