import Foundation

@MainActor
enum LanguageChecks {
    static func run() {
        let suite = "test.language." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let language = AppLanguage(suite: suite)
        precondition(language.selection == .system)
        precondition(language.selection.resolved(preferences: ["de-DE", "ru-RU", "en-US"]) == .ru)
        precondition(language.selection.resolved(preferences: ["en-GB", "ru"]) == .en)
        precondition(language.selection.resolved(preferences: ["it", "fr"]) == .en)
        precondition(language.selection.resolved(preferences: []) == .en)
        defaults.set("SSH-ключ или профиль", forKey: "activeProxyMode")
        for choice in [LanguageChoice.en, .ru, .system] {
            language.selection = choice
            precondition(AppLanguage(suite: suite).selection == choice)
            precondition(LauncherModel(defaults: defaults).mode == .key)
        }
        defaults.set("unknown", forKey: AppLanguage.key)
        precondition(language.selection == .system)
        print("System preference ordering, fallback, persistence and legacy mode OK")
    }
}
