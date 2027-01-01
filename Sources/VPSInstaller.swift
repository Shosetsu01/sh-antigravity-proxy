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
            throw LauncherError.message(tr("В сборке отсутствует скрипт для VPS.", "This build is missing the VPS script."))
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    @MainActor static func install(kind: ManagedProxyKind, port: UInt16, access: Access, script: String,
                                   sshConfiguration: URL? = nil,
                                   onProgress: @escaping @MainActor (String) -> Void) async throws -> RemoteProxyProfile {
        let outcome = try await execute(.install, kind: kind, port: port, access: access, expectedService: nil,
                                        script: script, sshConfiguration: sshConfiguration, onProgress: onProgress)
        guard case .installed(let profile) = outcome else {
            throw LauncherError.message(tr("VPS не подтвердил установку прокси.", "The VPS did not confirm proxy installation."))
        }
        return profile
    }

    @MainActor static func remove(kind: ManagedProxyKind, port: UInt16, access: Access, expectedHost: String,
                                  expectedCredentialSHA256: String, script: String, sshConfiguration: URL? = nil,
                                  onProgress: @escaping @MainActor (String) -> Void) async throws {
        guard expectedCredentialSHA256.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil else {
            throw LauncherError.message(tr("Не удалось определить сохранённый ключ службы прокси.", "Could not identify the saved proxy service key."))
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
            throw LauncherError.message(tr("Для выполнения нужен скрипт и порт от 1024 до 65535.", "A script and a port from 1024 to 65535 are required."))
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
                throw LauncherError.message(tr("Проверь адрес, порт SSH, логин и пароль VPS.", "Check the VPS address, SSH port, username and password."))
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
                throw LauncherError.message(tr("Проверь имя SSH-профиля или адрес VPS.", "Check the SSH profile name or VPS address."))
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
                throw LauncherError.message(tr("Не удалось определить адрес из SSH-профиля.", "Could not resolve the address from the SSH profile."))
            }
            host = resolved
        }

        if operation == .remove {
            guard let expectedService, host.caseInsensitiveCompare(expectedService.host) == .orderedSame else {
                throw LauncherError.message(tr("Адрес SSH отличается от адреса сохранённого подключения. Выберите тот же VPS.", "The SSH address differs from the saved connection address. Choose the same VPS."))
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
                failure = failures[code] ?? tr("Скрипт на VPS завершился с ошибкой.", "The VPS script failed.")
                if code.hasPrefix("missing_") && operation == .install {
                    failure = tr("На VPS нет обязательной системной утилиты. Нужны curl, OpenSSL, iproute2, flock и sha256sum. Для Shadowsocks также нужны tar и xz.", "A required system utility is missing on the VPS. Install curl, OpenSSL, iproute2, flock and sha256sum. Shadowsocks also requires tar and xz.")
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
                throw LauncherError.message(tr("Помощник не смог запустить скрипт по SSH (код \(status)). Проверь доступ к VPS.", "The helper could not run the script over SSH (code \(status)). Check access to the VPS."))
            }
            let message = operation == .install
                ? tr("VPS не подтвердил установку прокси. Повтори проверку через тот же вариант установки.", "The VPS did not confirm proxy installation. Repeat setup using the same method to check the service.")
                : tr("VPS не подтвердил удаление прокси. Проверь состояние сервиса или повтори удаление.", "The VPS did not confirm removal. Check the service or retry removal.")
            throw LauncherError.message(message)
        }
        return outcome
    }

    private static var stages: [String: String] {
        [
            "preflight": tr("Проверяю систему и свободный порт…", "Checking system requirements and port availability…"),
            "download": tr("Скачиваю серверный компонент и сверяю SHA-256…", "Downloading the server component and verifying SHA-256…"),
            "configure": tr("Создаю ключ и настройки прокси…", "Creating the proxy key and configuration…"),
            "start": tr("Запускаю отдельный сервис и проверяю порт…", "Starting a dedicated service and checking the port…"),
            "existing": tr("Нашёл сервис \(LauncherVersion.name). Проверяю его порт…", "Found the \(LauncherVersion.name) service. Checking its port…"),
            "remove-preflight": tr("Проверяю службу и файлы \(LauncherVersion.name)…", "Checking the \(LauncherVersion.name) service and files…"),
            "remove-stop": tr("Останавливаю службу прокси…", "Stopping the proxy service…"),
            "remove-files": tr("Удаляю файлы прокси и запись автозапуска…", "Removing proxy files and the startup entry…"),
            "remove-absent": tr("Служба и файлы прокси уже отсутствуют.", "The proxy service and files are already gone."),
        ]
    }

    private static var failures: [String: String] {
        [
            "admin": tr("Нужен вход по SSH как root или учётная запись с sudo без запроса пароля.", "Connect over SSH as root or use an account with passwordless sudo."),
            "system": tr("Для установки нужна Ubuntu 22.04 или 24.04 с работающим systemd.", "Installation requires Ubuntu 22.04 or 24.04 with systemd running."),
            "arch": tr("Архитектура VPS не поддерживается. Доступны x86_64 и ARM64.", "Unsupported VPS architecture. Use x86_64 or ARM64."),
            "occupied": tr("Выбранный порт уже занят. Укажи свободный порт и повтори.", "Port already in use. Choose a free port and try again."),
            "existing_port": tr("Этот сервис \(LauncherVersion.name) уже установлен на другом порту. Повтори установку с его портом.", "This \(LauncherVersion.name) service is already installed on another port. Repeat setup using that port."),
            "legacy_service": tr("Служба создана до 1.10.0. Для запуска или удаления нужна проверка файлов на VPS. См. docs/legacy-vps.md в репозитории.", "This service predates 1.10.0. Review its VPS files before starting or removing it. See docs/legacy-vps.en.md in the repository."),
            "conflict": tr("На VPS уже есть файлы или сервис с таким именем. Установка остановлена, чтобы их сохранить.", "The VPS already has files or a service with this name. Setup stopped to preserve them."),
            "locked": tr("На VPS уже выполняется установка этого прокси.", "Installation of this proxy is already in progress on the VPS."),
            "download": tr("VPS не смог скачать серверный компонент с GitHub.", "The VPS could not download the server component from GitHub."),
            "checksum": tr("Контрольная сумма серверного компонента не совпала.", "Server component checksum mismatch."),
            "archive": tr("В архиве отсутствует серверный компонент Shadowsocks.", "The archive does not contain the Shadowsocks server component."),
            "configure": tr("Не удалось создать настройки прокси на VPS.", "Could not create the proxy configuration on the VPS."),
            "certificate": tr("Не удалось создать сертификат Hysteria 2 на VPS.", "Could not create a Hysteria 2 certificate on the VPS."),
            "start": tr("Сервис на VPS не запустился или не открыл выбранный порт.", "The VPS service failed to start or open the selected port."),
            "interrupted": tr("Сеанс установки прерван. Повтори установку, чтобы проверить состояние сервиса.", "Installation interrupted. Repeat setup to check the service."),
            "input": tr("Скрипт отклонил протокол или номер порта.", "The script rejected the protocol or port number."),
            "install": tr("Установка на VPS завершилась ошибкой.", "VPS installation failed."),
            "remove_system": tr("Для удаления нужна Ubuntu 22.04 или 24.04 с работающим systemd.", "Removal requires Ubuntu 22.04 or 24.04 with systemd running."),
            "remove_conflict": tr("Служба или её файлы изменены либо не принадлежат \(LauncherVersion.name). Удаление остановлено.", "The service or its files have changed or do not belong to \(LauncherVersion.name). Removal stopped."),
            "remove_port": tr("Порт службы на VPS отличается от порта сохранённого профиля. Удаление остановлено.", "The VPS service port differs from the saved profile port. Removal stopped."),
            "remove_credential": tr("Ключ службы на VPS отличается от сохранённого ключа. Удаление остановлено.", "The VPS service key differs from the saved key. Removal stopped."),
            "remove_dependencies": tr("От службы прокси зависят другие службы systemd. Удаление остановлено.", "Other systemd services depend on this proxy service. Removal stopped."),
            "remove_locked": tr("На VPS уже выполняется операция с этим прокси.", "Another operation on this proxy is already running on the VPS."),
            "remove_stop": tr("Не удалось безопасно остановить службу на VPS.", "Could not safely stop the service on the VPS."),
            "remove_files": tr("Не удалось завершить удаление файлов прокси. Повтори удаление, чтобы проверить состояние.", "Could not finish removing proxy files. Retry removal to check the current state."),
            "remove_interrupted": tr("Сеанс удаления прерван. Повтори удаление, чтобы проверить состояние сервиса.", "Removal interrupted. Retry removal to check the service."),
        ]
    }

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
            throw LauncherError.message(tr("Не удалось подготовить вывод SSH.", "Could not prepare SSH output."))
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
                throw LauncherError.message(tr("Не удалось подготовить пароль для SSH.", "Could not prepare the SSH password."))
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
                throw LauncherError.message(tr("Не удалось прочитать вывод SSH.", "Could not read SSH output."))
            }
            if count <= 0 { try await Task.sleep(for: .milliseconds(50)) }
        }
        throw LauncherError.message(tr("Превышено время ожидания SSH. Повтори операцию, чтобы проверить состояние сервиса на VPS.", "SSH timed out. Repeat the operation to check the VPS service."))
    }
}
