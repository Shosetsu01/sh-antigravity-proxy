import AppKit
import Darwin
import Foundation
import os

@MainActor
enum SessionChecks {
    static func runAction(_ action: String) async throws -> Bool {
        let runner = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        if action == ManagedClient.supervisorArgument {
            exit(ManagedClient.supervise(bootstrap: runner, arguments: []))
        }
        if action == ManagedClient.executeArgument {
            let fixture = ProcessInfo.processInfo.environment["LAUNCHER_TEST_APP"].map { URL(fileURLWithPath: $0) } ?? runner
            exit(ManagedClient.executeAfterRelease(arguments: ["fixture-root"]) { fixture })
        }
        guard ["session-checks", "ssh-session-checks", "fixture-root", "fixture-child", "fixture-sibling", "fixture-owner"].contains(action) else { return false }
        // Layout checks may switch the language in another copy of this test executable.
        // Keep notification assertions in this process independent of those changes.
        if action == "session-checks" || action == "ssh-session-checks" {
            let defaults = UserDefaults.standard
            var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            arguments[AppLanguage.key] = "ru"
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        }
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["LAUNCHER_TEST_DIR"], let port = env["LAUNCHER_TEST_PORT"].flatMap(UInt16.init),
              let bundle = env["LAUNCHER_TEST_BUNDLE"] else {
            throw LauncherError.message("Запусти интеграционную проверку из test_proxy_transport.py.")
        }
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        switch action {
        case "session-checks":
            try await checkAvailableReserve()
            try await testSession(runner: runner, folder: dir, port: port, appURL: URL(fileURLWithPath: bundle))
            try await testQuickFallback(folder: dir, port: port, appURL: URL(fileURLWithPath: bundle))
            try await testStartup(folder: dir, port: port, appURL: URL(fileURLWithPath: bundle))
            try await testAutomaticReconnect(port: port, appURL: URL(fileURLWithPath: bundle))
        case "ssh-session-checks":
            let appURL = URL(fileURLWithPath: bundle)
            try await ProfileChecks.run(folder: dir, appURL: appURL)
            try await testBackupProfile(runner: runner, folder: dir, appURL: appURL)
            try await testSSHSession(runner: runner, folder: dir, appURL: appURL)
            try await testFallback(runner: runner, folder: dir, port: port, appURL: appURL)
        case "fixture-owner":
            let client = try await ManagedClient.start(supervisor: runner, arguments: [], environment: env) { true }
            try String(client.pid).write(to: dir.appendingPathComponent("orphan-pid"), atomically: true, encoding: .utf8)
            _exit(0) // Simulate a launcher crash, without running Swift destructors.
        default:
            if action == "fixture-root" {
                _ = try start(runner, "fixture-child")
                runFixtureApp(port: port, counter: dir.appendingPathComponent(action))
                return true
            }
            if action == "fixture-child", let bypass = env["no_proxy"], bypass == env["NO_PROXY"] {
                try bypass.write(to: dir.appendingPathComponent("child-no-proxy"), atomically: true, encoding: .utf8)
                try env["ALL_PROXY"]?.write(to: dir.appendingPathComponent("child-proxy"), atomically: true, encoding: .utf8)
            }
            try sendHeartbeats(port: port, counter: dir.appendingPathComponent(action))
        }
        return true
    }

    private actor ProfileFixture: ManagedProxyStore {
        var profiles: [ManagedProxyKind: RemoteProxyProfile] = [:]
        func profile(for kind: ManagedProxyKind) -> RemoteProxyProfile? { profiles[kind] }
        func save(_ profile: RemoteProxyProfile) throws {
            if profile.host == "locked.example" { throw LauncherError.message("locked") }
            profiles[profile.kind] = profile
        }
        func delete(_ kind: ManagedProxyKind) { profiles.removeValue(forKey: kind) }
    }

