import Foundation

@MainActor
enum DiagnosticsChecks {
    static func run() {
        checkDetails()
        let data = SessionDiagnostics()
        for _ in 0..<120 { data.record(.lost) }
        precondition(data.events.count == 100)
        let start = ContinuousClock.now
        var totals = ConnectionStatistics(usesSSH: true, startedAt: start)
        data.begin(totals, restored: false)
        totals.sentBytes = 2000
        totals.receivedBytes = 4000
        data.sample(totals, now: start + .seconds(2))
        precondition(data.samples.last?.up == 1000 && data.samples.last?.down == 2000)
        data.sample(totals, now: start + .seconds(2))
        precondition(data.samples.count == 1)
        for i in 3...70 { data.sample(totals, now: start + .seconds(i)) }
        precondition(data.samples.count == 60 && data.samples.last?.up == 0)
        data.begin(totals, restored: true)
        precondition(data.recoveries == 1 && data.samples.isEmpty)
        data.socketHost = "private-host.example"
        data.result = DiagnosticResult(transport: .passed, socks: .passed, connect: .failed)
        precondition(!data.report.contains("private-host") && data.report.contains("SOCKS5"))
        // RFC 6455 section 1.3 example handshake.
        let nonce = Data("the sample nonce".utf8).base64EncodedString()
        let upgrade = "HTTP/1.1 101 Switching Protocols\r\nConnection: keep-alive, Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n200"
        precondition(DiagnosticProbe.validUpgrade(upgrade, key: nonce))
        precondition(!DiagnosticProbe.validUpgrade(upgrade, key: "invalid"))
        precondition(!DiagnosticProbe.validUpgrade(upgrade.replacingOccurrences(of: "101", with: "200"), key: nonce))
        precondition(!DiagnosticProbe.validSocketHost("a.localhost"))
        precondition(!DiagnosticProbe.validSocketHost("https://secret:password@test.example"))
        data.latencyMS = 50
        data.sample(totals, now: start + .seconds(80))
        precondition(!data.samples.isEmpty && data.recoveries == 1)
        data.clear()
        precondition(data.events.isEmpty && data.result == nil && data.latencyMS == nil)
        precondition(data.samples.isEmpty && data.recoveries == 0 && data.socketHost.isEmpty)
        data.sample(totals, now: start + .seconds(81))
        totals.sentBytes += 300
        data.sample(totals, now: start + .seconds(82))
        precondition(data.samples.count == 1 && data.samples[0].up == 300)
        print("Bounded event history, rate sampling and recoveries OK")
    }

    private static func checkDetails() {
        let cases: [(Int32, String, DiagnosticIssue?, String)] = [
            (56, "403 000", .connect, "SOCKS5"),
            (35, "200 000", .tls, "HTTP CONNECT"),
            (60, "200 000", .tls, "HTTP CONNECT"),
            (28, "200 000", .endpoint, "HTTP CONNECT"),
            (0, "200 503", .endpoint, "TLS"),
            (0, "200 204", nil, "HTTPS · 204")
        ]
        for (code, response, issue, last) in cases {
            var result = DiagnosticResult(socks: .passed)
            result.recordHTTP(exit: code, response: response)
            precondition(result.issue == issue && result.lastPassed == last)
        }
        let rules = ProxyTransport.parseBypassHosts("*.office.example,git.example")
        precondition(DomainDecision.evaluate("GIT.example.", rules: rules) == .direct("git.example"))
        for name in ["office.example", "a.b.office.example"] {
            precondition(DomainDecision.evaluate(name, rules: rules) == .direct("*.office.example"))
        }
        precondition(DomainDecision.evaluate("otheroffice.example", rules: rules) == .proxy)
        precondition(DomainDecision.evaluate("git.example", rules: []) == .proxy)
        precondition(DomainDecision.evaluate("git.example", rules: nil) == .invalidRules)
        precondition(DomainDecision.evaluate("https://secret@example.org", rules: rules) == .invalid)
        for host in ["localhost", "a.localhost", "127.0.0.9", "::1"] {
            precondition(DomainDecision.evaluate(host, rules: []) == .loopback)
        }
        let good = DiagnosticResult(connect: .passed, tls: .passed, https: .passed, websocket: .passed)
        precondition(VoiceCheck.microphone(.denied) == tr("Запрещён", "Denied"))
        precondition(VoiceCheck.network(good).contains("WSS"))
        precondition(VoiceCheck.network(.failure(.offline, ssh: false)) == CheckOutcome.failed.title)
        precondition(DiagnosticResult.failure(.ssh, ssh: true).authentication == .failed)
        precondition(DiagnosticResult.failure(.socks, ssh: false).socks == .failed)
        precondition(DiagnosticIssue.forProbe(exit: 97) == .socks)
        precondition(DiagnosticIssue.forProbe(exit: 60) == .tls)
        print("Diagnostic stages, denied microphone with working network and local domain rules OK")
    }
}
