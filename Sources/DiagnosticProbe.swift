import Foundation
import CryptoKit

enum CheckOutcome: Equatable {
    case passed, failed, skipped
    var title: String {
        switch self {
        case .passed: tr("Успешно", "Passed")
        case .failed: tr("Ошибка", "Failed")
        case .skipped: tr("Не проверено", "Not tested")
        }
    }
}

struct DiagnosticResult: Equatable {
    var transport: CheckOutcome = .skipped
    var authentication: CheckOutcome = .skipped
    var socks: CheckOutcome = .skipped
    var connect: CheckOutcome = .skipped
    var issue: DiagnosticIssue?
    var tls: CheckOutcome = .skipped
    var https: CheckOutcome = .skipped
    var websocket: CheckOutcome = .skipped

    var rows: [(String, CheckOutcome)] {
        [(tr("Транспорт", "Transport"), transport), (tr("Вход SSH", "SSH login"), authentication),
         ("SOCKS5", socks), ("HTTP CONNECT", connect), ("TLS", tls), ("HTTPS · 204", https), ("WebSocket", websocket)]
    }
}

enum DiagnosticProbe {
    // All probes use the selected upstream. No editor bypass rules or shell settings.
    static func run(port: UInt16, host: String, socketHost: String?, transportAlive: Bool,
                    ssh: Bool) async -> DiagnosticResult {
        var result = DiagnosticResult()
        guard !Task.isCancelled else { return result }
        guard transportAlive else {
            result.transport = .failed
            if ssh { result.authentication = .failed }
            result.issue = ssh ? .ssh : .transport
            return result
        }
        let socks = ProxyTransport.acceptsLocalSOCKS(port: port)
        result.transport = .passed
        result.authentication = ssh ? .passed : .skipped
        result.socks = socks ? .passed : .failed
        guard socks else { result.issue = .socks; return result }
        guard !Task.isCancelled else { return result }
        guard validSocketHost(host) else { result.issue = .endpoint; return result }
        do {
            let router = try await RoutingProxy.start(upstreamPort: port, bypassHosts: [])
            defer { router.stop() }
            let response = request(port: router.port, host: host, key: nil)
            result.recordHTTP(exit: response?.exit ?? -1, response: response?.text ?? "")
            if let socketHost, validSocketHost(socketHost), !Task.isCancelled {
                let key = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
                let headers = request(port: router.port, host: socketHost, key: key)?.text ?? ""
                result.websocket = validUpgrade(headers, key: key) ? .passed : .failed
                if result.websocket == .failed && result.issue == nil { result.issue = .websocket }
            }
        } catch { result.connect = .failed; result.issue = .connect }
        return result
    }

    private static func local(_ host: String) -> Bool {
        host == "localhost" || host.hasSuffix(".localhost")
    }

    static func validSocketHost(_ host: String) -> Bool {
        ProxyTransport.validProbeHost(host) && !local(host)
    }

    static func validUpgrade(_ response: String, key: String) -> Bool {
        // curl's header variables omit informational responses, including HTTP 101.
        let blocks = response.components(separatedBy: "\r\n\r\n")
        guard blocks.count == 2, blocks.last == "200" else { return false }
        let lines = blocks[0].components(separatedBy: "\r\n")
        guard lines.first?.hasPrefix("HTTP/1.1 101 ") == true else { return false }
        var headers = [String: String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return false }
            let name = line[..<colon].lowercased()
            guard ["connection", "upgrade", "sec-websocket-accept"].contains(name) else { continue }
            guard headers[name] == nil else { return false }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["upgrade"]?.lowercased() == "websocket",
              headers["connection"]?.lowercased().split(separator: ",").contains(where: {
                  $0.trimmingCharacters(in: .whitespaces) == "upgrade"
              }) == true else { return false }
        // RFC 6455 specifies SHA-1 for the handshake token.
        let token = Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)
        return headers["sec-websocket-accept"] == Data(Insecure.SHA1.hash(data: token)).base64EncodedString()
    }

    private static func request(port: UInt16, host: String, key: String?) -> (exit: Int32, text: String)? {
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        var arguments = ["--disable", "--silent", "--http1.1", "--noproxy", "",
                         "--proxy", "http://127.0.0.1:\(port)", "--connect-timeout", "3",
                         "--max-time", "5", "--output", "/dev/null"]
        if let key {
            arguments += ["-H", "Connection: Upgrade", "-H", "Upgrade: websocket",
                          "-H", "Sec-WebSocket-Version: 13", "-H", "Sec-WebSocket-Key: \(key)",
                          "--suppress-connect-headers", "--dump-header", "-", "--write-out", "%{http_connect}",
                          "https://\(host)/"]
        } else {
            arguments += ["--head", "--write-out", "%{http_connect} %{http_code}", "https://\(host)/generate_204"]
        }
        task.arguments = arguments
        task.environment = [:]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationReason == .exit else { return nil }
            // A successful HTTP upgrade can remain open until curl's deadline.
            return (task.terminationStatus, String(decoding: data, as: UTF8.self))
        } catch { return nil }
    }
}