    private static func checkAvailableReserve() async throws {
        let suite = "test.antigravity-proxy.reserve." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProfileFixture()
        let server = VPSProfile(address: "main.example", login: "root", port: 22)
        try SavedVPS(profile: server, hasPassword: false).write(to: defaults)
        defaults.set([LauncherModel.Mode.hysteria.rawValue], forKey: "fallbackProxyOrder")
        defaults.set([ManagedProxyKind.hysteria.rawValue], forKey: "savedManagedProxyKinds")
        let model = LauncherModel(defaults: defaults, managedKeychain: store, verifyProfile: { profile in
            if profile.host == "offline.example" { throw LauncherError.message("offline") }
        })
        precondition(model.configuredFallbackOrder.isEmpty && model.availableFallbackModes(password: "").isEmpty)
        model.ssh.password = "fixture"
        var draft = model.ssh
        draft.sshAddress = "other.example"
        precondition(draft.password.isEmpty)
        draft.sshKey = URL(fileURLWithPath: "/tmp/example")
        model.dismissInstallation()
        precondition(model.ssh.currentVPS == server && model.ssh.password == "fixture" && model.ssh.sshKey == nil)
        for field in [\SSHDraft.sshAddress, \SSHDraft.sshLogin, \SSHDraft.sshPort] {
            let old = model.ssh[keyPath: field]
            model.ssh.password = "fixture"
            model.ssh[keyPath: field] = old + "1"
            precondition(model.ssh.password.isEmpty)
            model.ssh[keyPath: field] = old
        }
        func load(_ host: String) async {
            model.hysteriaLink = "hy2://fixture-password@" + host + ":443"
            await model.importProxy(.hysteria)
        }
        await load("reserve.example")
        precondition(model.connectionError == nil && model.endpoint(for: .hysteria) == "reserve.example:443")
        model.fallbackOrder = [.hysteria]
        for host in ["offline.example", "locked.example"] {
            await load(host)
            precondition(model.connectionError != nil && model.configuredFallbackOrder == [.hysteria])
            let reopened = LauncherModel(defaults: defaults, managedKeychain: store)
            precondition(reopened.endpoint(for: .hysteria) == "reserve.example:443" && reopened.configuredFallbackOrder == [.hysteria])
        }
        model.ssh.sshPort = "2222"
        precondition(model.configuredFallbackOrder.isEmpty)
        model.fallbackOrder = [.hysteria]
        await load("new.example")
        precondition(model.configuredFallbackOrder.isEmpty)
        model.fallbackOrder = [.hysteria]
        await model.forgetProfile(.hysteria)
        let stored = await store.profile(for: .hysteria)
        precondition(stored == nil && !model.hasManagedProfile(.hysteria) && model.configuredFallbackOrder.isEmpty)
        print("Проверены черновик SSH, привязка резерва, ошибки маршрута и хранилища, локальное удаление.")
    }

    private static func testBackupProfile(runner: URL, folder: URL, appURL: URL) async throws {
        let suite = "test.reserve." + UUID().uuidString
        let first = UserDefaults(suiteName: suite)!
        let second = UserDefaults(suiteName: suite + ".other")!
        defer {
            first.removePersistentDomain(forName: suite)
            second.removePersistentDomain(forName: suite + ".other")
        }
        let config = folder.appendingPathComponent("reserve_config")
        let working = try String(contentsOf: folder.appendingPathComponent("ssh_config"), encoding: .utf8)
        try working.write(to: config, atomically: true, encoding: .utf8)
        let lost = OSAllocatedUnfairLock(initialState: false)
        let build: (UUID?) -> LauncherModel? = { scope in
            LauncherModel(defaults: scope == nil ? first : second, scope: scope,
                          healthCheck: { port in !lost.withLock { $0 } && ProxyTransport.acceptsLocalSOCKS(port: port) },
                          retryDelay: { _ in .milliseconds(50) }, sshConfiguration: config, appURL: appURL)
        }
        let library = ProfileLibrary(root: first, factory: build)
        let original = library.selectedID
        library.save("South", renaming: false)
        let backup = library.selectedID
        library.model.mode = .key
        library.model.ssh.sshProfile = "loopback-secondary"
        await library.model.connect()
        precondition(library.model.proxyPort != nil)
        library.model.disconnect()
        library.select(original)
        library.model.mode = .key
        library.model.ssh.sshProfile = "loopback-test"
        precondition(library.model.profileReserve == nil)
        library.model.bypassHostsText = "*.internal.example"
        precondition((try? library.target(backup)) == nil)
        second.set("*.internal.example", forKey: LauncherModel.bypassHostsKey)
        library.model.profileReserve = try library.target(backup).binding
        let restored = ProfileLibrary(root: first, factory: build)
        let model = restored.model
        precondition(model.profileReserve?.id == backup)
        defer { model.cancelReconnect(); model.closeClient(forcePaused: true); model.stopOwnedProxy() }
        await model.connect()
        guard let port = model.proxyPort else { throw LauncherError.message(model.notice) }
        let path = folder.appendingPathComponent("child-proxy")
        if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
        try await model.startClient(supervisor: runner, port: port, bypassHosts: model.bypassHosts!)
        try await eventually("Missing fixture port") { FileManager.default.fileExists(atPath: path.path) }
        let url = try String(contentsOf: path, encoding: .utf8)
        let listener = UInt16(URL(string: url)!.port!)
        let closed = ProxyTransport.freeLoopbackPort()!
        try ("Host loopback-test\n Port \(closed)\n" + working).write(to: config, atomically: true, encoding: .utf8)
        lost.withLock { $0 = true }
        await model.monitorProxy(now: .now + .seconds(15))
        await model.monitorProxy(now: .now + .seconds(30))
        precondition(model.clientPaused)
        lost.withLock { $0 = false }
        try await eventually("Second SSH server did not restore the session") {
            model.activeReserveTitle == "South" && !model.clientPaused && model.reconnectProgress == nil
        }
        precondition(restored.selectedID == original && model.usingFallback && model.menuRoute.contains("South"))
        precondition(ProxyTransport.acceptsLocalSOCKS(port: listener))
        try working.write(to: config, atomically: true, encoding: .utf8)
        await model.checkPrimary()
        precondition(!model.primaryReady)
        model.networkDidChange(available: false)
        model.networkDidChange(available: true)
        await model.checkPrimary()
        precondition(!model.primaryReady)
        await model.checkPrimary()
        precondition(model.primaryReady)
        await model.checkPrimary(switchNow: true)
        precondition(!model.usingFallback && model.activeReserveTitle == nil && ProxyTransport.acceptsLocalSOCKS(port: listener))
        second.set("*.changed.example", forKey: LauncherModel.bypassHostsKey)
        try ("Host loopback-test\n Port \(closed)\n" + working).write(to: config, atomically: true, encoding: .utf8)
        lost.withLock { $0 = true }
        await model.monitorProxy(now: .now + .seconds(15))
        await model.monitorProxy(now: .now + .seconds(30))
        try await eventually("Expected rejected backup") { model.reconnectProgress == nil }
        precondition(model.proxyPort == nil && model.clientPaused && model.connectionError != nil)
        second.set("*.internal.example", forKey: LauncherModel.bypassHostsKey)
        let bothDown = "Host loopback-test loopback-secondary\n Port \(closed)\n" + working
        try bothDown.write(to: config, atomically: true, encoding: .utf8)
        lost.withLock { $0 = false }
        await model.connect()
        try await eventually("Both SSH endpoints should be unavailable") { model.reconnectProgress == nil }
        precondition(model.clientPaused && model.proxyPort == nil && model.activeReserveTitle == nil)
        try working.write(to: config, atomically: true, encoding: .utf8)
        await model.connect()
        precondition(!model.clientPaused && !model.usingFallback && model.proxyPort != nil)
        precondition(ProxyTransport.acceptsLocalSOCKS(port: listener))
        print("Both SSH endpoints down, paused session and recovery on original listener OK")
        model.disconnectOnExit = true
        model.closeClient()
        try await eventually("Fixture still active") { model.refreshStatus(); return !model.keepsLauncherOpen }
        print("Two SSH profiles, fixed listener, policy rejection, network reset and confirmed return OK")
    }

