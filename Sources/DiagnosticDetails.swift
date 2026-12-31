import AVFoundation
import Foundation
import Network
import SwiftUI

enum DiagnosticIssue: String, Sendable {
    case offline, ssh, transport, socks, connect, tls, endpoint, websocket

    static func forProbe(exit: Int32) -> Self {
        switch exit {
        case 7, 97: .socks
        case 35, 51, 58, 59, 60, 64, 66, 77, 80, 82, 83, 90, 91: .tls
        default: .endpoint
        }
    }

    var advice: String {
        switch self {
        case .offline: tr("Нет сети. Восстанови подключение Mac к интернету.", "No network. Reconnect your Mac to the internet.")
        case .ssh: tr("Сбой SSH. Проверь доступ к серверу в профиле.", "SSH failed. Check server access in the profile.")
        case .transport: tr("Канал остановлен. Переподключи прокси.", "Transport stopped. Reconnect the proxy.")
        case .socks: tr("SOCKS5 недоступен. Проверь локальный порт прокси.", "SOCKS5 unavailable. Check the local proxy port.")
        case .connect: tr("Туннель CONNECT не открыт. Проверь доступ с сервера к контрольному домену.", "CONNECT tunnel failed. Check access to the probe domain from the server.")
        case .tls: tr("Сбой TLS. Проверь сертификат контрольного домена.", "TLS failed. Check the probe domain certificate.")
        case .endpoint: tr("Нет ожидаемого ответа. Проверь, что контрольный домен возвращает HTTP 204.", "Unexpected or missing response. Check that the probe domain returns HTTP 204.")
        case .websocket: tr("WebSocket не подтверждён. Проверь поддержку WSS на пути /.", "WebSocket not confirmed. Check WSS support at /.")
        }
    }
}

extension DiagnosticResult {
    var lastPassed: String? {
        rows.prefix(while: { $0.1 != .failed }).last { $0.1 == .passed }?.0
    }

    static func failure(_ issue: DiagnosticIssue, ssh: Bool) -> Self {
        var result = Self(issue: issue)
        switch issue {
        case .ssh: result.authentication = .failed
        case .transport: result.transport = .failed
        case .socks: result.socks = .failed
        case .tls, .endpoint:
            if issue == .tls {
                result.socks = .passed
                result.tls = .failed
            }
            result.https = .failed
        default: break
        }
        if ssh && (issue == .tls || issue == .endpoint) { result.authentication = .passed }
        return result
    }

    mutating func recordHTTP(exit: Int32, response: String) {
        let codes = response.split(separator: " ")
        guard codes.count == 2, codes[0] == "200" else {
            connect = .failed
            issue = .connect
            return
        }
        connect = .passed
        https = .failed
        if DiagnosticIssue.forProbe(exit: exit) == .tls {
            tls = .failed
            issue = .tls
            return
        }
        if codes[1] != "000", Int(codes[1]) != nil { tls = .passed }
        if exit == 0 && codes[1] == "204" {
            https = .passed
        } else {
            issue = .endpoint
        }
    }
}

enum DomainDecision: Equatable {
    case invalid, invalidRules, loopback, direct(String), proxy

    static func evaluate(_ input: String, rules: [String]?) -> Self {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let host = value.hasSuffix(".") ? String(value.dropLast()) : value
        guard ProxyTransport.validSSHAddress(host), !host.contains(".."), !host.hasSuffix(".") else { return .invalid }
        guard let rules else { return .invalidRules }
        let address = NWEndpoint.Host(host)
        if RoutingBypass([]).contains(address) { return .loopback }
        if let match = rules.first(where: { RoutingBypass([$0]).contains(address) }) { return .direct(match) }
        return .proxy
    }

    var description: String {
        switch self {
        case .invalid: tr("Введи домен или IP без порта и пути.", "Enter a domain or IP without a port or path.")
        case .invalidRules: tr("Исправь список исключений.", "Fix the bypass list.")
        case .loopback: tr("Напрямую · локальный адрес", "Direct · loopback")
        case .direct(let rule): tr("Напрямую · правило ", "Direct · rule ") + rule
        case .proxy: tr("Через прокси · исключений нет", "Via proxy · no matching bypass")
        }
    }
}

struct DomainInspector: View {
    let rules: [String]?
    @State private var input = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("Маршрут домена", "Domain routing")).font(.headline)
            TextField("example.org", text: $input)
                .accessibilityLabel(tr("Домен или IP", "Domain or IP"))
            if !input.isEmpty {
                Text(DomainDecision.evaluate(input, rules: rules).description).fontWeight(.medium)
            }
            Text(tr("Правила лаунчера для следующего запуска. Без DNS и запросов. Другие программы могут иначе читать исключения или игнорировать прокси.", "Launcher rules for the next launch. No DNS or requests. Other apps may interpret bypass rules differently or ignore the proxy."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct VoiceCheck: View {
    let result: DiagnosticResult?
    @State private var permission: AVAuthorizationStatus?
    @Environment(\.scenePhase) private var phase

    static func microphone(_ status: AVAuthorizationStatus?) -> String {
        switch status {
        case .authorized: tr("Разрешён", "Allowed")
        case .denied: tr("Запрещён", "Denied")
        case .restricted: tr("Ограничен", "Restricted")
        case .notDetermined: tr("Не запрашивался", "Not requested")
        default: "—"
        }
    }

    static func network(_ result: DiagnosticResult?) -> String {
        guard let result else { return CheckOutcome.skipped.title }
        if result.issue != nil { return CheckOutcome.failed.title }
        if result.https != .passed { return CheckOutcome.skipped.title }
        return result.websocket == .passed ? tr("HTTPS и WSS доступны", "HTTPS and WSS reachable") : tr("HTTPS доступен, WSS не проверен", "HTTPS reachable, WSS not tested")
    }

    var body: some View {
        DisclosureGroup(tr("Голос и микрофон", "Voice and microphone")) {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent(tr("Микрофон лаунчера", "Launcher microphone"), value: Self.microphone(permission))
                LabeledContent(tr("Сеть", "Network"), value: Self.network(result))
                Text(tr("Доступ самого Antigravity прочитать нельзя. Звук не записывается. «Проверить подключение» выше проверяет сеть, а не голосовой сервис. Для WSS укажи свой сервер.", "Antigravity’s own permission cannot be read. No audio is recorded. Test connection above checks connectivity only. Enter your own host for WSS."))
                    .font(.caption).foregroundStyle(.secondary)
                if permission == .denied, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                    Link(tr("Настройки микрофона", "Microphone settings"), destination: url)
                }
            }
            .onAppear { permission = AVCaptureDevice.authorizationStatus(for: .audio) }
            .onChange(of: phase) { _, state in
                if state == .active { permission = AVCaptureDevice.authorizationStatus(for: .audio) }
            }
        }
    }
}
