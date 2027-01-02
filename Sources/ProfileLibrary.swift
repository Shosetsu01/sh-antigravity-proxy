import SwiftUI

@MainActor
@Observable
final class ProfileLibrary {
    struct Entry: Identifiable, Codable, Equatable {
        let id: UUID
        var name: String
        var title: String { name.isEmpty ? tr("Основной", "Default") : name }
    }

    enum Result { case available, failed, skipped }
    private struct Catalog: Codable {
        var entries: [Entry]
        var selected: UUID
        var originalRemoved: Bool?
    }

    private static let original = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    private static let key = "profileCatalog.v1"
    private let root: UserDefaults
    private let make: (UUID?) -> LauncherModel?
    @ObservationIgnored var didActivate: ((LauncherModel) -> Void)?
    private var catalog: Catalog
    private(set) var model: LauncherModel
    private(set) var modelID = UUID()
    private(set) var unavailable = false
    private(set) var checking: Entry?
    private(set) var results: [UUID: Result] = [:]
    var entries: [Entry] { catalog.entries }
    var selectedID: UUID { catalog.selected }
    var selectedTitle: String {
        entries.first { $0.id == selectedID }?.title ?? tr("Основной", "Default")
    }
    var editable: Bool { !unavailable && checking == nil && model.canChangeProfile }

    init(root: UserDefaults = .standard, factory: ((UUID?) -> LauncherModel?)? = nil) {
        self.root = root
        let build: (UUID?) -> LauncherModel? = factory ?? { scope in
            guard let scope else { return LauncherModel(defaults: root) }
            guard let store = UserDefaults(suiteName: "local.antigravity-proxy.launcher.profile." + scope.uuidString) else { return nil }
            return LauncherModel(defaults: store, scope: scope)
        }
        make = build
        // Preserve the original preferences and Keychain accounts, including for downgrades.
        let initial = Catalog(entries: [Entry(id: Self.original, name: "")], selected: Self.original)
        if let data = root.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(Catalog.self, from: data),
           Set(saved.entries.map(\.id)).count == saved.entries.count,
           saved.entries.contains(where: { $0.id == Self.original }),
           saved.originalRemoved != true || saved.selected != Self.original,
           saved.entries.contains(where: { $0.id == saved.selected }),
           let current = build(saved.selected == Self.original ? nil : saved.selected) {
            catalog = saved
            model = current
            if saved.originalRemoved == true {
                catalog.entries.removeAll { $0.id == Self.original }
            }
        } else {
            catalog = initial
            let current = build(nil) ?? LauncherModel(defaults: root)
            model = current
            if root.object(forKey: Self.key) != nil {
                unavailable = true
                current.disableAutomaticLaunch()
            }
        }
        bindReserve()
    }

    func target(_ id: UUID) throws -> ReserveTarget {
        guard !unavailable, id != selectedID, let entry = entries.first(where: { $0.id == id }),
              let candidate = make(id == Self.original ? nil : id) else {
            throw LauncherError.message(tr("Резервный профиль недоступен.", "Backup profile unavailable."))
        }
        return try model.reserveTarget(candidate, entry: entry)
    }

    private func bindReserve() {
        model.resolveReserve = { [weak self] id in
            guard let self else { throw CancellationError() }
            return try self.target(id)
        }
    }

    var shouldOfferGuide: Bool {
        let existing = [Self.key, "verifiedPrimary", SavedVPS.defaultsKey, "activeProxyMode",
                        "savedManagedProxyKinds", "sshProfileName", "localProxyPort", "connectAtStartup",
                        LauncherModel.bypassHostsKey]
        return !root.bool(forKey: "setupGuideDismissed") && !existing.contains { root.object(forKey: $0) != nil }
    }

    func dismissGuide() { root.set(true, forKey: "setupGuideDismissed") }

    private func clearOriginal() {
        let profileKeys = ["profileReserve.v1", "settingsUndo.v1", "verifiedPrimary", "activeProxyMode",
            SavedVPS.defaultsKey, SavedVPS.rememberPasswordKey, "fallbackRouteBindings", "fallbackProxyOrder",
            "sshProfileName", "sshPrivateKeyPath", "localProxyPort", "confirmedLocalProxyPort",
            "probeDomain", "strictBypass", LauncherModel.bypassHostsKey, "connectAtStartup", "hideAfterLaunch",
            "oneClick", "quitOnExit", "disconnectOnExit", "quickLaunch", "autoReconnect", "reconnectLimit", "managedEndpoints", "savedManagedProxyKinds"]
        for key in profileKeys { root.removeObject(forKey: key) }
    }

    static func removeSecrets(_ scope: UUID?) async throws {
        try await VPSKeychain(scope: scope).deletePassword()
        let store = ManagedProxyKeychain(scope: scope)
        for kind in ManagedProxyKind.allCases { try await store.delete(kind) }
    }

