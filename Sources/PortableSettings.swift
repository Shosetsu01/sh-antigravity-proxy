import SwiftUI
import UniformTypeIdentifiers

struct PortableSettings: Codable, Equatable {
    let version: Int
    let autoReconnect: Bool
    let attempts: Int
    let quickLaunch: Bool
    let hideAfterLaunch: Bool
    let disconnectOnExit: Bool

    @MainActor init(_ model: LauncherModel) {
        version = 1
        autoReconnect = model.autoReconnectEnabled
        attempts = model.autoReconnectLimit
        quickLaunch = model.quickLaunch
        hideAfterLaunch = model.hideAfterLaunch
        disconnectOnExit = model.disconnectOnExit
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    @MainActor static func read(_ bytes: Data) throws -> Self {
        let invalid = CocoaError(.fileReadCorruptFile)
        guard bytes.count <= 8192,
              let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              object.count == 6 else { throw invalid }
        let settings = try JSONDecoder().decode(Self.self, from: bytes)
        guard settings.version == 1, LauncherModel.reconnectLimits.contains(settings.attempts) else { throw invalid }
        return settings
    }

    enum Field: String, Codable, CaseIterable {
        case autoReconnect, attempts, quickLaunch, hideAfterLaunch, disconnectOnExit

        var title: String {
            switch self {
            case .autoReconnect: tr("Автоповтор", "Automatic retries")
            case .attempts: tr("Попытки", "Attempts")
            case .quickLaunch: tr("Быстрый запуск", "Quick launch")
            case .hideAfterLaunch: tr("Скрытие окна", "Hide window")
            case .disconnectOnExit: tr("Отключение после выхода", "Disconnect on exit")
            }
        }
    }

    func display(_ field: Field) -> String {
        let enabled: Bool
        switch field {
        case .attempts: return String(attempts)
        case .autoReconnect: enabled = autoReconnect
        case .quickLaunch: enabled = quickLaunch
        case .hideAfterLaunch: enabled = hideAfterLaunch
        case .disconnectOnExit: enabled = disconnectOnExit
        }
        return enabled ? tr("вкл.", "on") : tr("выкл.", "off")
    }

    func differences(from old: Self) -> Set<Field> {
        var changed = Set<Field>()
        if autoReconnect != old.autoReconnect { changed.insert(.autoReconnect) }
        if attempts != old.attempts { changed.insert(.attempts) }
        if quickLaunch != old.quickLaunch { changed.insert(.quickLaunch) }
        if hideAfterLaunch != old.hideAfterLaunch { changed.insert(.hideAfterLaunch) }
        if disconnectOnExit != old.disconnectOnExit { changed.insert(.disconnectOnExit) }
        return changed
    }

    @MainActor func apply(to model: LauncherModel, fields: Set<Field> = Set(Field.allCases)) {
        guard model.canChangeProfile else { return }
        if fields.contains(.attempts) { model.autoReconnectLimit = attempts }
        if fields.contains(.autoReconnect) { model.autoReconnectEnabled = autoReconnect }
        if fields.contains(.quickLaunch) { model.quickLaunch = quickLaunch }
        if fields.contains(.hideAfterLaunch) { model.hideAfterLaunch = hideAfterLaunch }
        if fields.contains(.disconnectOnExit) { model.disconnectOnExit = disconnectOnExit }
    }
}

struct SettingsUndo: Codable {
    let before: PortableSettings
    let imported: PortableSettings
    let fields: Set<PortableSettings.Field>
}

struct ImportPreview: View {
    let model: LauncherModel
    let incoming: PortableSettings
    let finish: (Bool) -> Void
    @State private var selected: Set<PortableSettings.Field>

    init(model: LauncherModel, incoming: PortableSettings, finish: @escaping (Bool) -> Void) {
        self.model = model
        self.incoming = incoming
        self.finish = finish
        _selected = State(initialValue: incoming.differences(from: PortableSettings(model)))
    }

    var body: some View {
        let current = PortableSettings(model)
        let changes = incoming.differences(from: current)
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Импорт настроек", "Import settings")).font(.headline)
            Text(changes.isEmpty ? tr("Настройки совпадают.", "Settings already match.") :
                 tr("Сейчас → после импорта", "Current → imported")).foregroundStyle(.secondary)
            ForEach(PortableSettings.Field.allCases, id: \.self) { field in
                Toggle(isOn: Binding(get: { selected.contains(field) }, set: { enabled in
                    if enabled { selected.insert(field) } else { selected.remove(field) }
                })) {
                    HStack {
                        Text(field.title)
                        Spacer()
                        Text(current.display(field) + " → " + incoming.display(field)).fixedSize()
                    }
                }
                .disabled(!changes.contains(field))
            }
            Divider()
            HStack {
                Spacer()
                Button(tr("Отмена", "Cancel")) { finish(false) }.keyboardShortcut(.cancelAction)
                Button(tr("Применить", "Apply")) {
                    if model.importSettings(incoming, fields: selected) { finish(true) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isDisjoint(with: changes) || !model.canChangeProfile)
                .accessibilityIdentifier("apply-import")
            }
        }.padding(16).frame(width: 326)
    }
}

struct TransferPanel: View {
    let model: LauncherModel
    @State private var pending: PortableSettings?
    @State private var status = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("Только автоповтор, число попыток, быстрый запуск, скрытие окна и отключение после выхода. Подключение на другом Mac настрой отдельно.", "Only automatic retries, retry count, quick launch, window hiding and disconnect on exit. Set up the connection separately on the other Mac."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(tr("Экспорт…", "Export…"), action: save)
                    .accessibilityIdentifier("export-settings")
                Button(tr("Импорт…", "Import…"), action: load)
                    .disabled(!model.canChangeProfile)
                    .accessibilityIdentifier("import-settings")
            }
            if model.settingsUndo != nil {
                Button(tr("Отменить последний импорт", "Undo last import")) {
                    let complete = model.undoSettingsImport()
                    status = complete ? tr("Импорт отменён.", "Import undone.") :
                        tr("Более поздние изменения сохранены.", "Later edits were kept.")
                }
                .disabled(!model.canChangeProfile)
                .accessibilityIdentifier("undo-import")
            }
            if !status.isEmpty { Text(status).font(.caption).fixedSize(horizontal: false, vertical: true) }
        }
        .sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            if let pending {
                ImportPreview(model: model, incoming: pending) { applied in
                    self.pending = nil
                    if applied { status = tr("Настройки применены.", "Settings applied.") }
                }
            }
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Antigravity-Proxy-settings.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try PortableSettings(model).encoded().write(to: url, options: .atomic)
            status = tr("Настройки сохранены.", "Settings saved.")
        } catch { status = tr("Не удалось записать файл.", "Could not write the file.") }
    }

    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        status = ""
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            pending = try PortableSettings.read(file.read(upToCount: 8193) ?? Data())
        } catch { status = tr("Выбери JSON, сохранённый лаунчером.", "Choose a JSON file exported by the launcher.") }
    }
}
