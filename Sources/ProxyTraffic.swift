import Foundation
import os

struct ConnectionStatistics: Equatable, Sendable {
    let usesSSH: Bool
    let startedAt: ContinuousClock.Instant
    var endedAt: ContinuousClock.Instant?
    var sentBytes: UInt64 = 0
    var receivedBytes: UInt64 = 0

    var isActive: Bool { endedAt == nil }

    func elapsed(at instant: ContinuousClock.Instant) -> Duration {
        max(.zero, startedAt.duration(to: endedAt ?? instant))
    }
}

final class ConnectionMeter: Sendable {
    private let totals = OSAllocatedUnfairLock(initialState: (sentBytes: UInt64(0), receivedBytes: UInt64(0)))

    var snapshot: (sentBytes: UInt64, receivedBytes: UInt64) { totals.withLock { $0 } }

    func record(_ count: Int, fromClient: Bool) {
        guard count > 0 else { return }
        totals.withLock { bytes in
            if fromClient { bytes.sentBytes += UInt64(count) }
            else { bytes.receivedBytes += UInt64(count) }
        }
    }
}

struct SSHFailure: LocalizedError, Sendable {
    let message: String
    let requiresUser: Bool
    var errorDescription: String? { message }

    // SSH diagnostics can contain server names, local paths and text supplied by the remote host.
    fileprivate static func recognize(_ message: String) -> Self? {
        let line = message.lowercased()
        if line.contains("exceeded maxstartups") || line.contains("too many connections") || line.contains("too many concurrent connections") {
            return Self(message: tr("VPS достиг лимита одновременных подключений SSH.", "The VPS reached its limit for concurrent SSH connections."), requiresUser: false)
        }
        guard !line.hasPrefix("debug") else { return nil }
        if line.contains("remote host identification has changed") || line.contains("host key for ") && line.contains("has changed") {
            return Self(message: tr("Ключ VPS изменился. Сверь отпечаток ключа с владельцем сервера и проверь запись в known_hosts.", "The VPS host key changed. Verify its fingerprint with the server owner and check known_hosts."), requiresUser: true)
        }
        if line.hasPrefix("no ") && line.contains("host key is known for") {
            return Self(message: tr("Для VPS нет подтверждённого ключа. Сверь отпечаток и подключись вручную.", "No trusted key for this VPS. Verify the fingerprint and connect manually."), requiresUser: true)
        }
        if line.contains("host key verification failed") || line.contains("revoked host key") || line.contains("possible dns spoofing") {
            return Self(message: tr("SSH не смог подтвердить ключ VPS. Сверь отпечаток и проверь запись в known_hosts.", "SSH could not verify the VPS host key. Check its fingerprint and known_hosts."), requiresUser: true)
        }
        if line.hasPrefix("warning: identity file ") || line.hasPrefix("no such identity:") ||
           line.hasPrefix("load key ") || line.contains("unprotected private key file") {
            return Self(message: tr("Приватный ключ недоступен. Проверь файл, его формат и права доступа.", "Private key unavailable. Check the file, format and permissions."), requiresUser: true)
        }
        if line.hasPrefix("sign_and_send_pubkey: signing failed") {
            return Self(message: tr("SSH не смог подписать запрос на вход. Проверь ключ в ssh-agent.", "SSH could not sign the login request. Check the key in ssh-agent."), requiresUser: true)
        }
        if line.contains("too many authentication failures") {
            return Self(message: tr("VPS прервал вход после нескольких попыток авторизации. Проверь логин и выбранный ключ или пароль.", "The VPS ended login after too many authentication attempts. Check your username and selected key or password."), requiresUser: true)
        }
        if line.contains("permission denied (") || line.hasPrefix("permission denied") || line.contains("authentication failed") {
            return Self(message: tr("VPS отклонил вход по SSH. Проверь логин и ключ или пароль.", "The VPS rejected the SSH login. Check your username and key or password."), requiresUser: true)
        }
        if line.contains("could not resolve hostname") {
            return Self(message: tr("DNS не смог определить адрес VPS. Проверь имя сервера и сеть.", "DNS could not resolve the VPS address. Check the server name and network."), requiresUser: false)
        }
        if line.contains("address already in use") {
            return Self(message: tr("Локальный порт SOCKS5 уже занят.", "The local SOCKS5 port is already in use."), requiresUser: false)
        }
        if line.contains("timed out") || line.hasPrefix("timeout, server ") {
            return Self(message: tr("Истекло время ожидания ответа SSH от VPS.", "The SSH connection to the VPS timed out."), requiresUser: false)
        }
        if line.contains("connection refused") {
            return Self(message: tr("VPS отклонил TCP-подключение. Проверь порт и доступность SSH.", "The VPS refused the TCP connection. Check the port and SSH service."), requiresUser: false)
        }
        if line.contains("no route to host") || line.contains("network is unreachable") || line.contains("network is down") {
            return Self(message: tr("По сети нет доступа к VPS.", "The VPS is unreachable from this network."), requiresUser: false)
        }
        if line.contains("connection reset") {
            return Self(message: tr("SSH-соединение с VPS сброшено.", "The SSH connection to the VPS was reset."), requiresUser: false)
        }
        if line.contains("broken pipe") {
            return Self(message: tr("SSH-соединение с VPS оборвалось при передаче данных.", "The SSH connection to the VPS dropped during data transfer."), requiresUser: false)
        }
        if line.contains("closed by remote host") || line.hasPrefix("connection closed by ") || line.hasPrefix("received disconnect from ") {
            return Self(message: tr("VPS закрыл SSH-соединение.", "The VPS closed the SSH connection."), requiresUser: false)
        }
        return nil
    }
}