    func deleteSelected(_ id: UUID, removingSecrets: (UUID?) async throws -> Void) async throws {
        guard editable, selectedID == id else { throw CocoaError(.fileWriteNoPermission) }
        let remaining = entries.filter { $0.id != id }
        let nextID = remaining.first?.id ?? Self.original
        let next = remaining.isEmpty ? nil : make(nextID == Self.original ? nil : nextID)
        guard remaining.isEmpty || next != nil else { throw CocoaError(.fileReadUnknown) }
        var failure: Error?
        await model.whileCheckingProfiles {
            do { try await removingSecrets(id == Self.original ? nil : id) }
            catch { failure = error }
        }
        if let failure { throw failure }
        if id == Self.original { clearOriginal() }
        else { root.removePersistentDomain(forName: "local.antigravity-proxy.launcher.profile." + id.uuidString) }

        // A removed backup must never silently become a future profile with the same name.
        for item in remaining {
            let other = item.id == nextID ? next : make(item.id == Self.original ? nil : item.id)
            if other?.profileReserve?.id == id { other?.profileReserve = nil }
        }
        catalog.entries = remaining.isEmpty ? [Entry(id: Self.original, name: "")] : remaining
        catalog.originalRemoved = !catalog.entries.contains { $0.id == Self.original }
        activate(next ?? LauncherModel(defaults: root), id: nextID)
    }

    func eraseProfiles(removingSecrets: (UUID?) async throws -> Void) async throws {
        guard editable else { throw CocoaError(.fileWriteNoPermission) }
        var failure: Error?
        await model.whileCheckingProfiles {
            do {
                for entry in entries {
                    try await removingSecrets(entry.id == Self.original ? nil : entry.id)
                }
            } catch { failure = error }
        }
        if let failure { throw failure }
        for entry in entries where entry.id != Self.original {
            root.removePersistentDomain(forName: "local.antigravity-proxy.launcher.profile." + entry.id.uuidString)
        }
        clearOriginal()
        root.removeObject(forKey: Self.key)
        root.removeObject(forKey: "setupGuideDismissed")
        catalog = Catalog(entries: [Entry(id: Self.original, name: "")], selected: Self.original)
        model.retireProfile()
        model = LauncherModel(defaults: root)
        modelID = UUID()
        results.removeAll()
        bindReserve()
        didActivate?(model)
    }

    private func persist() {
        // Versions through 2.2 require the original UUID. Keep only an empty compatibility entry on disk.
        var stored = catalog
        if stored.originalRemoved == true {
            stored.entries.append(Entry(id: Self.original, name: ""))
        }
        if let data = try? JSONEncoder().encode(stored) { root.set(data, forKey: Self.key) }
    }

    func valid(_ name: String, renaming: Bool) -> Bool {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && value.count <= 48 && !entries.contains {
            (!renaming || $0.id != selectedID) && $0.title.localizedCaseInsensitiveCompare(value) == .orderedSame
        }
    }

    func save(_ name: String, renaming: Bool) {
        guard editable, valid(name, renaming: renaming) else { return }
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if renaming, let index = entries.firstIndex(where: { $0.id == selectedID }) {
            catalog.entries[index].name = value
            persist()
        } else {
            let item = Entry(id: UUID(), name: value)
            guard let next = make(item.id) else { return }
            catalog.entries.append(item)
            activate(next, id: item.id)
        }
    }

    func shift(_ id: UUID, by step: Int) {
        guard step == 1 || step == -1, let index = entries.firstIndex(where: { $0.id == id }),
              entries.indices.contains(index + step) else { return }
        move(IndexSet(integer: index), to: step == 1 ? index + 2 : index - 1)
    }

    func move(_ indices: IndexSet, to offset: Int) {
        guard editable else { return }
        catalog.entries.move(fromOffsets: indices, toOffset: offset)
        persist()
    }

    func select(_ id: UUID) {
        guard editable, id != selectedID, entries.contains(where: { $0.id == id }),
              let next = make(id == Self.original ? nil : id) else { return }
        activate(next, id: id)
    }

    private func activate(_ next: LauncherModel, id: UUID) {
        if checking == nil { results.removeAll() }
        model.retireProfile()
        next.skipStartup()
        model = next
        catalog.selected = id
        modelID = UUID()
        bindReserve()
        didActivate?(next)
        persist()
    }

    func check(connect: Bool) async {
        guard editable, model.networkAvailable else { return }
        results.removeAll()
        defer { checking = nil }
        await model.whileCheckingProfiles {
            for entry in entries {
                guard !Task.isCancelled, model.networkAvailable else { return }
                checking = entry
                guard let candidate = make(entry.id == Self.original ? nil : entry.id) else {
                    results[entry.id] = .failed
                    continue
                }
                // A password-mode draft is only persisted after a successful manual connection.
                if entry.id == selectedID && (candidate.endpoint(for: candidate.mode) != model.endpoint(for: model.mode)
                    || !model.ssh.password.isEmpty) {
                    results[entry.id] = .skipped
                    continue
                }
                let result = await candidate.connectVerifiedPrimary()
                results[entry.id] = result
                if result == .available {
                    if connect && !Task.isCancelled && model.networkAvailable {
                        activate(candidate, id: entry.id)
                        return
                    }
                    candidate.disconnect()
                }
            }
        }
    }
}
