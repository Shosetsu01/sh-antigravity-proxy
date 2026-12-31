import Foundation
import Network

struct RoutingBypass: Sendable {
    private let exact: Set<NWEndpoint.Host>
    private let suffixes: [String]

    init(_ hosts: [String]) {
        var exact: Set<NWEndpoint.Host> = []
        var suffixes: [String] = []
        for host in hosts {
            let value = Self.name(host)
            if value.hasPrefix("*.") {
                let base = String(value.dropFirst(2))
                guard !base.isEmpty else { continue }
                exact.insert(.name(base, nil))
                suffixes.append("." + base)
            } else {
                exact.insert(NWEndpoint.Host(value))
            }
        }
        self.exact = exact
        self.suffixes = suffixes
    }

    private static func name(_ value: String) -> String {
        (value.hasSuffix(".") ? String(value.dropLast()) : value).lowercased()
    }

    func contains(_ host: NWEndpoint.Host) -> Bool {
        let normalized: NWEndpoint.Host
        if case .name(let name, _) = host {
            normalized = NWEndpoint.Host(Self.name(name))
        } else {
            normalized = host
        }
        if exact.contains(normalized) { return true }
        switch normalized {
        case .ipv4(let address): return address.rawValue.first == 127
        case .ipv6(let address): return address.isLoopback || (address.isIPv4Mapped && address.asIPv4?.rawValue.first == 127)
        case .name(let name, _):
            return name == "localhost" || name.hasSuffix(".localhost") || suffixes.contains(where: name.hasSuffix)
        @unknown default: return false
        }
    }
}

struct RouteStats: Equatable, Sendable {
    var proxied = 0
    var direct = 0
    var limited = 0
}