    private static func testSSHSession(runner: URL, folder: URL, appURL: URL) async throws {
        let suite = "test.antigravity-proxy." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let secondarySuite = suite + ".secondary"
        let secondary = UserDefaults(suiteName: secondarySuite)!
        defer { secondary.removePersistentDomain(forName: secondarySuite) }
        let library = ProfileLibrary(root: defaults) { scope in
            LauncherModel(defaults: scope == nil ? defaults : secondary, scope: scope,
                          healthCheck: ProxyTransport.acceptsLocalSOCKS, retryDelay: { _ in .seconds(1) },
                          sshConfiguration: folder.appendingPathComponent("ssh_config"), appURL: appURL)
        }
        let original = library.selectedID
        library.save("Secondary", renaming: false)
        let other = library.selectedID
        library.model.bypassHostsText = "*.secondary.example"
        library.select(original)
        let model = library.model
        model.bypassHostsText = "*.primary.example"
        model.mode = .key
        model.ssh.sshProfile = "loopback-test"
        model.autoReconnectEnabled = true
        defer { model.stopOwnedProxy() }
        await model.connect()
        guard let port = model.proxyPort else { throw LauncherError.message(model.notice) }
        precondition(model.connectionStatistics?.usesSSH == true && model.connectionStatistics?.isActive == true)
        try await model.startClient(supervisor: runner, port: port, bypassHosts: model.bypassHosts!)
        let listing = Process()
        let out = Pipe()
        listing.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        listing.arguments = ["-nP", "-iTCP@127.0.0.1:\(port)", "-sTCP:LISTEN", "-t"]
        listing.standardOutput = out
        try listing.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        listing.waitUntilExit()
        guard listing.terminationStatus == 0,
              let pid = pid_t(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw LauncherError.message("Не найден процесс тестового SSH-соединения.")
        }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        var parent = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_ppid > 1,
              proc_pidinfo(pid_t(info.pbi_ppid), PROC_PIDTBSDINFO, 0, &parent, size) == size,
              parent.pbi_ppid == UInt32(getpid()),
              ProxyTransport.sshOwnsPort(port, pid: pid), kill(pid, SIGTERM) == 0 else {
            throw LauncherError.message("Не подтверждено владение тестовым SSH.")
        }
        try await eventually("Событие завершения OpenSSH потерялось") { model.clientPaused && model.interruption != nil }
        library.select(other)
        await library.check(connect: true)
        precondition(other != original && library.selectedID == original && library.model === model)
        precondition(library.results.isEmpty && model.bypassHostsText == "*.primary.example")
        precondition(model.connectionStatistics?.usesSSH == true && model.connectionStatistics?.isActive == false)
        try await eventually("Автоповтор SSH не восстановил сессию") {
            model.proxyPort == port && !model.clientPaused && model.launchedHere && model.reconnectProgress == nil
        }
        model.disconnectOnExit = true
        model.closeClient()
        try await eventually("Сессия после переподключения SSH не закрылась") { model.refreshStatus(); return !model.keepsLauncherOpen }
        precondition(model.proxyPort == nil)
        try await eventually("Локальный порт SSH остался открыт") { !ProxyTransport.acceptsLocalSOCKS(port: port) }
        print("OpenSSH: обрыв, пауза, автоматический повторный вход по ключу на том же порту и освобождение порта проверены.")
    }

