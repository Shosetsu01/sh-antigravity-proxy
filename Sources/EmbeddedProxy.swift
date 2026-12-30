import Darwin
import Foundation
import os

enum ManagedProxyKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case shadowsocks
    case hysteria

    var id: Self { self }
    var title: String { self == .shadowsocks ? "Shadowsocks" : "Hysteria 2" }
    var executable: String { self == .shadowsocks ? "sslocal" : "hysteria" }
}

struct RemoteProxyProfile: Equatable, Codable, Sendable {
    let kind: ManagedProxyKind
    let host: String
    let port: UInt16
    let secret: String
    let fingerprint: String?
    let cipher: String?
    let serverName: String?
    let requireTrustedChain: Bool

    init(kind: ManagedProxyKind, host: String, port: UInt16, secret: String, fingerprint: String?,
         cipher: String? = nil, serverName: String? = nil, requireTrustedChain: Bool = false) {
        self.kind = kind
        self.host = host
        self.port = port
        self.secret = secret
        self.fingerprint = fingerprint
        self.cipher = cipher
        self.serverName = serverName
        self.requireTrustedChain = requireTrustedChain
    }

    static func parse(_ text: String, kind: ManagedProxyKind) throws -> Self {
        let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = LauncherError.message(tr("Вставь корректную ссылку \(kind.title).", "Paste a valid \(kind.title) link."))
        guard link.utf8.count <= 4_096, !link.contains(where: { $0.isWhitespace }),
              let components = URLComponents(string: link), components.url != nil,
              components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/",
              let address = components.host,
              let scheme = components.scheme?.lowercased(), let user = components.user else {
            throw invalid
        }
        let host = address.hasPrefix("[") && address.hasSuffix("]") ? String(address.dropFirst().dropLast()) : address
        guard ProxyTransport.validSSHAddress(host) else { throw invalid }
        let query = components.queryItems ?? []

        switch kind {
        case .shadowsocks:
            guard scheme == "ss", let port = components.port.flatMap(UInt16.init(exactly:)), port > 0 else {
                throw invalid
            }
            guard query.isEmpty else {
                throw LauncherError.message(tr("Поддерживаются ссылки Shadowsocks без плагинов.", "Only Shadowsocks links without plugins are supported."))
            }
            let credentials: (method: String, secret: String)
            if let key = components.password {
                credentials = (user, key)
            } else {
                let base64 = user.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                let padding = (4 - base64.utf8.count % 4) % 4
                guard let decoded = Data(base64Encoded: base64 + String(repeating: "=", count: padding)),
                      let value = String(data: decoded, encoding: .utf8), let colon = value.firstIndex(of: ":") else {
                    throw invalid
                }
                credentials = (String(value[..<colon]), String(value[value.index(after: colon)...]))
            }
            let profile = Self(kind: kind, host: host, port: port, secret: credentials.secret, fingerprint: nil,
                               cipher: credentials.method)
            try profile.validate()
            return profile

        case .hysteria:
            let requestedPort = components.port ?? 443
            guard scheme == "hysteria2" || scheme == "hy2",
                  let port = UInt16(exactly: requestedPort), port > 0 else {
                throw invalid
            }
            var options: [String: String] = [:]
            for item in query {
                guard ["sni", "insecure", "pinSHA256"].contains(item.name) else {
                    throw LauncherError.message(tr("В ссылке Hysteria 2 есть неподдерживаемые параметры.", "This Hysteria 2 link contains unsupported options."))
                }
                guard let value = item.value, options.updateValue(value, forKey: item.name) == nil else { throw invalid }
            }
            let pin = options["pinSHA256"]?.replacingOccurrences(of: ":", with: "").lowercased()
            if let insecure = options["insecure"] {
                guard ["0", "1"].contains(insecure) else { throw invalid }
                guard insecure == "0" || pin != nil else {
                    throw LauncherError.message(tr("Для Hysteria 2 нужен доверенный сертификат или его SHA-256 отпечаток.", "Hysteria 2 requires a trusted certificate or its SHA-256 fingerprint."))
                }
            }
            let auth = components.password.map { user + ":" + $0 } ?? user
            let profile = Self(kind: kind, host: host, port: port, secret: auth, fingerprint: pin,
                               serverName: options["sni"], requireTrustedChain: options["insecure"] != "1")
            try profile.validate()
            return profile
        }
    }