// The listener, active sessions, and every Network.framework callback share this serial queue.
final class RoutingProxy: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.antigravity-proxy.routing")
    private let listener: NWListener
    private var upstream: NWEndpoint.Port
    private let bypass: RoutingBypass
    private var meter: ConnectionMeter?
    private var startup: CheckedContinuation<Void, Error>?
    private var sessions: [ObjectIdentifier: SOCKSSession] = [:]
    private var boundPort: UInt16 = 0
    private var enabled = true
    private var stopped = false
    private var totals = RouteStats()
    var stats: RouteStats { queue.sync { totals } }
    func resetStats() { queue.sync { totals = RouteStats() } }
    private static let maximumSessions = 512

    var port: UInt16 { queue.sync { boundPort } }
    var isReady: Bool { queue.sync { !stopped && enabled && listener.state == .ready } }

    private init(upstreamPort: UInt16, bypassHosts: [String], listeningPort: UInt16, meter: ConnectionMeter?) throws {
        guard let upstream = NWEndpoint.Port(rawValue: upstreamPort), upstreamPort > 0,
              let local = NWEndpoint.Port(rawValue: listeningPort), upstreamPort != listeningPort else {
            throw NWError.posix(.EINVAL)
        }
        self.upstream = upstream
        self.meter = meter
        bypass = RoutingBypass(bypassHosts)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: local)
        listener = try NWListener(using: parameters)
    }

    static func start(upstreamPort: UInt16, bypassHosts: [String], listeningPort: UInt16 = 0, meter: ConnectionMeter? = nil) async throws -> RoutingProxy {
        try Task.checkCancellation()
        let proxy = try RoutingProxy(upstreamPort: upstreamPort, bypassHosts: bypassHosts, listeningPort: listeningPort, meter: meter)
        try await withCheckedThrowingContinuation { continuation in
            proxy.queue.async { proxy.listen(continuation) }
        }
        if Task.isCancelled {
            proxy.stop()
            throw CancellationError()
        }
        return proxy
    }

    private func listen(_ continuation: CheckedContinuation<Void, Error>) {
        startup = continuation
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, !self.stopped, self.enabled else { connection.cancel(); return }
            guard self.sessions.count < Self.maximumSessions else {
                self.totals.limited += 1
                connection.cancel()
                return
            }
            let id = ObjectIdentifier(connection)
            let session = SOCKSSession(client: connection, queue: self.queue, upstream: self.upstream, bypass: self.bypass, meter: self.meter, onReady: { [weak self] direct in
                if direct { self?.totals.direct += 1 }
                else { self?.totals.proxied += 1 }
            }) { [weak self] in
                self?.sessions.removeValue(forKey: id)
            }
            self.sessions[id] = session
            session.start()
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready:
                guard let port = self.listener.port, port != self.upstream else { self.shutdown(.posix(.EADDRINUSE)); return }
                self.boundPort = port.rawValue
                self.startup?.resume()
                self.startup = nil
            case .waiting(let error), .failed(let error): self.shutdown(error)
            case .cancelled: self.shutdown(.posix(.ECANCELED))
            default: break
            }
        }
        listener.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            if let self, self.startup != nil { self.shutdown(.posix(.ETIMEDOUT)) }
        }
    }

    func setEnabled(_ enabled: Bool, meter: ConnectionMeter? = nil) {
        queue.sync {
            guard !stopped else { return }
            if let meter { self.meter = meter }
            self.enabled = enabled
            if !enabled { closeSessions() }
        }
    }

    func switchUpstream(to port: UInt16, meter: ConnectionMeter) -> Bool {
        queue.sync {
            guard !stopped, enabled, listener.state == .ready, port != boundPort,
                  port > 0, let endpoint = NWEndpoint.Port(rawValue: port) else { return false }
            closeSessions()
            upstream = endpoint
            self.meter = meter
            return true
        }
    }

    func resume(upstreamPort: UInt16, meter: ConnectionMeter) -> Bool {
        queue.sync {
            guard !stopped, !enabled, listener.state == .ready, upstreamPort != boundPort,
                  let endpoint = NWEndpoint.Port(rawValue: upstreamPort), upstreamPort > 0 else { return false }
            upstream = endpoint
            self.meter = meter
            enabled = true
            return true
        }
    }

    func stop() { queue.sync { shutdown(.posix(.ECANCELED)) } }

    private func closeSessions() {
        for session in sessions.values { session.close() }
    }

    private func shutdown(_ error: NWError) {
        guard !stopped else { return }
        stopped = true
        listener.cancel()
        closeSessions()
        startup?.resume(throwing: error)
        startup = nil
    }

    deinit {
        listener.cancel()
        let active = sessions.values
        queue.async { for session in active { session.close() } }
    }
}

private final class SOCKSSession: @unchecked Sendable {
    private enum Phase { case greeting, request, streaming, closing, closed }
    private let client: NWConnection
    private let queue: DispatchQueue
    private let upstream: NWEndpoint.Port
    private let bypass: RoutingBypass
    private let onReady: @Sendable (Bool) -> Void
    private var isDirect = false
    private let onClose: @Sendable () -> Void
    private var meter: ConnectionMeter?
    private var peer: NWConnection?
    private var phase = Phase.greeting
    private var httpConnect = false
    private var endedDirections = 0

    init(client: NWConnection, queue: DispatchQueue, upstream: NWEndpoint.Port, bypass: RoutingBypass,
         meter: ConnectionMeter?, onReady: @escaping @Sendable (Bool) -> Void, onClose: @escaping @Sendable () -> Void) {
        self.client = client
        self.queue = queue
        self.upstream = upstream
        self.bypass = bypass
        self.meter = meter
        self.onReady = onReady
        self.onClose = onClose
    }

