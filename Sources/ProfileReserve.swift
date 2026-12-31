import SwiftUI

struct ProfileReserve: Codable, Equatable {
    let id: UUID
    let primary: [String]
    let secondary: [String]
    let strict: Bool
    let rules: [String]
}

@MainActor
struct ReserveTarget {
    let title: String
    let model: LauncherModel
    let binding: ProfileReserve
}

extension LauncherModel {
    func reserveTarget(_ candidate: LauncherModel, entry: ProfileLibrary.Entry) throws -> ReserveTarget {
        guard mode == candidate.mode, endpoint(for: mode) != nil,
              endpoint(for: mode) != candidate.endpoint(for: candidate.mode) else {
            throw LauncherError.message(tr("Выбери другой сервер с тем же способом подключения.", "Choose another server with the same connection method."))
        }
        guard let rules = bypassHosts?.sorted(), strictBypass == candidate.strictBypass,
              rules == candidate.bypassHosts?.sorted() else {
            throw LauncherError.message(tr("Исключения различаются. Согласуй правила в обоих профилях.", "Bypass policies differ. Match the rules in both profiles."))
        }
        guard candidate.verifiedForReserve else {
            throw LauncherError.message(tr("Подключи второй профиль вручную и сохрани данные для автоматического входа.", "Connect the other profile manually and save its credentials for automatic login."))
        }
        let binding = ProfileReserve(id: entry.id, primary: routeIdentity, secondary: candidate.routeIdentity,
                                     strict: strictBypass, rules: rules)
        return ReserveTarget(title: entry.title, model: candidate, binding: binding)
    }
}

struct ProfileReserveSettings: View {
    let profiles: ProfileLibrary
    @State private var choice: UUID?
    private var model: LauncherModel { profiles.model }
    private var selected: UUID? { choice ?? model.profileReserve?.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(tr("Резервный профиль", "Backup profile"), selection: Binding(
                get: { selected },
                set: { choice = $0; model.profileReserve = nil }
            )) {
                Text(tr("Выключен", "Off")).tag(nil as UUID?)
                ForEach(profiles.entries.filter { $0.id != profiles.selectedID }) { entry in
                    Text(entry.title).lineLimit(1).tag(Optional(entry.id))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("reserve-profile")
            if let selected {
                details(selected)
            } else {
                Text(tr("После попыток текущего профиля можно перейти на другой проверенный сервер с теми же правилами.", "After this profile’s attempts, try a verified server with the same rules."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(!profiles.editable)
    }

    private func details(_ id: UUID) -> some View {
        let target = Result { try profiles.target(id) }
        return VStack(alignment: .leading, spacing: 6) {
            switch target {
            case .success(let value):
                let order = [profiles.selectedTitle] + model.configuredFallbackOrder.map(\.title) + [value.title]
                Text(order.joined(separator: " → ")).font(.callout)
                Text(tr("Исключения совпадают. Способ подключения", "Matching bypass rules. Connection method") + " · " + model.mode.title)
                    .font(.caption).foregroundStyle(.secondary)
                SettingsSwitch(tr("Переключаться автоматически", "Switch automatically"), isOn: Binding(
                    get: { model.profileReserve == value.binding },
                    set: { model.profileReserve = $0 ? value.binding : nil }
                ))
            case .failure(let error):
                Text(error.localizedDescription).foregroundStyle(.orange).font(.callout)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