    private static func runFixtureApp(port: UInt16, counter: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        DispatchQueue.global().async { try? sendHeartbeats(port: port, counter: counter) }
        app.run()
    }

    private static func testFallback(runner: URL, folder: URL, port: UInt16, appURL: URL) async throws {
        let suite = "test.antigravity-proxy.fallback." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let checked = OSAllocatedUnfairLock(initialState: [UInt16]())
        let fail = OSAllocatedUnfairLock(initialState: (primary: false, backup: false))
        var notifications: [String] = []
        let model = LauncherModel(defaults: defaults, healthCheck: { candidate in
            checked.withLock { $0.append(candidate) }
            return !fail.withLock { candidate == port ? $0.primary : $0.backup }
        }, retryDelay: { _ in .milliseconds(50) }, attention: { notifications.append($0) },
          sshConfiguration: folder.appendingPathComponent("ssh_config"), appURL: appURL)
        model.mode = .local
        model.localPort = String(port)
        model.ssh.sshProfile = "loopback-test"
        model.ssh.sshAddress = "127.0.0.1"
        model.ssh.sshLogin = "fixture"
        model.ssh.sshPort = String(ProxyTransport.freeLoopbackPort()!)
        model.fallbackOrder = [.password, .key]
        let reopened = LauncherModel(defaults: defaults)
        precondition(reopened.mode == .local && reopened.fallbackOrder == [.key] &&
                     reopened.localPort == String(port) && reopened.ssh.sshProfile == "loopback-test")
        defer { model.cancelReconnect(); model.closeClient(forcePaused: true); model.stopOwnedProxy() }
        model.ssh.password = "fixture-test"
        await model.connect()
        precondition(model.activeMode == .local && model.proxyPort == port)
        let urlFile = folder.appendingPathComponent("child-proxy")
        if FileManager.default.fileExists(atPath: urlFile.path) { try FileManager.default.removeItem(at: urlFile) }
        try await model.startClient(supervisor: runner, port: port, bypassHosts: [])
        var clientPort: UInt16?
        try await eventually("Тестовый клиент не получил порт маршрутизатора") {
            guard let text = try? String(contentsOf: urlFile, encoding: .utf8),
                  let endpoint = URL(string: text), let endpointPort = endpoint.port else { return false }
            clientPort = UInt16(exactly: endpointPort)
            return clientPort != nil
        }
        let listener = clientPort!
        fail.withLock { $0.primary = true }
        let now = ContinuousClock.now
        await model.monitorProxy(now: now + .seconds(20))
        await model.monitorProxy(now: now + .seconds(40))
        precondition(model.clientPaused && !ProxyTransport.acceptsLocalSOCKS(port: listener))
        var attempted: [LauncherModel.Mode] = []
        try await eventually("Второй резерв SSH не восстановил сессию") {
            if let route = model.reconnectProgress?.mode, attempted.last != route { attempted.append(route) }
            return model.activeMode == .key && !model.clientPaused && model.reconnectProgress == nil
        }
        precondition(attempted == [.local, .password, .key])
        precondition(model.menuRoute == "Резерв 2 · SSH")
        precondition(!model.menuRoute.contains("loopback-test") && !model.menuRoute.contains("fixture"))
        precondition(model.proxyPort != port && model.launchedHere && ProxyTransport.acceptsLocalSOCKS(port: listener))
        let first = checked.withLock { $0 }
        precondition(first.count == 9 && first.dropLast().allSatisfy { $0 == port } && notifications.isEmpty)
        let fallbackPort = model.proxyPort
        fail.withLock { $0.primary = false }
        await model.checkPrimary()
        await model.checkPrimary()
        precondition(model.primaryReady && model.proxyPort == fallbackPort)
        fail.withLock { $0.primary = true }
        await model.checkPrimary(switchNow: true)
        precondition(model.primaryFailed && model.proxyPort == fallbackPort && !model.clientPaused)
        fail.withLock { $0.primary = false }
        await model.checkPrimary()
        await model.checkPrimary()
        await model.checkPrimary(switchNow: true)
        precondition(!model.usingFallback && model.proxyPort == port && model.activeMode == .local)
        precondition(model.menuRoute == "Основной · SOCKS5")
        precondition(ProxyTransport.acceptsLocalSOCKS(port: listener) && !ProxyTransport.acceptsLocalSOCKS(port: fallbackPort!))
        fail.withLock { $0.primary = true; $0.backup = true }
        await model.monitorProxy(now: now + .seconds(60))
        await model.monitorProxy(now: now + .seconds(80))
        try await eventually("Исчерпание обоих маршрутов не завершило попытки") { notifications.count == 1 && model.reconnectProgress == nil }
        precondition(model.clientPaused && model.proxyPort == nil && !ProxyTransport.acceptsLocalSOCKS(port: listener))
        precondition(model.menuRoute == "Нет активного маршрута")
        precondition([LauncherModel.Mode.key, .local, .password].allSatisfy { notifications[0].contains($0.title) })
        model.closeClient(forcePaused: true)
        try await eventually("Не завершилась тестовая сессия резерва") { model.refreshStatus(); return !model.keepsLauncherOpen }
        print("Два резерва: строгая очередь, пауза, тот же порт после переключения и одно уведомление после исчерпания всех.")
    }