    func start() {
        client.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.phase != .streaming else { return }
            if self.phase == .request { self.fail(4) }
            else { self.close() }
        }
        read(2, from: client) { header in
            if header == Data("CO".utf8) {
                self.httpConnect = true
                self.phase = .request
                self.readConnect(header)
                return
            }
            guard header[0] == 5, header[1] > 0 else { self.close(); return }
            self.read(Int(header[1]), from: self.client) { methods in
                guard methods.contains(0) else { self.finish(with: Data([5, 255])); return }
                self.send(Data([5, 0]), to: self.client) {
                    self.phase = .request
                    self.readRequest()
                }
            }
        }
    }

    func close(gracefully: Bool = false) {
        guard phase != .closed else { return }
        phase = .closed
        peer?.stateUpdateHandler = nil
        if gracefully {
            client.cancel()
            peer?.cancel()
        } else {
            client.forceCancel()
            peer?.forceCancel()
        }
        onClose()
    }

    private func read(_ count: Int, from connection: NWConnection, then: @escaping @Sendable (Data) -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
            guard self.phase == .greeting || self.phase == .request else { return }
            guard error == nil, let data, data.count == count else { self.fail(); return }
            then(data)
        }
    }

    private func send(_ data: Data, to connection: NWConnection, then: @escaping @Sendable () -> Void) {
        connection.send(content: data, completion: .contentProcessed { error in
            guard self.phase == .greeting || self.phase == .request else { return }
            guard error == nil else { self.fail(); return }
            then()
        })
    }

    private func finish(with reply: Data) {
        guard phase != .closing, phase != .closed else { return }
        phase = .closing
        let reply = httpConnect ? Data("HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\n\r\n".utf8) : reply
        peer?.forceCancel()
        client.send(content: reply, contentContext: .finalMessage, completion: .contentProcessed { _ in
            self.close(gracefully: true)
        })
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.close() }
    }

    private static func reply(_ code: UInt8, bound: NWEndpoint? = nil) -> Data {
        let unspecified = Data([5, code, 0, 1, 0, 0, 0, 0, 0, 0])
        guard case .hostPort(let host, let port) = bound else { return unspecified }
        let address: Data
        switch host {
        case .ipv4(let ip): address = Data([5, code, 0, 1]) + ip.rawValue
        case .ipv6(let ip): address = Data([5, code, 0, 4]) + ip.rawValue
        default: return unspecified
        }
        return address + Data([UInt8(port.rawValue >> 8), UInt8(truncatingIfNeeded: port.rawValue)])
    }

    private func fail(_ code: UInt8 = 1) {
        if phase == .request { finish(with: Self.reply(code)) }
        else if phase != .closing { close() }
    }

    // The address field includes its optional length byte and the port, exactly as they appeared on the wire.
    private func readAddress(_ type: UInt8, from connection: NWConnection, then: @escaping @Sendable (Data) -> Void) {
        switch type {
        case 1, 4: read(type == 1 ? 6 : 18, from: connection, then: then)
        case 3:
            read(1, from: connection) { size in
                guard size[0] > 0 else { self.fail(8); return }
                self.read(Int(size[0]) + 2, from: connection) { then(size + $0) }
            }
        default: fail(8)
        }
    }

    // gRPC can speak HTTP CONNECT on the same loopback port as SOCKS5.
    // Read exactly through CRLF CRLF, leaving any subsequent TLS bytes untouched.
    private func readConnect(_ prefix: Data) {
        guard prefix.count < 8192 else { fail(); return }
        read(1, from: client) { byte in
            let data = prefix + byte
            guard data.suffix(4).elementsEqual([13, 10, 13, 10]) else {
                self.readConnect(data)
                return
            }
            guard let end = data.firstIndex(of: 13),
                  let line = String(data: data.prefix(upTo: end), encoding: .ascii),
                  line.hasPrefix("CONNECT "), line.hasSuffix(":443 HTTP/1.1") else {
                self.fail()
                return
            }
            let name = String(line.dropFirst(8).dropLast(":443 HTTP/1.1".count))
            guard name.utf8.count <= 253,
                  name.range(of: #"\A[a-zA-Z0-9._-]+\z"#, options: .regularExpression) != nil,
                  let port = NWEndpoint.Port(rawValue: 443) else {
                self.fail()
                return
            }
            let request = Data([5, 1, 0, 3, UInt8(name.utf8.count)]) + Data(name.utf8) + Data([1, 187])
            self.connect(host: NWEndpoint.Host(name), port: port, request: request)
        }
    }

    private func readRequest() {
        read(4, from: client) { header in
            guard header[0] == 5, header[2] == 0 else { self.fail(); return }
            guard header[1] == 1 else { self.fail(7); return }
            self.readAddress(header[3], from: self.client) { address in
                let bytes = address.dropLast(2)
                let host: NWEndpoint.Host?
                switch header[3] {
                case 1: host = IPv4Address(Data(bytes)).map(NWEndpoint.Host.ipv4)
                case 4: host = IPv6Address(Data(bytes)).map(NWEndpoint.Host.ipv6)
                default:
                    // Network.framework interprets '%' as an interface selector in a host string.
                    guard let text = String(bytes: bytes.dropFirst(), encoding: .utf8),
                          !text.contains("\0"), !text.contains("%") else {
                        self.fail(8)
                        return
                    }
                    host = NWEndpoint.Host(text)
                }
                let portValue = address.suffix(2).reduce(UInt16(0)) { ($0 << 8) | UInt16($1) }
                guard let host, portValue > 0, let port = NWEndpoint.Port(rawValue: portValue) else { self.fail(8); return }
                self.connect(host: host, port: port, request: header + address)
            }
        }
    }

    private func connect(host: NWEndpoint.Host, port: NWEndpoint.Port, request: Data) {
        let direct = bypass.contains(host)
        isDirect = direct
        if direct { meter = nil }
        let parameters = NWParameters.tcp
        parameters.preferNoProxies = true
        let remote = NWConnection(host: direct ? host : .ipv4(.loopback), port: direct ? port : upstream, using: parameters)
        peer = remote
        remote.stateUpdateHandler = { [weak self, weak remote] state in
            guard let self, let remote, self.phase == .request else { return }
            switch state {
            case .ready:
                remote.stateUpdateHandler = nil
                if direct { self.beginStreaming(reply: Self.reply(0, bound: remote.currentPath?.localEndpoint), peer: remote) }
                else { self.negotiate(peer: remote, request: request) }
            case .waiting(let error), .failed(let error):
                self.fail(error == .posix(.ECONNREFUSED) ? 5 : 4)
            case .cancelled: self.fail()
            default: break
            }
        }
        remote.start(queue: queue)
    }

    private func negotiate(peer: NWConnection, request: Data) {
        send(Data([5, 1, 0]), to: peer) {
            self.read(2, from: peer) { method in
                guard method == Data([5, 0]) else { self.fail(); return }
                self.send(request, to: peer) {
                    self.read(4, from: peer) { header in
                        guard header[0] == 5, header[2] == 0 else { self.fail(); return }
                        self.readAddress(header[3], from: peer) { address in
                            let reply = header + address
                            if header[1] == 0 { self.beginStreaming(reply: reply, peer: peer) }
                            else { self.finish(with: reply) }
                        }
                    }
                }
            }
        }
    }

    private func beginStreaming(reply: Data, peer: NWConnection) {
        let reply = httpConnect ? Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8) : reply
        send(reply, to: client) {
            self.phase = .streaming
            self.onReady(self.isDirect)
            self.copy(from: self.client, to: peer)
            self.copy(from: peer, to: self.client)
        }
    }

    private func copy(from source: NWConnection, to destination: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { content, _, eof, error in
            guard self.phase == .streaming else { return }
            guard error == nil else { self.close(); return }
            let count = content?.count ?? 0
            // Wait for this write before reading again. A FIN closes only this direction.
            destination.send(content: content, contentContext: eof ? .finalMessage : .defaultMessage, completion: .contentProcessed { error in
                if error == nil { self.meter?.record(count, fromClient: source === self.client) }
                guard self.phase == .streaming else { return }
                guard error == nil else { self.close(); return }
                if eof {
                    self.endedDirections += 1
                    if self.endedDirections == 2 { self.close(gracefully: true) }
                } else {
                    self.copy(from: source, to: destination)
                }
            })
        }
    }
}
