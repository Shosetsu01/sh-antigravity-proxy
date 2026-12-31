import Foundation
import Observation
import SwiftUI

enum LanguageChoice: String, CaseIterable {
    case system, ru, en

    func resolved(preferences: [String]) -> LanguageChoice {
        guard self == .system else { return self }
        for identifier in preferences {
            switch Locale.Language(identifier: identifier).languageCode?.identifier {
            case "ru": return .ru
            case "en": return .en
            default: continue
            }
        }
        return .en
    }
}

// Views observe the selection. SSH helpers and background checks can read it without
// touching the main actor or changing the language of launched processes.
final class AppLanguage: Observable, Sendable {
    static let shared = AppLanguage()
    static let key = "launcherLanguage"
    private let registrar = ObservationRegistrar()
    private let suite: String?

    init(suite: String? = nil) { self.suite = suite }

    private var defaults: UserDefaults {
        guard let suite else { return .standard }
        return UserDefaults(suiteName: suite)!
    }

    var selection: LanguageChoice {
        get {
            registrar.access(self, keyPath: \.selection)
            return defaults.string(forKey: Self.key).flatMap(LanguageChoice.init) ?? .system
        }
        set {
            registrar.withMutation(of: self, keyPath: \.selection) {
                defaults.set(newValue.rawValue, forKey: Self.key)
            }
        }
    }

    private static let system = LanguageChoice.system.resolved(preferences: Locale.preferredLanguages)

    var current: LanguageChoice {
        let choice = selection
        return choice == .system ? Self.system : choice
    }

    var locale: Locale { Locale(identifier: current.rawValue) }
}

func tr(_ russian: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
    AppLanguage.shared.current == .ru ? russian() : english()
}

struct LanguagePicker: View {
    var body: some View {
        HStack {
            Text(tr("Язык", "Language"))
                .accessibilityHidden(true)
            Spacer()
            languageMenu
        }
    }

    private var languageMenu: some View {
        Picker(tr("Язык", "Language"), selection: Bindable(AppLanguage.shared).selection) {
            Text(tr("Как в системе", "System default")).tag(LanguageChoice.system)
            Text("Русский").tag(LanguageChoice.ru)
            Text("English").tag(LanguageChoice.en)
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .accessibilityIdentifier("launcher-language")
    }
}
