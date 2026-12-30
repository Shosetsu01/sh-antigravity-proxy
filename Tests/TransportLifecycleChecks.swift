import Darwin
import Foundation

enum TransportLifecycleChecks {
    // The local ProxyCommand keeps SSH busy without contacting a server.
    private static func fixture() throws -> ManagedTransport {
        try ManagedTransport.start(
            arguments: ["ssh", "-F", "/dev/null", "-o", "ProxyCommand=exec /bin/sleep 15", "fixture.invalid"],
            environment: ["PATH": "/usr/bin:/bin", "LC_ALL": "C"], payload: Data(), diagnostics: Pipe()
        )
    }

    static func owner() throws -> Never {
        let transport = try fixture()
        try FileHandle.standardOutput.write(contentsOf: Data("\(transport.pid)".utf8))
        withExtendedLifetime(transport) { _exit(EXIT_SUCCESS) }
    }

    static func run() async throws {
        let listener = try await RoutingProxy.start(upstreamPort: 1080, bypassHosts: [], meter: ConnectionMeter())
        defer { listener.stop() }
        let occupied = try fixture()
        precondition(!occupied.stop(port: listener.port), "An occupied port must not count as a clean shutdown")
        let transport = try fixture()
        precondition(transport.isAlive)
        precondition(transport.stop())
        precondition(!transport.isAlive)
        let owner = Process()
        let output = Pipe()
        owner.executableURL = Bundle.main.executableURL
        owner.arguments = ["transport-owner"]
        owner.standardOutput = output
        try owner.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        owner.waitUntilExit()
        guard owner.terminationStatus == 0, let pid = pid_t(String(decoding: result, as: UTF8.self)), pid > 1 else {
            preconditionFailure("Transport fixture failed to launch")
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while kill(pid, 0) == 0 && ContinuousClock.now < deadline { usleep(10_000) }
        precondition(kill(pid, 0) == -1 && errno == ESRCH, "Transport outlived launcher")
    }
}
