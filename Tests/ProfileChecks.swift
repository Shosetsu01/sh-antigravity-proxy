import Foundation

@MainActor
enum ProfileChecks {
    static func run(folder: URL, appURL: URL) async throws {
        let suite = "test.profiles." + UUID().uuidString
        let root = UserDefaults(suiteName: suite)!
        let secondary = UserDefaults(suiteName: suite + ".secondary")!
        defer {
            root.removePersistentDomain(forName: suite)
            secondary.removePersistentDomain(forName: suite + ".secondary")
        }
        let failure = folder.appendingPathComponent("primary-offline")
        let build: (UUID?) -> LauncherModel? = { scope in
            LauncherModel(defaults: scope == nil ? root : secondary, scope: scope,
                          healthCheck: { port in
                              ProxyTransport.acceptsLocalSOCKS(port: port) &&
                              (scope != nil || !FileManager.default.fileExists(atPath: failure.path))
                          }, sshConfiguration: folder.appendingPathComponent("ssh_config"), appURL: appURL)
        }
        root.set("*.original.example", forKey: LauncherModel.bypassHostsKey)
        let profiles = ProfileLibrary(root: root, factory: build)
        let original = profiles.selectedID
        profiles.model.mode = .key
        profiles.model.ssh.sshProfile = "loopback-test"
        await profiles.model.connect()
        precondition(profiles.model.proxyPort != nil)
        profiles.save("Blocked", renaming: false)
        precondition(profiles.entries.count == 1)
        profiles.model.disconnect()
        profiles.save(" North ", renaming: true)
        profiles.save("north", renaming: false)
        precondition(profiles.entries.count == 1 && profiles.entries.first?.name == "North")
        profiles.save("South", renaming: false)
        let south = profiles.selectedID
        precondition(south != original && profiles.model.bypassHostsText.isEmpty && profiles.model.ssh.sshProfile.isEmpty)
        profiles.model.bypassHostsText = "south.example"
        profiles.model.mode = .key
        profiles.model.ssh.sshProfile = "loopback-secondary"
        await profiles.check(connect: false)
        precondition(profiles.results[original] == .available && profiles.results[south] == .skipped)
        await profiles.model.connect()
        precondition(profiles.model.proxyPort != nil)
        profiles.model.disconnect()
        try Data().write(to: failure)
        await profiles.check(connect: true)
        precondition(profiles.results[original] == .failed && profiles.results[south] == .available)
        precondition(profiles.selectedID == south && profiles.model.proxyPort != nil)
        profiles.select(original)
        precondition(profiles.selectedID == south)
        profiles.model.disconnect()
        try FileManager.default.removeItem(at: failure)
        await profiles.check(connect: true)
        precondition(profiles.selectedID == original && profiles.model.proxyPort != nil)
        precondition(profiles.model.bypassHostsText == "*.original.example" && profiles.results[south] == nil)
        profiles.model.disconnect()
        profiles.shift(original, by: -1)
        precondition(profiles.entries.first?.id == original)
        profiles.shift(original, by: 1)
        precondition(profiles.entries.first?.id == south && profiles.selectedID == original)
        profiles.shift(original, by: -1)
        profiles.move(IndexSet(integer: 1), to: 0)
        let restored = ProfileLibrary(root: root, factory: build)
        precondition(restored.entries.first?.id == south && restored.selectedID == original)
        await restored.check(connect: true)
        precondition(restored.selectedID == south && restored.model.bypassHostsText == "south.example")
        restored.model.disconnect()
        let corrupt = Data("invalid".utf8)
        root.set(corrupt, forKey: "profileCatalog.v1")
        let damaged = ProfileLibrary(root: root, factory: build)
        damaged.save("Lost", renaming: false)
        precondition(damaged.unavailable && root.data(forKey: "profileCatalog.v1") == corrupt)
        print("SSH profiles: isolation, priority, failed primary, return and recovery checks passed.")
    }
}