    fileprivate func validate() throws {
        guard port > 0, ProxyTransport.validSSHAddress(host),
              !secret.isEmpty, secret.utf8.count <= 1_024,
              secret.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw LauncherError.message(tr("Проверь адрес, порт и ключ \(kind.title).", "Check the \(kind.title) address, port and key."))
        }
        switch kind {
        case .shadowsocks:
            switch cipher ?? "2022-blake3-aes-128-gcm" {
            case "2022-blake3-aes-128-gcm": try validateShadowsocksKey(bytes: 16)
            case "2022-blake3-aes-256-gcm": try validateShadowsocksKey(bytes: 32)
            case "aes-128-gcm", "aes-256-gcm", "chacha20-ietf-poly1305": break
            default: throw LauncherError.message(tr("Этот шифр Shadowsocks не поддерживается.", "This Shadowsocks cipher is not supported."))
            }
        case .hysteria:
            if let fingerprint, fingerprint.range(of: #"\A[0-9a-fA-F]{64}\z"#, options: .regularExpression) == nil {
                throw LauncherError.message(tr("Отпечаток сертификата Hysteria 2 должен содержать 64 шестнадцатеричных символа.", "The Hysteria 2 certificate fingerprint must contain 64 hexadecimal digits."))
            }
            if let serverName, !ProxyTransport.validSSHAddress(serverName) {
                throw LauncherError.message(tr("В ссылке указан некорректный SNI для Hysteria 2.", "The Hysteria 2 link has an invalid SNI."))
            }
        }
    }

    private func validateShadowsocksKey(bytes: Int) throws {
        let keys = secret.split(separator: ":", omittingEmptySubsequences: false)
        guard keys.allSatisfy({ Data(base64Encoded: String($0))?.count == bytes }) else {
            throw LauncherError.message(tr("Некорректный ключ Shadowsocks 2022 для выбранного шифра.", "Invalid Shadowsocks 2022 key for the selected cipher."))
        }
    }
}

enum EmbeddedProxy {
    static func start(_ profile: RemoteProxyProfile, port: UInt16) throws -> EmbeddedProxyRun {
        try profile.validate()
        guard port != 0 else { throw LauncherError.message(tr("Не удалось выбрать локальный порт прокси.", "Could not allocate a local proxy port.")) }
        let config = try JSONSerialization.data(withJSONObject: settings(profile, port: port))
        var environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        if profile.kind == .hysteria { environment["HYSTERIA_DISABLE_UPDATE_CHECK"] = "true" }
        let diagnostics = Pipe()
        let transport = try ManagedTransport.start(arguments: [profile.kind.rawValue], environment: environment,
                                                   payload: config, diagnostics: diagnostics)
        return EmbeddedProxyRun(transport: transport, diagnostics: diagnostics)
    }