    private nonisolated static func sendHeartbeats(port: UInt16, counter: URL) throws {
        var count = 0
        while ProxyTransport.acceptsLocalSOCKS(port: port) {
            count += 1
            try String(count).write(to: counter, atomically: true, encoding: .utf8)
            usleep(40_000)
        }
    }

    private static func start(_ program: URL, _ action: String) throws -> Process {
        let p = Process()
        p.executableURL = program
        p.arguments = [action]
        p.standardInput = FileHandle.nullDevice
        try p.run()
        return p
    }

    private static func eventually(_ description: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw LauncherError.message(description) }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private static func checkAbandonedLaunch(runner: URL, folder: URL) async throws {
        let supervisor = Process()
        let commands = Pipe()
        let replies = Pipe()
        supervisor.executableURL = runner
        supervisor.arguments = [ManagedClient.supervisorArgument]
        supervisor.standardInput = commands
        supervisor.standardOutput = replies
        try supervisor.run()
        defer { try? commands.fileHandleForWriting.close() }
        let data = replies.fileHandleForReading.readData(ofLength: MemoryLayout<pid_t>.size)
        guard data.count == MemoryLayout<pid_t>.size else { throw LauncherError.message("Нет PID ожидающего процесса.") }
        let pid = data.withUnsafeBytes { $0.loadUnaligned(as: pid_t.self) }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        precondition(proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_ppid == UInt32(supervisor.processIdentifier))
        precondition(kill(supervisor.processIdentifier, SIGKILL) == 0)
        supervisor.waitUntilExit()
        try await eventually("Клиент пережил потерю защиты до разрешения на запуск") { kill(pid, 0) == -1 && errno == ESRCH }
        precondition(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("fixture-root").path))
    }

    private static func testSession(runner: URL, folder: URL, port: UInt16, appURL: URL) async throws {
        try await checkAbandonedLaunch(runner: runner, folder: folder)
        let suite = "test.antigravity-proxy." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let route = OSAllocatedUnfairLock(initialState: true)
        let model = LauncherModel(defaults: defaults, healthCheck: { _ in route.withLock { $0 } },
                                  retryDelay: { _ in .seconds(2) }, appURL: appURL)
        model.mode = .local
        model.localPort = String(port)
        model.bypassHostsText = "*.work.example"
        let sibling = try start(runner, "fixture-sibling")
        defer { if sibling.isRunning { sibling.terminate() } }
        func read(_ name: String) -> String {
            (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        func count(_ name: String) -> Int { Int(read(name)) ?? 0 }
        func transfer() throws {
            let proxy = read("child-proxy")
            guard let url = URL(string: proxy), url.scheme == "socks5h", url.host == "127.0.0.1", url.port != nil else {
                throw LauncherError.message("У тестового клиента нет локального SOCKS-адреса.")
            }
            let curl = Process()
            curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            curl.arguments = ["-q", "--fail", "--silent", "--max-time", "4", "--noproxy", "", "--proxy", proxy,
                              "--output", "/dev/null", "http://payload.example.invalid/"]
            try curl.run()
            curl.waitUntilExit()
            guard curl.terminationStatus == 0 else { throw LauncherError.message("Тестовый клиент не передал данные через relay.") }
            model.refreshStatus()
        }
        precondition(model.connectionStatistics == nil)
        model.refreshStatus()
        precondition(!model.quickLaunch && !model.offersQuickLaunch)
        model.quickLaunch = true
        precondition(LauncherModel(defaults: defaults).quickLaunch)
        precondition(model.offersQuickLaunch)
        route.withLock { $0 = false }
        await model.connect(launchAfterConnection: true)
        precondition(model.proxyPort == nil && !model.keepsLauncherOpen && model.connectionError != nil)
        route.withLock { $0 = true }
        await model.connect(launchAfterConnection: true)
        precondition(model.keepsLauncherOpen && !model.offersQuickLaunch)
        precondition(model.proxyPort == port)
        let initial = model.connectionStatistics!
        let now = ContinuousClock.now
        precondition(initial.sentBytes == 0 && initial.receivedBytes == 0 && initial.isActive && !initial.usesSSH)
        precondition(initial.elapsed(at: now + .seconds(2)) - initial.elapsed(at: now) == .seconds(2))
        defer { model.closeClient(forcePaused: true) }
        try await eventually("Не запустились тестовые процессы") { count("fixture-child") > 1 && count("fixture-root") > 1 }
        precondition(read("child-no-proxy") == "localhost,127.0.0.1,::1,work.example,.work.example")
        try transfer()
        let transferred = model.connectionStatistics!
        precondition(transferred.sentBytes > 0 && transferred.receivedBytes > transferred.sentBytes)
        let lifecycle = LauncherLifecycle()
        lifecycle.model = model
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let guardView = LauncherWindowGuard.GuardView()
        window.contentView = guardView
        guardView.locked = model.isInstalling
        var opened = 0
        lifecycle.openLauncher = { opened += 1 }
        precondition(window.styleMask.contains(.closable))
        precondition(!lifecycle.applicationShouldTerminateAfterLastWindowClosed(application))
        precondition(!lifecycle.applicationShouldHandleReopen(application, hasVisibleWindows: false) && opened == 1)
        precondition(lifecycle.applicationShouldTerminate(application) == .terminateCancel && opened == 2)
        precondition(model.menuState == .connected)

        route.withLock { $0 = false }
        await model.monitorProxy(now: .now + .seconds(20))
        precondition(model.proxyPort == port && !model.clientPaused)
        await model.monitorProxy(now: .now + .seconds(40))
        precondition(model.clientPaused && model.proxyPort == nil && model.interruption != nil)
        try LauncherLayoutChecks.checkPaused(model: model)
        let frozen = model.connectionStatistics!
        precondition(!frozen.isActive && frozen.sentBytes == transferred.sentBytes && frozen.receivedBytes == transferred.receivedBytes)
        precondition(frozen.elapsed(at: .now) == frozen.elapsed(at: .now + .seconds(120)))
        let rootCount = count("fixture-root")
        let childCount = count("fixture-child")
        let siblingCount = count("fixture-sibling")
        try await eventually("Посторонний процесс тоже остановлен") { count("fixture-sibling") > siblingCount + 3 }
        precondition(count("fixture-root") == rootCount && count("fixture-child") == childCount)
        precondition(model.keepsLauncherOpen && lifecycle.applicationShouldTerminate(application) == .terminateCancel)
        model.closeClient()
        await model.connect()
        precondition(model.clientPaused && model.proxyPort == nil && count("fixture-child") == childCount)
        precondition(model.connectionStatistics == frozen)
        model.localPort = String(port == 1080 ? 1081 : 1080)
        precondition(!model.canConnect(password: ""))
        model.localPort = String(port)
        route.withLock { $0 = true }
        let reconnectStarted = ContinuousClock.now
        await model.connect()
        precondition(!model.clientPaused && model.interruption == nil && model.proxyPort == port)
        try await eventually("Сессия не возобновилась") { count("fixture-root") > rootCount && count("fixture-child") > childCount }
        precondition(model.connectionStatistics!.sentBytes == 0 && model.connectionStatistics!.receivedBytes == 0 && model.connectionStatistics!.isActive)
        precondition(model.connectionStatistics!.elapsed(at: reconnectStarted) == .zero)
        try transfer()
        let beforeClose = model.connectionStatistics!

        model.closeClient()
        try await eventually("Штатное закрытие Antigravity не сработало") { model.refreshStatus(); return !model.keepsLauncherOpen }
        precondition(model.proxyPort == port && sibling.isRunning)
        precondition(model.connectionStatistics == beforeClose)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("child-proxy"))
        try await model.startClient(supervisor: runner, port: port, bypassHosts: model.bypassHosts!)
        try await eventually("Новый клиент не получил адрес прокси") { !read("child-proxy").isEmpty }
        try transfer()
        let reopened = model.connectionStatistics!
        precondition(reopened.sentBytes == beforeClose.sentBytes * 2 && reopened.receivedBytes == beforeClose.receivedBytes * 2)
        let observed = ContinuousClock.now
        precondition(reopened.elapsed(at: observed) == beforeClose.elapsed(at: observed))
        model.autoReconnectEnabled = true
        route.withLock { $0 = false }
        await model.monitorProxy(now: .now + .seconds(20))
        await model.monitorProxy(now: .now + .seconds(40))
        try await eventually("Не началось автопереподключение") { model.clientPaused && model.connectionPhase != nil }
        try LauncherLayoutChecks.checkPaused(model: model)
        model.cancelReconnect()
        try await eventually("Не отменилась автоматическая попытка") { model.reconnectProgress == nil }
        model.closeClient(forcePaused: true)
        try await eventually("Лаунчер продолжает блокировать выход") { model.refreshStatus(); return !model.keepsLauncherOpen }
        guardView.locked = model.keepsLauncherOpen
        precondition(window.styleMask.contains(.closable) && lifecycle.applicationShouldTerminate(application) == .terminateNow)
        let broken = try await ManagedClient.start(supervisor: runner, arguments: [], environment: ProcessInfo.processInfo.environment) { true }
        precondition(broken.reconcile() && kill(broken.process.processIdentifier, SIGKILL) == 0)
        try await eventually("Клиент пережил отдельно упавший процесс защиты") { !broken.reconcile() && !broken.rootIsAlive }
        let owner = try start(runner, "fixture-owner")
        owner.waitUntilExit()
        precondition(owner.terminationStatus == 0)
        guard let orphan = pid_t(read("orphan-pid")) else { throw LauncherError.message("Нет PID осиротевшего клиента.") }
        try await eventually("Клиент пережил аварийный выход лаунчера") { kill(orphan, 0) == -1 && errno == ESRCH }
        print("Обрыв, пауза клиента и его команды, закрытие окна и ⌘Q, восстановление на прежнем порту и аварийный выход проверены.")
    }

    private static func testQuickFallback(folder: URL, port: UInt16, appURL: URL) async throws {
        let heartbeat = folder.appendingPathComponent("fixture-root")
        try Data().write(to: heartbeat, options: .atomic)
        let suite = "test.antigravity-proxy.quick." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = LauncherModel(defaults: defaults, healthCheck: { $0 == port },
                                  retryDelay: { _ in .milliseconds(50) }, appURL: appURL)
        defer { model.cancelReconnect(); model.closeClient(forcePaused: true); model.stopOwnedProxy() }
        model.refreshStatus()
        model.quickLaunch = true
        model.mode = .shadowsocks // No saved profile. Only the local fallback can succeed.
        model.localPort = String(port)
        model.fallbackOrder = [.local]
        model.networkDidChange(available: false)
        await model.connect(launchAfterConnection: true)
        precondition(model.waitingForNetwork && !model.keepsLauncherOpen)
        model.cancelReconnect()
        try await eventually("Резерв не отменился") { model.reconnectProgress == nil }
        precondition(!model.keepsLauncherOpen && model.proxyPort == nil)
        model.networkDidChange(available: true)
        precondition(!model.waitingForNetwork && model.reconnectProgress == nil)
        await model.connect(launchAfterConnection: true)
        try await eventually("Редактор не запустился через резерв") {
            guard let text = try? String(contentsOf: heartbeat, encoding: .utf8), let count = Int(text) else { return false }
            return count > 2 && model.launchedHere && !model.isBusy
        }
        precondition(model.activeMode == .local && model.proxyPort == port)
        model.closeClient()
        try await eventually("Редактор не закрылся") { model.refreshStatus(); return !model.keepsLauncherOpen }
        print("Быстрый запуск через резерв и отмена проверены.")
    }

    private static func testStartup(folder: URL, port: UInt16, appURL: URL) async throws {
        let suite = "test.antigravity-proxy.startup." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = LauncherModel(defaults: defaults, healthCheck: { $0 == port }, appURL: appURL)
        precondition(!first.connectAtStartup && !first.hideAfterLaunch && !first.disconnectOnExit)
        first.mode = .local
        first.localPort = String(port)
        precondition(!first.oneClick && !first.quitOnExit)
        first.oneClick = true
        first.quitOnExit = true
        await first.runStartup()
        precondition(first.proxyPort == nil && !first.notice.isEmpty)
        await first.connect()
        precondition(first.proxyPort == port)
        first.disconnect()
        defaults.set(Data("invalid".utf8), forKey: "profileCatalog.v1")
        let damaged = ProfileLibrary(root: defaults) { _ in
            LauncherModel(defaults: defaults, healthCheck: { $0 == port }, appURL: appURL)
        }
        precondition(damaged.unavailable && damaged.model.oneClick)
        await damaged.model.runStartup()
        await damaged.model.reopenFromDock()
        precondition(!damaged.model.startupPending && damaged.model.proxyPort == nil && !damaged.model.launchedHere)
        defaults.removeObject(forKey: "profileCatalog.v1")
        print("Damaged catalog blocks automatic and Dock launch OK")
        let edited = LauncherModel(defaults: defaults, healthCheck: { _ in true }, appURL: appURL)
        edited.localPort = String(port == 1080 ? 1081 : 1080)
        await edited.runStartup()
        precondition(edited.proxyPort == nil && edited.connectionError == nil && !edited.notice.isEmpty)
        edited.localPort = String(port)
        let heartbeat = folder.appendingPathComponent("fixture-root")
        try Data().write(to: heartbeat, options: .atomic)
        let model = LauncherModel(defaults: defaults, healthCheck: { $0 == port }, appURL: appURL)
        precondition(model.oneClick && model.quitOnExit && !model.quickLaunch && !model.connectAtStartup)
        var exits = 0
        var hides = 0
        model.hideLauncher = { hides += 1 }
        defer { model.closeClient(forcePaused: true); model.stopOwnedProxy() }
        let lifecycle = LauncherLifecycle()
        lifecycle.model = model
        lifecycle.quitLauncher = {
            precondition(model.proxyPort == nil && !model.keepsLauncherOpen)
            exits += 1
        }
        await model.runStartup()
        precondition(model.startupPending && model.proxyPort == nil && hides == 0)
        model.networkDidChange(available: true)
        try await eventually("Автозапуск не открыл редактор") {
            guard let text = try? String(contentsOf: heartbeat, encoding: .utf8), let count = Int(text) else { return false }
            return count > 2 && model.launchedHere
        }
        await model.runStartup()
        await model.reopenFromDock()
        precondition(hides == 1 && model.proxyPort == port && exits == 0)
        model.notice = "SENSITIVE"
        await model.runDiagnostics()
        let result = model.diagnostics.result
        precondition(result?.transport == .passed && result?.socks == .passed)
        precondition(result?.authentication == .skipped && result?.websocket == .skipped)
        // The loopback server accepts CONNECT, then deliberately drops TLS.
        precondition(result?.connect == .passed && result?.https == .failed)
        precondition(!model.diagnostics.report.contains("SENSITIVE") && model.proxyPort == port)
        let started = model.connectionStatistics?.startedAt
        model.clearDiagnostics()
        precondition(model.lastProbe == nil && model.routeStats == RouteStats() && model.diagnostics.result == nil)
        precondition(model.proxyPort == port && model.launchedHere && !model.clientPaused)
        precondition(model.connectionStatistics?.startedAt == started && model.connectionStatistics?.isActive == true)
        print("Reset diagnostics without disconnecting the active client OK")
        model.networkDidChange(available: false)
        await model.runDiagnostics()
        precondition(model.diagnostics.result?.issue == .offline)
        model.networkDidChange(available: true)
        precondition(model.diagnostics.result == nil)
        print("Manual diagnostics distinguished CONNECT from TLS failure without changing the session")
        model.closeClient()
        try await eventually("Отключение после закрытия не сработало") { model.refreshStatus(); return model.proxyPort == nil }
        await model.runStartup()
        precondition(model.diagnostics.result == nil)
        precondition(model.proxyPort == nil && hides == 1 && ProxyTransport.acceptsLocalSOCKS(port: port))
        try await eventually("Launcher did not quit after the editor") { exits == 1 }
        model.quitOnExit = false
        model.disconnectOnExit = true
        await model.reopenFromDock()
        try await eventually("Dock did not reopen editor") { model.launchedHere && hides == 2 }
        try await Task.sleep(for: .milliseconds(500))
        model.closeClient()
        try await eventually("Disconnect without quitting failed") { model.refreshStatus(); return model.proxyPort == nil }
        precondition(exits == 1)
        model.oneClick = false
        precondition(!model.startsAutomatically && !model.offersQuickLaunch)
        print("One-click startup, edited profile guard, hide, single quit and external SOCKS ownership OK")
    }

    private static func testAutomaticReconnect(port: UInt16, appURL: URL) async throws {
        let suite = "test.antigravity-proxy.retry." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let plans = OSAllocatedUnfairLock(initialState: [Bool]())
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let first = DispatchSemaphore(value: 0)
        var notifications: [String] = []
        let model = LauncherModel(defaults: defaults, healthCheck: { _ in
            let count = checks.withLock { value in value += 1; return value }
            if count == 1 { return first.wait(timeout: .now() + 5) == .success }
            return plans.withLock { $0.isEmpty ? false : $0.removeFirst() }
        }, retryDelay: { _ in .milliseconds(30) }, attention: { notifications.append($0) }, appURL: appURL)
        model.mode = .local
        model.localPort = String(port)
        model.autoReconnectEnabled = true
        model.autoReconnectLimit = 5
        defer { model.cancelReconnect(); model.stopOwnedProxy() }

        let starting = Task { await model.connect() }
        try await eventually("Проверка маршрута не запустилась") { checks.withLock { $0 } == 1 }
        precondition(model.proxyPort == nil && model.connectionStatistics == nil && model.connectionPhase != nil)
        first.signal()
        await starting.value
        precondition(model.proxyPort == port && model.connectionPhase == nil)
        precondition(defaults.bool(forKey: "autoReconnect") && defaults.integer(forKey: "reconnectLimit") == 5)

        let now = ContinuousClock.now
        plans.withLock { $0 = [false, true, false, false, false, true] }
        let lifecycle = LauncherLifecycle()
        lifecycle.model = model
        await model.monitorProxy()
        precondition(checks.withLock { $0 } == 1)
        lifecycle.didWake(Notification(name: NSWorkspace.didWakeNotification))
        await model.monitorProxy()
        precondition(checks.withLock { $0 } == 2)
        await model.monitorProxy(now: now + .seconds(40))
        await model.monitorProxy(now: now + .seconds(60))
        precondition(model.proxyPort == port)
        model.networkDidChange(available: false)
        await model.monitorProxy()
        precondition(model.waitingForNetwork && model.menuState == .offline)
        try await Task.sleep(for: .milliseconds(350))
        precondition(checks.withLock { $0 } == 5)
        model.networkDidChange(available: true)
        precondition(model.reconnectProgress?.attempt == 1 && model.proxyPort == nil && notifications.isEmpty)
        try await eventually("Повторная попытка не восстановила соединение") { model.reconnectProgress == nil && model.proxyPort == port }
        precondition(checks.withLock { $0 } == 7 && notifications.isEmpty && model.connectionError == nil)

        let before = checks.withLock { $0 }
        await model.monitorProxy(now: now + .seconds(100))
        await model.monitorProxy(now: now + .seconds(120))
        try await eventually("Лимит попыток не привёл к уведомлению") { model.reconnectProgress == nil && !notifications.isEmpty }
        precondition(model.proxyPort == nil && checks.withLock { $0 } == before + 7)
        precondition(notifications.count == 1 && notifications[0].contains(tr("5 попыток", "5 attempts")) && model.connectionError != nil)
        print("Ожидание проверки маршрута, автоповторы без уведомления, лимит и итоговое уведомление проверены.")
    }
}
