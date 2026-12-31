import Foundation

@MainActor
enum SetupChecks {
    static func run() async throws {
        let suite = "test.setup." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let library = ProfileLibrary(root: store)
        precondition(library.shouldOfferGuide)
        library.dismissGuide()
        precondition(!ProfileLibrary(root: store).shouldOfferGuide)
        store.removePersistentDomain(forName: suite)
        store.set(["key", "private.example"], forKey: "verifiedPrimary")
        precondition(!ProfileLibrary(root: store).shouldOfferGuide)
        let model = library.model
        model.ssh.sshAddress = "private.example"
        model.ssh.sshLogin = "private-user"
        model.ssh.password = UUID().uuidString
        model.bypassHostsText = "*.private.example"
        model.strictBypass = true
        precondition(model.bypassHosts == [] && LauncherModel(defaults: store).strictBypass)
        model.strictBypass = false
        precondition(model.bypassHosts?.contains("*.private.example") == true)
        model.probeDomain = "private.example"
        model.autoReconnectLimit = 15
        model.autoReconnectEnabled = true
        model.connectAtStartup = true
        model.quickLaunch = true
        let data = try PortableSettings(model).encoded()
        let object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        precondition(Set(object.keys) == ["version", "autoReconnect", "attempts", "quickLaunch", "hideAfterLaunch", "disconnectOnExit"])
        precondition(!String(decoding: data, as: UTF8.self).contains("private"))
        model.autoReconnectEnabled = false
        model.autoReconnectLimit = 5
        model.connectAtStartup = false
        let decoded = try PortableSettings.read(data)
        precondition(decoded.differences(from: PortableSettings(model)) == [.autoReconnect, .attempts])
        precondition(!model.importSettings(decoded, fields: []))
        precondition(model.importSettings(decoded, fields: [.attempts]))
        precondition(model.autoReconnectLimit == 15 && !model.autoReconnectEnabled)
        model.quickLaunch = false
        let reopened = LauncherModel(defaults: store)
        precondition(reopened.undoSettingsImport() && reopened.autoReconnectLimit == 5 && !reopened.quickLaunch)
        precondition(!reopened.undoSettingsImport())
        precondition(reopened.importSettings(decoded, fields: [.attempts, .quickLaunch]))
        reopened.autoReconnectLimit = 10
        precondition(!reopened.undoSettingsImport() && reopened.autoReconnectLimit == 10 && !reopened.quickLaunch)
        decoded.apply(to: model)
        precondition(model.autoReconnectLimit == 15 && model.autoReconnectEnabled && model.quickLaunch)
        precondition(!model.connectAtStartup && model.bypassHostsText == "*.private.example")
        for (key, value) in [("version",2), ("attempts",0), ("extra",1)] {
            var bad = object
            bad[key] = value
            let bytes = try JSONSerialization.data(withJSONObject: bad)
            precondition((try? PortableSettings.read(bytes)) == nil)
        }
        precondition((try? PortableSettings.read(Data(repeating: 32, count: 8193) + data)) == nil)
        store.set("untouched", forKey: "unrelated")
        library.save("East", renaming: false)
        let east = library.selectedID
        library.model.bypassHostsText = "east.example"
        var scopes: [UUID?] = []
        do {
            try await library.eraseProfiles { _ in throw CocoaError(.fileWriteUnknown) }
            preconditionFailure("Storage error swallowed")
        } catch { precondition(library.entries.count == 2 && library.editable) }
        try await library.eraseProfiles { scopes.append($0) }
        precondition(scopes == [nil, east] && library.entries.count == 1)
        precondition(library.shouldOfferGuide && library.model.bypassHostsText.isEmpty)
        precondition(store.string(forKey: "unrelated") == "untouched")
        precondition(store.object(forKey: "verifiedPrimary") == nil)
        try await checkSingleDeletion(store)
        print("Profile deletion, import selection, persistent undo and manual edits OK")
        print("First run, legacy settings and allowlisted transfer checks passed")
    }

    private static func checkSingleDeletion(_ store: UserDefaults) async throws {
        let library = ProfileLibrary(root: store)
        let original = library.selectedID
        library.model.bypassHostsText = "first.example"
        library.save("East", renaming: false)
        let east = library.selectedID
        library.model.bypassHostsText = "east.example"
        library.save("West", renaming: false)
        let west = library.selectedID
        library.model.bypassHostsText = "west.example"
        library.model.profileReserve = ProfileReserve(id: east, primary: [], secondary: [], strict: false, rules: [])
        library.select(east)
        do {
            try await library.deleteSelected(west) { _ in preconditionFailure("Wrong scope") }
            preconditionFailure("Stale selection")
        } catch { precondition(library.selectedID == east) }
        do {
            try await library.deleteSelected(east) { _ in throw CocoaError(.fileWriteUnknown) }
            preconditionFailure("Deletion failure swallowed")
        } catch { precondition(library.entries.count == 3 && library.model.bypassHostsText == "east.example") }
        var removed: [UUID?] = []
        try await library.deleteSelected(east) { removed.append($0) }
        precondition(removed == [east] && library.selectedID == original)
        precondition(library.model.bypassHostsText == "first.example")
        try await library.deleteSelected(original) { removed.append($0) }
        struct LegacyCatalog: Decodable {
            let entries: [ProfileLibrary.Entry]
            let selected: UUID
        }
        let legacy = try JSONDecoder().decode(LegacyCatalog.self, from: store.data(forKey: "profileCatalog.v1")!)
        precondition(legacy.selected == west && legacy.entries.map(\.id) == [west, original])
        precondition(legacy.entries.last?.name == "" && store.object(forKey: LauncherModel.bypassHostsKey) == nil)
        let loaded = ProfileLibrary(root: store)
        precondition(!loaded.unavailable && loaded.selectedID == west && loaded.entries.count == 1)
        precondition(loaded.model.bypassHostsText == "west.example" && loaded.model.profileReserve == nil)
        try await loaded.deleteSelected(west) { removed.append($0) }
        precondition(removed == [east, nil, west] && loaded.entries.count == 1)
        precondition(loaded.model.bypassHostsText.isEmpty && store.string(forKey: "unrelated") == "untouched")
    }
}
