import AppKit
import Sparkle
import SwiftUI

@MainActor
enum LauncherLayoutChecks {
    static func run() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let marks = try MenuState.allCases.map { state in
            let icon = state.icon
            precondition(icon.isTemplate && icon.size == NSSize(width: 28, height: 18))
            guard let data = icon.tiffRepresentation else { throw LauncherError.message("Menu icon missing") }
            return data
        }
        precondition(Set(marks).count == MenuState.allCases.count)
        print("Distinct template menu icons OK")
        try checkFieldFocus()
        let suite = "test.antigravity-proxy.layout." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let language = AppLanguage.shared
        let previous = UserDefaults.standard.object(forKey: AppLanguage.key)
        defer { UserDefaults.standard.set(previous, forKey: AppLanguage.key) }
        let model = LauncherModel(defaults: defaults)
        language.selection = .ru
        let narrow = CGSize(width: 340, height: 340)
        try withWindow(content: ConnectionStatusCard(model: model), size: narrow) { window, host in
            _ = try frame(of: "connection-status", in: host, showing: "Не подключён")
            language.selection = .en
            settle(window)
            _ = try frame(of: "connection-status", in: host, showing: "Disconnected")
        }
        for choice in [LanguageChoice.ru, .en] {
            language.selection = choice
            try checkDisclosure()
            let updater = ReleaseCheck()
            updater.showUpdaterError(NSError(domain: SUSparkleErrorDomain, code: 1000)) {}
            let meter = SSHTrafficMeter(port: 1080)
            meter.consume(Data("Connection reset by server".utf8))
            meter.finish()
            let message = meter.failure?.message ?? ""
            precondition(message.contains(choice == .en ? "reset" : "сброшено"))
            precondition(updater.status.contains(choice == .en ? "update feed" : "список обновлений"))
            precondition(LauncherModel.Mode.password.title == (choice == .en ? "VPS password" : "Пароль VPS"))
            try withWindow(content: LanguagePicker().padding(16), size: narrow) { window, host in
                let viewport = window.contentRect(forFrameRect: window.frame)
                let picker = try frame(of: "launcher-language", in: host)
                precondition(viewport.contains(picker))
            }
            try withWindow(content: TransferPanel(model: model).padding(16), size: narrow) { window, host in
                let viewport = window.contentRect(forFrameRect: window.frame)
                for id in ["export-settings", "import-settings"] {
                    let rect = try frame(of: id, in: host)
                    precondition(viewport.contains(rect))
                }
            }
            let preview = ImportPreview(model: model, incoming: PortableSettings(model)) { _ in }
            try withWindow(content: preview, size: CGSize(width: 326, height: 325)) { window, host in
                let apply = try frame(of: "apply-import", in: host)
                precondition(window.contentRect(forFrameRect: window.frame).contains(apply))
            }
            for step in SetupStage.allCases {
                let actions = GuideActions(model: model, stage: .constant(step), finish: {})
                try withWindow(content: actions.padding(16), size: narrow) { window, host in
                    let rect = try frame(of: "guide-next", in: host)
                    precondition(window.contentRect(forFrameRect: window.frame).contains(rect))
                }
            }
            let profiles = ProfileLibrary(root: defaults)
            let longName = String(repeating: choice == .en ? "W" : "Ш", count: 48)
            profiles.save(longName, renaming: true)
            precondition(profiles.selectedTitle == longName)
            try withWindow(content: ProfileControls(profiles: profiles).padding(12), size: narrow) { window, host in
                let viewport = window.contentRect(forFrameRect: window.frame)
                for id in ["profile-picker", "profile-add", "profile-rename", "profile-delete"] {
                    let control = try frame(of: id, in: host)
                    precondition(viewport.contains(control))
                }
            }
            try withWindow(content: ProfileReserveSettings(profiles: profiles).padding(12), size: narrow) { window, host in
                let picker = try frame(of: "reserve-profile", in: host)
                precondition(window.contentRect(forFrameRect: window.frame).contains(picker))
            }
            let dark = LauncherView(model: profiles.model, updates: updater, profiles: profiles)
                .environment(\.colorScheme, .dark)
            profiles.dismissGuide()
            try withWindow(content: dark, size: CGSize(width: 340, height: 300)) { window, host in
                let rect = try frame(of: "connect-proxy", in: host)
                precondition(window.contentRect(forFrameRect: window.frame).contains(rect))
            }
            let quick = LauncherModel(defaults: defaults, appURL: Bundle.main.bundleURL)
            quick.refreshStatus()
            quick.quickLaunch = true
            precondition(quick.offersQuickLaunch)
            try checkActions(model: quick, size: narrow, identifiers: ["connect-proxy"])
            try withWindow(content: LauncherMenu(model: quick, profileName: profiles.selectedTitle, updates: updater, openLauncher: {}),
                           size: CGSize(width: 360, height: 390)) { window, host in
                let viewport = window.contentRect(forFrameRect: window.frame)
                _ = try frame(of: "launcher-version", in: host, showing: LauncherVersion.current)
                let connect = try frame(of: "connect-proxy", in: host)
                precondition(connect.width >= 300, "Menu action should span the card")
                _ = try frame(of: "menu-profile", in: host, showing: longName)
                _ = try frame(of: "connection-route", in: host, showing: choice == .en ? "No active route" : "Нет активного маршрута")
                for id in ["open-launcher", "quit-launcher", "connect-proxy", "connection-status", "menu-profile", "connection-route"] {
                    let rect = try frame(of: id, in: host)
                    precondition(viewport.contains(rect))
                }
            }
            try withWindow(content: StartupSettings(model: quick).padding(12), size: narrow) { window, host in
                let viewport = window.contentRect(forFrameRect: window.frame)
                for id in ["one-click", "quit-on-exit", "connect-at-startup", "quick-launch", "disconnect-on-exit"] {
                    let rect = try frame(of: id, in: host)
                    precondition(viewport.contains(rect))
                }
            }
            let diagnostics = quick.diagnostics
            let totals = ConnectionStatistics(usesSSH: true, startedAt: .now)
            diagnostics.begin(totals, restored: false)
            diagnostics.sample(totals, now: totals.startedAt + .seconds(1))
            diagnostics.result = DiagnosticResult(transport: .passed, socks: .passed, connect: .failed)
            try withWindow(content: DiagnosticsPanel(model: quick, data: diagnostics).padding(10),
                           size: CGSize(width: 308, height: 620)) { window, host in
                let viewport = window.contentRect(forFrameRect: window.frame)
                for id in ["diagnose-route", "preview-report", "reset-diagnostics"] {
                    let rect = try frame(of: id, in: host)
                    precondition(viewport.contains(rect))
                }
            }
            try checkLanguage(model: model, choice: choice)
        }
    }

    private static func checkLanguage(model: LauncherModel, choice: LanguageChoice) throws {
        print("Layout", choice.rawValue)
        model.mode = .password
        model.autoReconnectEnabled = true
        model.autoReconnectLimit = 15
        for size in [CGSize(width: 340, height: 340), CGSize(width: 480, height: 478), CGSize(width: 480, height: 510)] {
            try checkActions(model: model, size: size, identifiers: ["connect-proxy"])
            try withWindow(content: ReconnectSettings(model: model).padding(16), size: size) { window, host in
                let viewport = window.contentRect(forFrameRect: window.frame)
                let toggle = try frame(of: "auto-reconnect", in: host)
                let limit = try frame(of: "reconnect-limit", in: host)
                guard viewport.contains(toggle), viewport.contains(limit), !toggle.intersects(limit) else {
                    throw LauncherError.message("Настройки повторов обрезаны или перекрыты при \(size).")
                }
            }
            let metrics = TrafficMetrics(sentBytes: 8_420_000, receivedBytes: 126_800_000,
                                         elapsed: .seconds(3723), connections: 23)
            let example = metrics.padding(.horizontal, 28).environment(\.locale, AppLanguage.shared.locale)
            try withWindow(content: example, size: size) { window, host in
                let ids = ["traffic-sent", "traffic-received", "traffic-elapsed", "traffic-connections"]
                let values = [tr("8,42", "8.42"), tr("126,8", "126.8"), "01:02:03", "23"]
                let frames = try zip(ids, values).map { try frame(of: $0, in: host, showing: $1) }
                let viewport = window.contentRect(forFrameRect: window.frame)
                guard frames.allSatisfy(viewport.contains), frames.indices.allSatisfy({ i in
                    frames.dropFirst(i + 1).allSatisfy { !frames[i].intersects($0) }
                }) else { throw LauncherError.message("Показатели обрезаны или перекрыты при \(size).") }
                let rowCount = abs(frames[0].midY - frames[2].midY) <= 1 ? 1 : 2
                guard rowCount == (size.width == 340 ? 2 : 1),
                      abs(frames[0].midY - frames[1].midY) <= 1, abs(frames[2].midY - frames[3].midY) <= 1 else {
                    throw LauncherError.message("Неожиданная раскладка показателей при \(size): \(frames)")
                }
                print("Ширина \(Int(size.width)) пт — все четыре показателя помещаются, рядов: \(rowCount).")
            }
        }
        model.mode = .shadowsocks
        try checkActions(model: model, size: CGSize(width: 480, height: 510), identifiers: ["connect-proxy"])
        let narrow = CGSize(width: 340, height: 340)
        try withWindow(content: VPSSetupSheet(model: model, kind: .hysteria), size: narrow) { window, host in
            let viewport = window.contentRect(forFrameRect: window.frame)
            let preview = try frame(of: "preview-vps-setup", in: host)
            guard viewport.contains(preview) else {
                throw LauncherError.message("В узком окне настройки не помещается кнопка просмотра скрипта.")
            }
        }
        print("Кнопка просмотра скрипта видна в 340×340.")
    }

    private static func checkDisclosure() throws {
        var expanded = false
        let control = DisclosureGroup(tr("Адреса без прокси", "Bypass proxy for"),
                                      isExpanded: Binding(get: { expanded }, set: { expanded = $0 })) {
            Text("example")
        }.disclosureGroupStyle(FullRowDisclosure()).padding(10)
        try withWindow(content: control, size: CGSize(width: 340, height: 100)) { window, host in
            for x in [220.0, 40.0] {
                let previous = expanded
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 50),
                          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                          windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                          clickCount: 1, pressure: 1) else { throw LauncherError.message("Mouse event unavailable") }
                    window.sendEvent(event)
                }
                settle(window)
                guard expanded != previous else { throw LauncherError.message("Disclosure click failed at \(x)") }
            }
        }
        print("Full-width disclosure clicks passed")
    }

    private static func checkFieldFocus() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let field = NSTextField(string: "vps.example")
        field.frame = NSRect(x: 16, y: 80, width: 160, height: 28)
        window.contentView?.addSubview(field)
        field.selectText(nil)
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else {
            throw LauncherError.message("Не удалось сфокусировать тестовое поле.")
        }
        FieldFocusDismissal.dismiss(in: window, at: NSPoint(x: 30, y: 90))
        guard window.firstResponder === editor else {
            throw LauncherError.message("Клик внутри поля снял фокус.")
        }
        FieldFocusDismissal.dismiss(in: window, at: NSPoint(x: 250, y: 50))
        guard window.firstResponder !== editor else {
            throw LauncherError.message("Клик вне поля не снял фокус.")
        }
        print("Фокус поля сохраняется внутри и снимается при клике вне поля.")
    }

    static func checkPaused(model: LauncherModel) throws {
        precondition(model.clientPaused && model.interruption != nil)
        let action = model.reconnectProgress == nil ? "connect-proxy" : "cancel-reconnect"
        let size = CGSize(width: 340, height: 300)
        try checkActions(model: model, size: size, identifiers: ["close-antigravity", action])
        guard let progress = model.reconnectProgress else { return }
        let card = ConnectionStatusCard(model: model).padding(16).frame(maxHeight: .infinity, alignment: .top)
        try withWindow(content: card, size: size) { window, host in
            let viewport = window.contentRect(forFrameRect: window.frame)
            let title = "Попытка \(progress.attempt) из \(progress.limit)"
            let badge = try frame(of: "connection-status", in: host, showing: title)
            let phase = try frame(of: "connection-phase", in: host, showing: model.connectionPhase)
            guard viewport.contains(badge), viewport.contains(phase), !badge.intersects(phase) else {
                throw LauncherError.message("Номер попытки или этап подключения не виден при \(size).")
            }
            if model.connectionError != nil { _ = try frame(of: "connection-error", in: host) }
        }
    }

    private static func checkActions(model: LauncherModel, size: CGSize, identifiers: [String]) throws {
        try withWindow(content: LauncherView(model: model, updates: ReleaseCheck()), size: size) { window, host in
            let buttons = try identifiers.map { try frame(of: $0, in: host) }
            let viewport = window.contentRect(forFrameRect: window.frame)
            guard buttons.allSatisfy(viewport.contains),
                  let scroll = verticalScrollView(in: host), let document = scroll.documentView else {
                throw LauncherError.message("Форма или кнопка не помещается в окно \(size).")
            }
            let scrollFrame = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            let clip = scroll.contentView
            let bottom = max(0, document.bounds.height - clip.bounds.height)
            guard buttons.allSatisfy({ $0.maxY <= scrollFrame.minY + 1 }),
                  buttons.count == 1 || !buttons[0].intersects(buttons[1]), size.width > 340 || bottom > 1 else {
                throw LauncherError.message("Панель действий или прокрутка формы недоступна при \(size).")
            }
            clip.scroll(to: NSPoint(x: 0, y: bottom))
            scroll.reflectScrolledClipView(clip)
            settle(window)
            let after = try identifiers.map { try frame(of: $0, in: host) }
            guard abs(clip.bounds.minY - bottom) <= 1, buttons == after else {
                throw LauncherError.message("Прокрутка не дошла до конца или сдвинула кнопки при \(size).")
            }
            print("Окно \(Int(size.width))×\(Int(size.height)) — прокрутка \(Int(bottom)) пт, кнопок на месте: \(buttons.count).")
        }
    }

    private static func withWindow<Content: View>(content: Content, size: CGSize,
                                                  check: (NSWindow, NSView) throws -> Void) throws {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let host = NSHostingView(rootView: content.environment(\.accessibilityEnabled, true))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        settle(window)
        try check(window, host)
    }

    private static func settle(_ window: NSWindow) {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    }

    private static func verticalScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.hasVerticalScroller { return scroll }
        return view.subviews.lazy.compactMap { verticalScrollView(in: $0) }.first
    }

    private static func frame(of identifier: String, in host: NSView, showing value: String? = nil) throws -> CGRect {
        var remaining: [NSObject] = [host]
        var visited = Set<ObjectIdentifier>()
        while let node = remaining.popLast() {
            guard visited.insert(ObjectIdentifier(node)).inserted else { continue }
            // SwiftUI's virtual elements expose the public AX selectors individually.
            if node.responds(to: NSSelectorFromString("accessibilityIdentifier")),
               node.value(forKey: "accessibilityIdentifier") as? String == identifier,
               let rect = node.value(forKey: "accessibilityFrame") as? NSValue, !rect.rectValue.isEmpty {
                if let value {
                    let spoken = node.value(forKey: "accessibilityValue") as? String
                    guard spoken?.contains(value) == true else {
                        throw LauncherError.message("В значении \(identifier) отсутствует \(value): \(spoken ?? "–")")
                    }
                }
                return rect.rectValue
            }
            if node.responds(to: NSSelectorFromString("accessibilityChildren")),
               let children = node.value(forKey: "accessibilityChildren") as? [NSObject] {
                remaining.append(contentsOf: children)
            }
        }
        throw LauncherError.message("В тестовом окне отсутствует элемент \(identifier).")
    }
}