final class SSHTrafficMeter: Sendable {
    private struct State {
        enum Opening { case accepted, requested, health }
        let healthHost: String

        var line = Data()
        var acceptedOnProxyPort = false
        var channels: [Int: Opening] = [:]
        var confirmed = 0
        var failure: SSHFailure?
        var healthFailure: SSHFailure?
        var isFinished = false

        mutating func finishLine(listener: String) {
            guard !line.isEmpty else { return }
            record(String(decoding: line, as: UTF8.self), listener: listener)
            line.removeAll(keepingCapacity: true)
        }

        mutating func record(_ raw: String, listener: String) {
            let message = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.hasPrefix("Authenticated to ") || message.hasPrefix("debug1: Entering interactive session") {
                failure = nil
                healthFailure = nil
                return
            }
            if message.hasPrefix("debug1: Connection to port ") {
                acceptedOnProxyPort = message.hasPrefix(listener)
                return
            }

            let line: Substring
            if message.hasPrefix("debug1: channel ") || message.hasPrefix("debug2: channel ") {
                line = message.dropFirst("debug1: channel ".count)
            } else if message.hasPrefix("channel ") {
                line = message.dropFirst("channel ".count)
            } else {
                if failure?.requiresUser != true, let reason = SSHFailure.recognize(message), failure == nil || reason.requiresUser {
                    failure = reason
                }
                return
            }
            guard let separator = line.firstIndex(of: ":"), let channel = Int(line[..<separator]) else { return }
            let event = line[line.index(after: separator)...]
            if event.hasPrefix(" new dynamic-tcpip ") {
                if acceptedOnProxyPort { channels[channel] = .accepted }
                acceptedOnProxyPort = false
            } else if event.hasPrefix(" dynamic request: socks5 "), channels[channel] == .accepted {
                let probe = event.hasPrefix(" dynamic request: socks5 host \(healthHost) port 443 command ")
                channels[channel] = probe ? .health : .requested
            } else if event.hasPrefix(" open confirm ") {
                let opening = channels.removeValue(forKey: channel)
                if opening == .requested { confirmed += 1 }
                if opening == .health { healthFailure = nil }
            } else if event.hasPrefix(" open failed:") || event.hasPrefix(" free:") {
                if channels.removeValue(forKey: channel) == .health {
                    healthFailure = event.hasPrefix(" open failed: administratively prohibited")
                        ? SSHFailure(message: tr("VPS запретил пересылку TCP к контрольному адресу. Проверь ограничения SSH на сервере.", "The VPS blocked TCP forwarding to the probe host. Check the SSH restrictions on the server."), requiresUser: true)
                        : nil
                }
            }
        }
    }

    private let listener: String
    private let state: OSAllocatedUnfairLock<State>

    init(port: UInt16, healthHost: String = ProxyTransport.healthHost) {
        state = OSAllocatedUnfairLock(initialState: State(healthHost: healthHost))
        listener = "debug1: Connection to port \(port) forwarding to socks port 0 requested."
    }

    var confirmedConnections: Int { state.withLock { $0.confirmed } }
    var failure: SSHFailure? { state.withLock { $0.failure ?? $0.healthFailure } }
    var isFinished: Bool { state.withLock { $0.isFinished } }

    func finish() {
        state.withLock { state in
            state.finishLine(listener: listener)
            state.line = Data()
            state.isFinished = true
        }
    }

    func consume(_ data: Data) {
        state.withLock { state in
            guard !state.isFinished else { return }
            for byte in data {
                if byte == 0x0a {
                    state.finishLine(listener: listener)
                } else if state.line.count < 512 {
                    state.line.append(byte)
                }
            }
        }
    }
}
