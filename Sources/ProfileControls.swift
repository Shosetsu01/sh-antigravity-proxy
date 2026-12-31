import SwiftUI

struct ProfileControls: View {
    let profiles: ProfileLibrary
    @State private var editing = false
    @State private var renaming = false
    @State private var name = ""
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker(tr("Профиль", "Profile"), selection: Binding(
                    get: { profiles.selectedID }, set: { profiles.select($0) }
                )) {
                    ForEach(profiles.entries) { Text($0.title).tag($0.id) }
                }
                .accessibilityIdentifier("profile-picker")
                .lineLimit(1)
                .help(profiles.selectedTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    name = ""
                    renaming = false
                    editing = true
                } label: { Image(systemName: "plus").frame(width: 26, height: 26).contentShape(Rectangle()) }
                .buttonStyle(.borderless)
                .help(tr("Новый профиль", "New profile"))
                .accessibilityLabel(tr("Новый профиль", "New profile"))
                .accessibilityIdentifier("profile-add")
                Button {
                    name = profiles.selectedTitle
                    renaming = true
                    editing = true
                } label: { Image(systemName: "pencil").frame(width: 26, height: 26).contentShape(Rectangle()) }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("profile-rename")
                .help(tr("Переименовать", "Rename"))
                .accessibilityLabel(tr("Переименовать", "Rename"))
            }
            .disabled(!profiles.editable)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .modifier(ProfileBarStyle())
            if profiles.unavailable {
                Text(tr("Список профилей повреждён. Автозапуск отключён. Исходные данные сохранены.", "Profile list unavailable. Automatic startup disabled. Original data preserved."))
                    .foregroundStyle(.orange)
            } else if profiles.entries.count > 1 {
                DisclosureGroup(tr("Приоритет и доступность", "Priority and availability"), isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr("Перетащи профили в нужном порядке. Проверяются только основные маршруты после первого ручного подключения. Новый выбор действует до запуска редактора.", "Drag profiles into priority order. Only primary routes previously connected manually are checked. Choose before launching the editor."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        List {
                            ForEach(profiles.entries) { item in
                                HStack {
                                    Image(systemName: "line.3.horizontal").foregroundStyle(.secondary).accessibilityHidden(true)
                                    Text(item.title).lineLimit(1).help(item.title)
                                    Spacer()
                                    if profiles.checking == item {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        switch profiles.results[item.id] {
                                        case .available: Text(tr("Доступен", "Available")).foregroundStyle(.green)
                                        case .failed: Text(tr("Ошибка", "Failed")).foregroundStyle(.orange)
                                        case .skipped: Text(tr("Пропущен", "Skipped")).foregroundStyle(.secondary)
                                        case nil: EmptyView()
                                        }
                                    }
                                }
                                .contextMenu {
                                    if let position = profiles.entries.firstIndex(of: item) {
                                        Button(tr("Выше", "Move up")) { profiles.shift(item.id, by: -1) }
                                            .disabled(position == 0)
                                        Button(tr("Ниже", "Move down")) { profiles.shift(item.id, by: 1) }
                                            .disabled(position == profiles.entries.count - 1)
                                    }
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityAction(named: Text(tr("Выше", "Move up"))) { profiles.shift(item.id, by: -1) }
                                .accessibilityAction(named: Text(tr("Ниже", "Move down"))) { profiles.shift(item.id, by: 1) }
                            }.onMove { profiles.move($0, to: $1) }
                        }
                        .listStyle(.plain)
                        .frame(height: CGFloat(min(5, profiles.entries.count)) * 30 + 8)
                        .disabled(!profiles.editable)
                        ViewThatFits(in: .horizontal) {
                            HStack { actions }.fixedSize()
                            VStack(alignment: .leading) { actions }
                        }
                        .disabled(!profiles.editable || !profiles.model.networkAvailable)
                    }.padding(.top, 6)
                }
            }
        }
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 14) {
                Text(renaming ? tr("Переименовать профиль", "Rename profile") : tr("Новый профиль", "New profile")).font(.headline)
                TextField(tr("Уникальное имя до 48 символов", "Unique name, up to 48 characters"), text: $name)
                HStack {
                    Spacer()
                    Button(tr("Отмена", "Cancel")) { editing = false }.keyboardShortcut(.cancelAction)
                    Button(tr("Сохранить", "Save")) {
                        editing = false
                        profiles.save(name, renaming: renaming)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!profiles.editable || !profiles.valid(name, renaming: renaming))
                }
            }.padding(20).frame(width: 320)
        }
    }

    @ViewBuilder private var actions: some View {
        Button(tr("Проверить", "Check all")) { Task { await profiles.check(connect: false) } }
        Button(tr("Подключить по порядку", "Connect by priority")) { Task { await profiles.check(connect: true) } }
    }
}
