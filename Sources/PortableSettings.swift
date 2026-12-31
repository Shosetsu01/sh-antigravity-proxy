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

    @MainActor func apply(to model: LauncherModel) {
        guard model.canChangeProfile else { return }
        model.autoReconnectLimit = attempts
        model.autoReconnectEnabled = autoReconnect
        model.quickLaunch = quickLaunch
        model.hideAfterLaunch = hideAfterLaunch
        model.disconnectOnExit = disconnectOnExit
    }
}

struct TransferPanel: View {
    let model: LauncherModel
    @State private var pending: PortableSettings?
    @State private var status = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("Перенос настроек", "Transfer settings")).fontWeight(.medium)
            Text(tr("Только автоповтор, число попыток, быстрый запуск, скрытие окна и отключение после выхода. Подключение на другом Mac настрой отдельно.", "Only automatic retries, retry count, quick launch, window hiding and disconnect on exit. Set up the connection separately on the other Mac."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(tr("Экспорт…", "Export…"), action: save)
                    .accessibilityIdentifier("export-settings")
                Button(tr("Импорт…", "Import…"), action: load)
                    .disabled(!model.canChangeProfile)
                    .accessibilityIdentifier("import-settings")
            }
            if !status.isEmpty { Text(status).font(.caption).fixedSize(horizontal: false, vertical: true) }
        }
        .alert(tr("Применить к текущему профилю?", "Apply to the current profile?"),
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
               presenting: pending) { item in
            Button(tr("Применить", "Apply")) {
                guard model.canChangeProfile else { return }
                item.apply(to: model)
                status = tr("Настройки применены.", "Settings applied.")
            }.disabled(!model.canChangeProfile)
            Button(tr("Отмена", "Cancel"), role: .cancel) {}
        } message: { item in
            Text(summary(item))
        }
    }

    private func summary(_ item: PortableSettings) -> String {
        func state(_ value: Bool) -> String { value ? tr("вкл.", "on") : tr("выкл.", "off") }
        return [
            tr("Автоповтор", "Automatic retries") + " — " + state(item.autoReconnect),
            tr("Попытки", "Attempts") + " — " + String(item.attempts),
            tr("Быстрый запуск", "Quick launch") + " — " + state(item.quickLaunch),
            tr("Скрытие окна", "Hide window") + " — " + state(item.hideAfterLaunch),
            tr("Отключение после выхода", "Disconnect on exit") + " — " + state(item.disconnectOnExit)
        ].joined(separator: "\n")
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
