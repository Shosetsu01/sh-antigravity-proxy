import Darwin
import Foundation

enum ProxyTransport {
    enum SSHAuthentication {
        case key(URL?)
        case password(sshPort: UInt16)
    }

    enum SSHChallenge {
        case hostFingerprint
        case password

        init?(_ prompt: String) {
            if prompt.hasPrefix("The authenticity of host '"),
               prompt.hasSuffix("(yes/no/[fingerprint])? ") {
                self = .hostFingerprint
            } else if prompt.hasSuffix("'s password: "), !prompt.contains(where: \.isNewline) {
                self = .password
            } else {
                return nil
            }
        }
    }

    static let appURL = URL(fileURLWithPath: "/Applications/Antigravity.app", isDirectory: true)
    static let googleSignature = #"identifier "com.google.antigravity" and anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "EQHXZ8M8AV""#
    static let askpassMode = "ANTIGRAVITY_PROXY_SSH_ASKPASS"
    private static let maxSSHPasswordBytes = 1023
    private static let loopbackBypassHosts = ["localhost", "127.0.0.1", "::1"]

    static func validSSHHost(_ host: String) -> Bool {
        host.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._@-]{0,252}\z"#, options: .regularExpression) != nil
    }

    static func validSSHAddress(_ host: String) -> Bool {
        if host.contains(":"), !host.utf8.contains(0) {
            var address = in6_addr()
            return inet_pton(AF_INET6, host, &address) == 1
        }
        return !host.contains("@") && validSSHHost(host)
    }

    static func validSSHLogin(_ login: String) -> Bool {
        login.range(of: #"\A[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}\z"#, options: .regularExpression) != nil
    }

    static func sshPort(_ text: String) -> UInt16? {
        if text.isEmpty { return 22 }
        guard let port = UInt16(text), port > 0 else { return nil }
        return port
    }

    static func validSSHPassword(_ password: String) -> Bool {
        !password.isEmpty && password.utf8.count <= maxSSHPasswordBytes
            && !password.utf8.contains(0) && !password.contains(where: \.isNewline)
    }

    static func readSSHPassword(from input: FileHandle) throws -> String? {
        var bytes = Data()
        while bytes.count <= maxSSHPasswordBytes {
            let remaining = maxSSHPasswordBytes + 1 - bytes.count
            guard let chunk = try input.read(upToCount: remaining), !chunk.isEmpty else {
                guard let password = String(data: bytes, encoding: .utf8), validSSHPassword(password) else { return nil }
                return password
            }
            bytes.append(chunk)
        }
        return nil
    }

    static func localPort(_ text: String) -> UInt16? {
        guard let port = UInt16(text), port >= 1024 else { return nil }
        return port
    }

    static func sshArguments(host: String, port: UInt16, authentication: SSHAuthentication, automatic: Bool = false,
                             hasExplicitConfig: Bool = false) -> [String] {
        var arguments = [
            "-N", "-T", "-D", "127.0.0.1:\(port)",
            "-o", "LogLevel=DEBUG2",
            "-o", "ExitOnForwardFailure=yes", "-o", "ConnectTimeout=8",
            "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
            "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "-o", "PermitLocalCommand=no",
            "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ForkAfterAuthentication=no",
        ]
        switch authentication {
        case .key(let key):
            arguments += ["-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes"]
            if let key {
                arguments += ["-o", "IdentitiesOnly=yes", "-i", key.path]
            }
        case .password(let sshPort):
            // Only tests supply a private config here. User profiles belong to key mode.
            if !hasExplicitConfig { arguments += ["-F", "/dev/null"] }
            let address = host.split(separator: "@").last.map(String.init) ?? host
            arguments += [
                "-o", "HostName=" + address,
                "-o", "BatchMode=no", "-o", automatic ? "StrictHostKeyChecking=yes" : "StrictHostKeyChecking=ask", "-o", "UpdateHostKeys=no",
                "-o", "PreferredAuthentications=password", "-o", "PasswordAuthentication=yes",
                "-o", "NumberOfPasswordPrompts=1", "-o", "StdinNull=no", "-p", String(sshPort),
            ]
        }
        return arguments + [host]
    }

    static func passwordSSHEnvironment(executable: URL, inherited: [String: String]) -> [String: String] {
        var environment = inherited
        environment[askpassMode] = "1"
        environment["SSH_ASKPASS"] = executable.path
        environment["SSH_ASKPASS_REQUIRE"] = "force"
        environment["SSH_ASKPASS_PROMPT"] = nil
        environment["LC_ALL"] = "C"
        return environment
    }

    // NO_PROXY clients can interpret even a bare domain as a suffix.
    private static let protectedHosts = [
        "aicode.googleapis.com", "businessaicode.googleapis.com", "cloudcode-pa.googleapis.com",
        "daily-cloudcode-pa.googleapis.com", "generativelanguage.googleapis.com",
        "oauth2.googleapis.com", "accounts.google.com", "antigravity.google", healthHost
    ]

    static func parseBypassHosts(_ text: String) -> [String]? {
        var hosts: [String] = []
        var seen = Set(loopbackBypassHosts)
        for item in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            let value = item.lowercased()
            let host: String
            if value.hasPrefix("*.") || value.hasPrefix(".") {
                let domain = String(value.dropFirst(value.hasPrefix("*.") ? 2 : 1))
                let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
                guard domain.utf8.count <= 253,
                      labels.allSatisfy({ $0.range(of: #"\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z"#, options: .regularExpression) != nil }),
                      labels.last?.contains(where: \.isLetter) == true else { return nil }
                host = "*." + domain
            } else {
                guard validSSHAddress(value) else { return nil }
                host = value
            }
            let base = host.hasPrefix("*.") ? String(host.dropFirst(2)) : host
            let suffix = base.hasSuffix(".") ? String(base.dropLast()) : base
            guard !protectedHosts.contains(where: { $0 == suffix || $0.hasSuffix("." + suffix) }) else { return nil }
            if seen.insert(host).inserted { hosts.append(host) }
        }
        return hosts
    }

    private static func bypassList(_ hosts: [String], forChromium: Bool) -> [String] {
        var seen = Set<String>()
        return hosts.flatMap { host -> [String] in
            if host.hasPrefix("*.") {
                let base = String(host.dropFirst(2))
                return [base, forChromium ? host : "." + base]
            }
            return [forChromium && host.contains(":") ? "[\(host)]" : host]
        }.filter { seen.insert($0).inserted }
    }

    static func clientEnvironment(port: UInt16, inherited: [String: String], bypassHosts: [String] = []) -> [String: String] {
        var environment = inherited
        let proxy = "socks5h://127.0.0.1:\(port)"
        for key in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"] {
            environment[key] = proxy
        }
        environment["NO_PROXY"] = bypassList(loopbackBypassHosts + bypassHosts, forChromium: false).joined(separator: ",")
        environment["no_proxy"] = environment["NO_PROXY"]
        return environment
    }

    static func clientArguments(port: UInt16, bypassHosts: [String] = []) -> [String] {
        var arguments = ["--proxy-server=socks5://127.0.0.1:\(port)",
                         "--force-webrtc-ip-handling-policy=disable_non_proxied_udp", "--disable-quic"]
        let rules = bypassList(bypassHosts, forChromium: true)
        if !rules.isEmpty { arguments.append("--proxy-bypass-list=" + rules.joined(separator: ";")) }
        // Chromium can pre-resolve names outside SOCKS. Only direct destinations need the Mac's resolver.
        let exceptions = ["localhost", "*.localhost", "127.0.0.1", "127.*", "[::1]"] + rules
        arguments.append("--host-resolver-rules=" + (["MAP * ~NOTFOUND"] + exceptions.map { "EXCLUDE " + $0 }).joined(separator: ", "))
        return arguments
    }

    static let healthHost = "connectivitycheck.gstatic.com"

    static func proxyIsReachable(port: UInt16) -> Bool {
        proxyCheckFailure(port: port) == nil
    }

    static func validProbeHost(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return host.utf8.count <= 253 && labels.count > 1 && labels.last?.contains(where: \.isLetter) == true
            && labels.allSatisfy { $0.range(of: #"\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z"#, options: .regularExpression) != nil }
    }

    static func healthResponseFailure(exitCode: Int32, status: String) -> String? {
        if let failure = curlFailure(exitCode: exitCode) { return failure }
        guard status == "204" else {
            let code = status.count == 3 && status.allSatisfy(\.isNumber) ? status : tr("без кода", "no status")
            return tr("Проверка маршрута получила HTTP \(code) вместо 204. Проверь контрольный адрес и доступность сети.", "Route check returned HTTP \(code) instead of 204. Check the probe host and network.")
        }
        return nil
    }

    static func proxyCheckFailure(port: UInt16, host: String = healthHost) -> String? {
        probeFailure(port: port, host: host)?.message
    }

    struct ProbeFailure: Sendable {
        let issue: DiagnosticIssue
        let message: String
    }

    static func probeFailure(port: UInt16, host: String) -> ProbeFailure? {
        guard validProbeHost(host) else { return ProbeFailure(issue: .endpoint, message: tr("Проверь домен для проверки маршрута в дополнительных настройках.", "Check the probe domain in Advanced settings.")) }
        let output = Pipe()
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        probe.arguments = ["--disable", "--silent", "--head", "--noproxy", "",
                           "--proxy", "socks5h://127.0.0.1:\(port)", "--connect-timeout", "3",
                           "--max-time", "5", "--output", "/dev/null", "--write-out", "%{http_code}",
                           "https://\(host)/generate_204"]
        probe.environment = [:]
        probe.standardInput = FileHandle.nullDevice
        probe.standardOutput = output
        probe.standardError = FileHandle.nullDevice
        do {
            try probe.run()
            probe.waitUntilExit()
            guard probe.terminationReason == .exit else { return ProbeFailure(issue: .endpoint, message: tr("Система прервала HTTPS-проверку прокси.", "The system interrupted the HTTPS proxy check.")) }
            let status = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            guard let message = healthResponseFailure(exitCode: probe.terminationStatus, status: status) else { return nil }
            let issue = DiagnosticIssue.forProbe(exit: probe.terminationStatus)
            return ProbeFailure(issue: issue, message: message)
        } catch {
            return ProbeFailure(issue: .endpoint, message: tr("Не удалось запустить curl для проверки прокси.", "Could not start curl to check the proxy."))
        }
    }

    static func curlFailure(exitCode: Int32) -> String? {
        guard exitCode != 0 else { return nil }
        let reason = switch exitCode {
        case 5, 6: tr("Не удалось определить адрес через DNS", "DNS lookup failed")
        case 7: tr("Не удалось подключиться к локальному SOCKS5", "Could not connect to local SOCKS5")
        case 16, 92: tr("Ошибка HTTP/2 при проверке связи с контрольным доменом", "HTTP/2 error while checking connectivity to the probe host")
        case 28: tr("Истекло время проверки связи с контрольным доменом через прокси", "The connection to the probe host through the proxy timed out")
        case 35: tr("Не удалось установить TLS-соединение с контрольным доменом", "Could not establish a TLS connection to the probe host")
        case 51, 60, 77, 83, 90, 91: tr("Не удалось проверить TLS-сертификат контрольного домена", "Could not verify the probe host’s TLS certificate")
        case 52: tr("Через прокси пришёл пустой ответ от контрольного домена", "The probe host returned an empty response through the proxy")
        case 55, 56: tr("Соединение прервалось при обмене данными с контрольным доменом через прокси", "The connection dropped while exchanging data with the probe host through the proxy")
        case 97: tr("Ошибка SOCKS5 при подключении к контрольному адресу", "SOCKS5 error connecting to the probe host")
        default: tr("Не удалось проверить связь с контрольным доменом через прокси", "Could not reach the probe host through the proxy")
        }
        return "\(reason) (curl \(exitCode))."
    }

    static func freeLoopbackPort() -> UInt16? {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }

        var address = loopbackAddress(port: 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                guard bind(descriptor, socketAddress, length) == 0 else { return -1 }
                return Int(getsockname(descriptor, socketAddress, &length))
            }
        }
        guard result == 0 else { return nil }
        return UInt16(bigEndian: address.sin_port)
    }

    static func acceptsLocalSOCKS(port: UInt16) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }

        var timeout = timeval(tv_sec: 0, tv_usec: 350_000)
        var noSignal: Int32 = 1
        guard setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            return false
        }

        var address = loopbackAddress(port: port)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return false }

        let greeting: [UInt8] = [5, 1, 0]
        guard greeting.withUnsafeBytes({ send(descriptor, $0.baseAddress, $0.count, 0) }) == greeting.count else {
            return false
        }
        var reply = [UInt8](repeating: 0, count: 2)
        let count = reply.withUnsafeMutableBytes { recv(descriptor, $0.baseAddress, $0.count, MSG_WAITALL) }
        return count == 2 && reply == [5, 0]
    }

    static func sshOwnsPort(_ port: UInt16, pid: Int32) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-a", "-p", String(pid), "-iTCP@127.0.0.1:\(port)", "-sTCP:LISTEN", "-t"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    static func signedGoogleExecutable() throws -> URL {
        guard let executable = Bundle(url: appURL)?.executableURL?.resolvingSymlinksInPath(),
              executable.path.hasPrefix(appURL.resolvingSymlinksInPath().path + "/Contents/MacOS/"),
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw LauncherError.message(tr("Установи Antigravity App в /Applications/Antigravity.app.", "Install Antigravity at /Applications/Antigravity.app."))
        }
        let verification = Process()
        verification.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verification.arguments = ["--verify", "--deep", "--strict", "-R=\(googleSignature)", appURL.path]
        verification.standardOutput = FileHandle.nullDevice
        verification.standardError = FileHandle.nullDevice
        try verification.run()
        verification.waitUntilExit()
        guard verification.terminationStatus == 0 else {
            throw LauncherError.message(tr("Подпись Google не прошла проверку. Установи официальную сборку.", "Google signature verification failed. Install the official build."))
        }
        return executable
    }

    private static func loopbackAddress(port: UInt16) -> sockaddr_in {
        sockaddr_in(
            sin_len: UInt8(MemoryLayout<sockaddr_in>.size),
            sin_family: sa_family_t(AF_INET),
            sin_port: port.bigEndian,
            sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")),
            sin_zero: (0, 0, 0, 0, 0, 0, 0, 0)
        )
    }
}

enum LauncherError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        }
    }
}
