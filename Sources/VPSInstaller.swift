import Darwin
import Foundation

enum VPSInstaller {
    enum Operation: String, Sendable {
        case install, remove
    }

    enum Access {
        case password(VPSProfile, String)
        case key(String, URL?)
    }

    private enum Outcome {
        case installed(RemoteProxyProfile)
        case removed
    }

    static func defaultPort(for kind: ManagedProxyKind) -> UInt16 {
        kind == .shadowsocks ? 28388 : 24443
    }

    static func script(for operation: Operation = .install, bundle: Bundle = .main) throws -> String {
        let name = operation == .install ? "setup-vps-proxy" : "remove-vps-proxy"
        guard let url = bundle.url(forResource: name, withExtension: "sh") else {
            throw LauncherError.message("В сборке отсутствует скрипт для VPS.")
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    @MainActor static func install(kind: ManagedProxyKind, port: UInt16, access: Access, script: String,
                                   sshConfiguration: URL? = nil,
                                   onProgress: @escaping @MainActor (String) -> Void) async throws -> RemoteProxyProfile {
        let outcome = try await execute(.install, kind: kind, port: port, access: access, expectedService: nil,
                                        script: script, sshConfiguration: sshConfiguration, onProgress: onProgress)
        guard case .installed(let profile) = outcome else {
            throw LauncherError.message("VPS не подтвердил установку прокси.")
        }
        return profile
    }

    @MainActor static func remove(kind: ManagedProxyKind, port: UInt16, access: Access, expectedHost: String,
                                  expectedCredentialSHA256: String, script: String, sshConfiguration: URL? = nil,
                                  onProgress: @escaping @MainActor (String) -> Void) async throws {
        guard expectedCredentialSHA256.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil else {
            throw LauncherError.message("Не удалось определить сохранённый ключ службы прокси.")
        }
        _ = try await execute(.remove, kind: kind, port: port, access: access,
                              expectedService: (expectedHost, expectedCredentialSHA256),
                              script: script, sshConfiguration: sshConfiguration, onProgress: onProgress)
    }

    @MainActor private static func execute(_ operation: Operation, kind: ManagedProxyKind, port: UInt16, access: Access,
                                           expectedService: (host: String, credentialSHA256: String)?,
                                           script: String, sshConfiguration: URL?,
                                           onProgress: @MainActor (String) -> Void) async throws -> Outcome {
        guard port >= 1024, !script.isEmpty, !script.contains("\0") else {
            throw LauncherError.message("Для выполнения нужен скрипт и порт от 1024 до 65535.")
        }

        let target: String
        let host: String
        let password: String?
        var options = (sshConfiguration.map { ["-F", $0.path] } ?? []) + [
            "-T", "-n", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=8",
            "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
            "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no", "-o", "ForwardX11=no",
            "-o", "PermitLocalCommand=no", "-o", "RemoteCommand=none",
            "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ForkAfterAuthentication=no",
        ]

        switch access {
        case .password(let profile, let secret):
            guard ProxyTransport.validSSHAddress(profile.address), ProxyTransport.validSSHLogin(profile.login),
                  profile.port > 0, ProxyTransport.validSSHPassword(secret) else {
                throw LauncherError.message("Проверь адрес, порт SSH, логин и пароль VPS.")
            }
            host = profile.address
            target = "\(profile.login)@\(host)"
            password = secret
            if sshConfiguration == nil { options = ["-F", "/dev/null"] + options }
            options += [
                "-p", String(profile.port), "-o", "HostName=\(host)", "-o", "BatchMode=no", "-o", "StrictHostKeyChecking=ask",
                "-o", "UpdateHostKeys=no", "-o", "PreferredAuthentications=password",
                "-o", "PasswordAuthentication=yes", "-o", "NumberOfPasswordPrompts=1",
            ]
        case .key(let profile, let key):
            guard ProxyTransport.validSSHHost(profile) else {
                throw LauncherError.message("Проверь имя SSH-профиля или адрес VPS.")
            }
            target = profile
            password = nil
            options += [
                "-o", "BatchMode=no", "-o", "StrictHostKeyChecking=ask", "-o", "UpdateHostKeys=no",
                "-o", "PreferredAuthentications=publickey", "-o", "PasswordAuthentication=no",
                "-o", "KbdInteractiveAuthentication=no",
            ]
            if let key { options += ["-o", "IdentitiesOnly=yes", "-i", key.path] }
            var resolved: String?
            let status = try await runSSH(arguments: ["-G"] + options + [target], password: nil, timeout: .seconds(10)) { line in
                if line.hasPrefix("hostname ") { resolved = String(line.dropFirst("hostname ".count)) }
            }
            guard status == 0, let resolved, ProxyTransport.validSSHAddress(resolved) else {
                throw LauncherError.message("Не удалось определить адрес из SSH-профиля.")
            }
            host = resolved
        }

        if operation == .remove {
            guard let expectedService, host.caseInsensitiveCompare(expectedService.host) == .orderedSame else {
                throw LauncherError.message("Адрес SSH отличается от адреса сохранённого подключения. Выберите тот же VPS.")
            }
            options += ["-o", "HostName=\(host)", "-o", "CanonicalizeHostname=no"]
        }

        let diagnostics = SSHTrafficMeter(port: 0)
        var outcome: Outcome?
        var failure: String?
        var started = false
        let command = remoteCommand(kind: kind, port: port, script: script,
                                    credentialSHA256: expectedService?.credentialSHA256)
        let status = try await runSSH(arguments: options + [target, command], password: password, timeout: .seconds(240)) { line in
            if line.hasPrefix("AG_STAGE "), let stage = stages[String(line.dropFirst("AG_STAGE ".count))] {
                started = true
                onProgress(stage)
            } else if line.hasPrefix("AG_ERROR ") {
                let code = String(line.dropFirst("AG_ERROR ".count))
                failure = failures[code] ?? "Скрипт на VPS завершился с ошибкой."
                if code.hasPrefix("missing_") && operation == .install {
                    failure = "На VPS нет обязательной системной утилиты. Нужны curl, OpenSSL, iproute2, flock и sha256sum. Для Shadowsocks также нужны tar и xz."
                }
            } else if started, operation == .install, let profile = result(line, kind: kind, host: host, port: port) {
                outcome = .installed(profile)
            } else if started, operation == .remove, line == "AG_REMOVED \(kind.rawValue) \(port)" {
                outcome = .removed
            } else if !started {
                diagnostics.consume(Data((line + "\n").utf8))
            }
        }
        diagnostics.finish()
        guard status == 0, failure == nil, started, let outcome else {
            if let message = failure ?? diagnostics.failure?.message { throw LauncherError.message(message) }
            if !started {
                throw LauncherError.message("Помощник не смог запустить скрипт по SSH (код \(status)). Проверь доступ к VPS.")
            }
            let message = operation == .install
                ? "VPS не подтвердил установку прокси. Повтори проверку через тот же вариант установки."
                : "VPS не подтвердил удаление прокси. Проверь состояние сервиса или повтори удаление."
            throw LauncherError.message(message)
        }
        return outcome
    }

    private static let stages = [
        "preflight": "Проверяю систему и свободный порт…",
        "download": "Скачиваю серверный компонент и сверяю SHA-256…",
        "configure": "Создаю ключ и настройки прокси…",
        "start": "Запускаю отдельный сервис и проверяю порт…",
        "existing": "Нашёл сервис Antigravity Proxy. Проверяю его порт…",
        "remove-preflight": "Проверяю службу и файлы Antigravity Proxy…",
        "remove-stop": "Останавливаю службу прокси…",
        "remove-files": "Удаляю файлы прокси и запись автозапуска…",
        "remove-absent": "Служба и файлы прокси уже отсутствуют.",
    ]

    private static let failures = [
        "admin": "Нужен вход по SSH как root или учётная запись с sudo без запроса пароля.",
        "system": "Для установки нужна Ubuntu 22.04 или 24.04 с работающим systemd.",
        "arch": "Архитектура VPS не поддерживается. Доступны x86_64 и ARM64.",
        "occupied": "Выбранный порт уже занят. Укажи свободный порт и повтори.",
        "existing_port": "Этот сервис Antigravity Proxy уже установлен на другом порту. Повтори установку с его портом.",
        "legacy_service": "Служба создана до 1.10.0. Для запуска или удаления нужна проверка файлов на VPS. См. docs/legacy-vps.md в репозитории.",
        "conflict": "На VPS уже есть файлы или сервис с таким именем. Установка остановлена, чтобы их сохранить.",
        "locked": "На VPS уже выполняется установка этого прокси.",
        "download": "VPS не смог скачать серверный компонент с GitHub.",
        "checksum": "Контрольная сумма серверного компонента не совпала.",
        "archive": "В архиве отсутствует серверный компонент Shadowsocks.",
        "configure": "Не удалось создать настройки прокси на VPS.",
        "certificate": "Не удалось создать сертификат Hysteria 2 на VPS.",
        "start": "Сервис на VPS не запустился или не открыл выбранный порт.",
        "interrupted": "Сеанс установки прерван. Повтори установку, чтобы проверить состояние сервиса.",
        "input": "Скрипт отклонил протокол или номер порта.",
        "install": "Установка на VPS завершилась ошибкой.",
        "remove_system": "Для удаления нужна Ubuntu 22.04 или 24.04 с работающим systemd.",
        "remove_conflict": "Служба или её файлы изменены либо не принадлежат Antigravity Proxy. Удаление остановлено.",
        "remove_port": "Порт службы на VPS отличается от порта сохранённого профиля. Удаление остановлено.",
        "remove_credential": "Ключ службы на VPS отличается от сохранённого ключа. Удаление остановлено.",
        "remove_dependencies": "От службы прокси зависят другие службы systemd. Удаление остановлено.",
        "remove_locked": "На VPS уже выполняется операция с этим прокси.",
        "remove_stop": "Не удалось безопасно остановить службу на VPS.",
        "remove_files": "Не удалось завершить удаление файлов прокси. Повтори удаление, чтобы проверить состояние.",
        "remove_interrupted": "Сеанс удаления прерван. Повтори удаление, чтобы проверить состояние сервиса.",
    ]

    static func remoteCommand(kind: ManagedProxyKind, port: UInt16, script: String,
                              credentialSHA256: String? = nil) -> String {
        let quoted = "'" + script.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let credentialArgument = credentialSHA256.map { " '" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" } ?? ""
        return """
        if [ "$(/usr/bin/id -u)" -eq 0 ]; then
          set --
        elif /usr/bin/sudo -n /usr/bin/true >/dev/null 2>&1; then
          set -- /usr/bin/sudo -n
        else
          printf 'AG_ERROR admin\\n'
          exit 1
        fi
        exec "$@" /bin/bash -c \(quoted) ag-setup \(kind.rawValue) \(port)\(credentialArgument)
        """
    }

    static func result(_ line: String, kind: ManagedProxyKind, host: String, port: UInt16) -> RemoteProxyProfile? {
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "AG_RESULT",
              let key = Data(base64Encoded: String(parts[1])) else { return nil }
        let fingerprint: String?
        if kind == .shadowsocks {
            guard key.count == 16, parts[2] == "-" else { return nil }
            fingerprint = nil
        } else {
            guard key.count == 24,
                  parts[2].range(of: #"\A(?:[A-F0-9]{2}:){31}[A-F0-9]{2}\z"#, options: .regularExpression) != nil else { return nil }
            fingerprint = parts[2].replacingOccurrences(of: ":", with: "").lowercased()
        }
        return RemoteProxyProfile(kind: kind, host: host, port: port, secret: String(parts[1]), fingerprint: fingerprint)
    }

    @MainActor private static func runSSH(arguments: [String], password: String?, timeout: Duration,
                                         line: (String) -> Void) async throws -> Int32 {
        let process = Process()
        let pipe = Pipe()
        let output = pipe.fileHandleForReading
        let outputFD = output.fileDescriptor
        guard fcntl(outputFD, F_SETFL, O_NONBLOCK) != -1 else {
            throw LauncherError.message("Не удалось подготовить вывод SSH.")
        }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        let input = password.map { _ in Pipe() }
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        if let executable = Bundle.main.executableURL {
            environment = ProxyTransport.passwordSSHEnvironment(executable: executable, inherited: environment)
        }
        process.standardInput = input as Any? ?? FileHandle.nullDevice
        process.environment = environment
        try Task.checkCancellation()
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        if let input, let password {
            let writer = input.fileHandleForWriting
            defer { try? writer.close() }
            guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                throw LauncherError.message("Не удалось подготовить пароль для SSH.")
            }
            try writer.write(contentsOf: Data(password.utf8))
        }

        let deadline = ContinuousClock.now + timeout
        var buffer = [UInt8](repeating: 0, count: 4096)
        var partial: [UInt8] = []
        var overflow = false
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { Darwin.read(outputFD, $0.baseAddress, $0.count) }
            if count > 0 {
                for byte in buffer.prefix(count) {
                    if byte == 10 {
                        if !overflow { line(String(decoding: partial, as: UTF8.self)) }
                        partial.removeAll(keepingCapacity: true)
                        overflow = false
                    } else if partial.count < 4096 {
                        partial.append(byte)
                    } else {
                        overflow = true
                    }
                }
            } else if count == 0 && !process.isRunning {
                if !overflow && !partial.isEmpty { line(String(decoding: partial, as: UTF8.self)) }
                return process.terminationStatus
            } else if count < 0 && errno != EAGAIN && errno != EINTR {
                throw LauncherError.message("Не удалось прочитать вывод SSH.")
            }
            if count <= 0 { try await Task.sleep(for: .milliseconds(50)) }
        }
        throw LauncherError.message("Превышено время ожидания SSH. Повтори операцию, чтобы проверить состояние сервиса на VPS.")
    }
}