    // Only the supervisor creates and owns this directory. No path supplied on the command line is deleted.
    static func prepare(_ child: Process, kind: ManagedProxyKind, config: Data) throws -> URL {
        let bundle = Bundle.main.bundleURL
        let executable = bundle.appendingPathComponent("Contents/Helpers/\(kind.executable)")
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        check.arguments = ["--verify", "--deep", "--strict", bundle.path]
        check.standardInput = FileHandle.nullDevice
        check.standardOutput = FileHandle.nullDevice
        check.standardError = FileHandle.nullDevice
        try check.run()
        check.waitUntilExit()
        guard check.terminationStatus == 0, FileManager.default.isExecutableFile(atPath: executable.path),
              executable.resolvingSymlinksInPath() == bundle.resolvingSymlinksInPath().appendingPathComponent("Contents/Helpers/\(kind.executable)") else {
            throw LauncherError.message(tr("Не удалось проверить целостность встроенного клиента.", "Could not verify the integrity of the bundled client."))
        }
        let directory = try privateDirectory()
        let file = directory.appendingPathComponent("client.json")
        do {
            let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw LauncherError.message(tr("Не удалось записать настройки клиента.", "Could not write client settings.")) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: config)
            try handle.close()
            child.executableURL = executable
            child.arguments = kind == .hysteria ? ["client", "-c", file.path] : ["-c", file.path]
            child.standardOutput = FileHandle.standardError
            return directory
        } catch {
            try FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func privateDirectory() throws -> URL {
        let template = FileManager.default.temporaryDirectory.appendingPathComponent("antigravity-proxy.XXXXXX")
        var buffer = Array(template.path.utf8CString)
        guard mkdtemp(&buffer) != nil else {
            throw LauncherError.message(tr("Не удалось создать защищённую папку для клиента прокси.", "Could not create a secure folder for the proxy client."))
        }
        let path = String(decoding: buffer.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self)
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static func settings(_ profile: RemoteProxyProfile, port: UInt16) -> [String: Any] {
        switch profile.kind {
        case .shadowsocks:
            return [
                "server": profile.host, "server_port": profile.port,
                "password": profile.secret, "method": profile.cipher ?? "2022-blake3-aes-128-gcm",
                "local_address": "127.0.0.1", "local_port": port, "mode": "tcp_only",
            ]
        case .hysteria:
            let host = profile.host.contains(":") ? "[\(profile.host)]" : profile.host
            var tls: [String: Any] = [:]
            if let serverName = profile.serverName { tls["sni"] = serverName }
            if let fingerprint = profile.fingerprint {
                tls["pinSHA256"] = fingerprint
                // A server set up over SSH uses its pinned certificate in place of a public CA.
                tls["insecure"] = !profile.requireTrustedChain
            }
            return [
                "server": "\(host):\(profile.port)", "auth": profile.secret,
                "tls": tls, "socks5": ["listen": "127.0.0.1:\(port)", "disableUDP": true],
            ]
        }
    }
}

final class EmbeddedProxyRun: Sendable {
    let transport: ManagedTransport
    var process: Process { transport.process }
    private let diagnostics: FileHandle
    private let reader = ProxyDiagnostics()

    var failure: String? { reader.failure }

    init(transport: ManagedTransport, diagnostics: Pipe) {
        self.transport = transport
        self.diagnostics = diagnostics.fileHandleForReading
        self.diagnostics.readabilityHandler = { [reader] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            reader.consume(chunk)
        }
    }

    deinit { diagnostics.readabilityHandler = nil }
}

private final class ProxyDiagnostics: Sendable {
    private struct State {
        var partial = Data()
        var oversized = false
        var failure: String?

        mutating func record() {
            defer {
                partial.removeAll(keepingCapacity: true)
                oversized = false
            }
            guard !oversized, !partial.isEmpty else { return }
            let line = String(decoding: partial, as: UTF8.self).lowercased()
            if line.contains("address already in use") {
                failure = tr("Локальный порт прокси уже занят.", "The local proxy port is already in use.")
            } else if line.contains("x509:") || line.contains("no certificate matches the pinned hash") {
                failure = tr("Не удалось подтвердить сертификат Hysteria 2.", "Could not verify the Hysteria 2 certificate.")
            } else if line.contains("authentication error") || line.contains("authentication failed") {
                failure = tr("Сервер отклонил параметры доступа к прокси.", "The server rejected the proxy credentials.")
            } else if line.contains("timeout") || line.contains("timed out") {
                failure = tr("Сервер прокси не ответил вовремя. Проверь адрес и доступность порта.", "The proxy server timed out. Check the address and port.")
            } else if line.contains("connection refused") {
                failure = tr("Сервер отклонил соединение. Проверь, запущен ли прокси и открыт ли порт.", "Connection refused. Check that the proxy is running and the port is open.")
            } else if line.contains("no such host") || line.contains("failed to lookup") {
                failure = tr("DNS не смог определить адрес сервера прокси.", "DNS could not resolve the proxy server address.")
            }
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var failure: String? { state.withLock { $0.failure } }

    func consume(_ data: Data) {
        state.withLock { state in
            if data.isEmpty { state.record() }
            for byte in data {
                if byte == 10 {
                    state.record()
                } else if state.partial.count < 4_096 {
                    state.partial.append(byte)
                } else {
                    state.oversized = true
                }
            }
        }
    }
}
