import Foundation
import Network

enum RoutingProxyChecks {
    static func runAction(_ action: String) async throws -> Bool {
        guard action == "routing-fixture" else { return false }
        let arguments = CommandLine.arguments.dropFirst(2)
        guard let text = arguments.first, let upstreamPort = UInt16(text), upstreamPort > 0 else {
            throw POSIXError(.EINVAL)
        }

        let rules = RoutingBypass(["*.Work.Example", "Exact.Example", "192.0.2.8", "2001:0db8::8"])
        for name in ["WORK.EXAMPLE.", "a.b.work.example", "exact.example", "192.0.2.8",
                     "2001:db8::8", "localhost", "127.12.34.56", "::1"] {
            precondition(rules.contains(NWEndpoint.Host(name)), name)
        }
        for name in ["notwork.example", "work.example.evil", "sub.exact.example",
                     "192.0.2.9", "2001:db8::9", "unlisted.example"] {
            precondition(!rules.contains(NWEndpoint.Host(name)), name)
        }

        let meter = ConnectionMeter()
        let relay = try await RoutingProxy.start(upstreamPort: upstreamPort, bypassHosts: Array(arguments.dropFirst()), meter: meter)
        defer { relay.stop() }
        precondition(relay.isReady)
        FileHandle.standardOutput.write(Data("\(relay.port)\n".utf8))
        while let command = readLine() {
            switch command {
            case "disable": relay.setEnabled(false)
            case "enable": relay.setEnabled(true)
            case "stats":
                let stats = relay.stats
                FileHandle.standardOutput.write(Data("\(stats.proxied) \(stats.direct) \(stats.limited)\n".utf8))
                continue
            case "traffic":
                let snapshot = meter.snapshot
                FileHandle.standardOutput.write(Data("\(snapshot.sentBytes) \(snapshot.receivedBytes)\n".utf8))
                continue
            case "stop": return true
            default: throw POSIXError(.EINVAL)
            }
            precondition(relay.isReady == (command == "enable"))
            FileHandle.standardOutput.write(Data("OK\n".utf8))
        }
        return true
    }
}
