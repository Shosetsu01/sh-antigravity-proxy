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
        print("First run, legacy settings and allowlisted transfer checks passed")
    }
}
