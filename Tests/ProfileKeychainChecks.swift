import Foundation

// Opt-in integration test. Only use fresh, non-default account scopes.
@MainActor
enum ProfileKeychainChecks {
    static func run() async throws {
        let suite = "test.keychain." + UUID().uuidString
        let root = UserDefaults(suiteName: suite)!
        defer { root.removePersistentDomain(forName: suite) }
        let library = ProfileLibrary(root: root)
        library.save("East", renaming: false)
        let east = library.selectedID
        library.save("West", renaming: false)
        let west = library.selectedID
        guard library.entries.count == 3, east != west, east != library.entries.first?.id,
              west != library.entries.first?.id else { throw CocoaError(.fileWriteUnknown) }
        defer {
            for id in [east, west] {
                root.removePersistentDomain(forName: "local.antigravity-proxy.launcher.profile." + id.uuidString)
            }
        }
        let server = VPSProfile(address: "fixture.example", login: "test", port: 22)
        let first = UUID().uuidString
        let second = UUID().uuidString
        func clear() async throws {
            for id in [east, west] { try await ProfileLibrary.removeSecrets(id) }
        }
        do {
            for (id, value) in [(east, first), (west, second)] {
                // Exercise updates as well as inserts after a change of display name.
                try await VPSKeychain(scope: id).save(UUID().uuidString, for: server)
                try await VPSKeychain(scope: id).save(value, for: server)
                for kind in ManagedProxyKind.allCases {
                    let profile = RemoteProxyProfile(kind: kind, host: server.address, port: 443, secret: value, fingerprint: nil)
                    let store = ManagedProxyKeychain(scope: id)
                    try await store.save(RemoteProxyProfile(kind: kind, host: server.address, port: 443,
                                                            secret: UUID().uuidString, fingerprint: nil))
                    try await store.save(profile)
                }
            }
            library.model.quickLaunch = true
            let incoming = PortableSettings(library.model)
            library.select(east)
            let applied = library.model.importSettings(incoming, fields: [.quickLaunch])
            library.select(west)
            let isolated = library.model.settingsUndo == nil
            library.select(east)
            let undone = library.model.undoSettingsImport()
            let restored = !library.model.quickLaunch
            try await library.deleteSelected(east) { scope in
                guard scope == east else { throw CocoaError(.fileWriteNoPermission) }
                try await ProfileLibrary.removeSecrets(scope)
            }
            library.select(west)
            let erased = try await VPSKeychain(scope: east).password(for: server)
            let retained = try await VPSKeychain(scope: west).password(for: server)
            var managedOK = true
            for kind in ManagedProxyKind.allCases {
                let removed = try await ManagedProxyKeychain(scope: east).profile(for: kind)
                let kept = try await ManagedProxyKeychain(scope: west).profile(for: kind)
                managedOK = managedOK && removed == nil && kept?.secret == second
            }
            try await clear()
            precondition(applied && isolated && undone && restored && library.model.quickLaunch)
            precondition(erased == nil && retained == second && managedOK)
            print("Isolated profile deletion and undo with identical VPS login and address OK")
        } catch {
            try await clear()
            throw error
        }
    }
}
