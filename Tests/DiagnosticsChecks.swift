import Foundation

@MainActor
enum DiagnosticsChecks {
    static func run() {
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
        data.resetRoute()
        precondition(data.result == nil && data.latencyMS == nil)
        data.clear()
        precondition(data.events.isEmpty)
        print("Bounded event history, rate sampling and recoveries OK")
    }
}
