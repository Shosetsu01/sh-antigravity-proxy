import Darwin
import Foundation

// Only processes observed under this launch belong to the session. The start time protects against PID reuse.
private struct ChildID: Hashable, Sendable {
    let pid: pid_t
    let seconds: UInt64
    let microseconds: UInt64

    static func info(_ pid: pid_t) -> proc_bsdinfo? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    init(_ info: proc_bsdinfo) {
        pid = pid_t(info.pbi_pid)
        seconds = info.pbi_start_tvsec
        microseconds = info.pbi_start_tvusec
    }

    var current: proc_bsdinfo? {
        guard let info = Self.info(pid), ChildID(info) == self, info.pbi_status != SZOMB else { return nil }
        return info
    }

    var children: [ChildID] {
        var capacity = 16
        while true {
            var pids = [pid_t](repeating: 0, count: capacity)
            let bytes = pids.withUnsafeMutableBytes {
                proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(pid), $0.baseAddress, Int32($0.count))
            }
            let count = max(0, Int(bytes)) / MemoryLayout<pid_t>.size
            if count < capacity {
                return pids.prefix(count).compactMap { candidate in
                    guard let info = Self.info(candidate), info.pbi_ppid == UInt32(pid) else { return nil }
                    return ChildID(info)
                }
            }
            capacity *= 2
        }
    }
}

private struct ClientTree {
    let root: ChildID
    var members: Set<ChildID>
    private var stopped = Set<ChildID>()

    init?(pid: pid_t) {
        guard let info = ChildID.info(pid) else { return nil }
        root = ChildID(info)
        members = [root]
    }

    init(root: ChildID) {
        self.root = root
        members = [root]
    }

    mutating func refresh() {
        var pending = Array(members)
        var found = Set<ChildID>()
        while let id = pending.popLast() {
            guard found.insert(id).inserted, id.current != nil else { continue }
            pending.append(contentsOf: id.children)
        }
        members = found.filter { $0.current != nil }
        stopped.formIntersection(members)
    }

    mutating func pause() -> Bool {
        let deadline = ContinuousClock.now + .seconds(1)
        repeat {
            refresh()
            var allStopped = true
            for id in [root] + members.filter({ $0 != root }) {
                guard let info = id.current, info.pbi_status != SSTOP else { continue }
                allStopped = false
                if kill(id.pid, SIGSTOP) == 0 { stopped.insert(id) }
            }
            if allStopped { return true }
            usleep(5_000)
        } while ContinuousClock.now < deadline
        return false
    }

    mutating func resume() -> Bool {
        for id in stopped where id.current != nil {
            if kill(id.pid, SIGCONT) != 0 && errno != ESRCH { return false }
        }
        stopped.removeAll()
        return true
    }

    mutating func terminate() {
        _ = pause()
        for id in members where id.current != nil { _ = kill(id.pid, SIGKILL) }
    }
}

final class ManagedClient {
    static let supervisorArgument = "--supervise-antigravity"
    static let executeArgument = "--run-managed-antigravity"
    static let signatureFailure: Int32 = 126
    private struct Channel: Sendable {
        let process: Process
        let control: FileHandle
        let replies: FileHandle
    }
    private let channel: Channel
    private let root: ChildID
    private var recovery: ClientTree
    var process: Process { channel.process }
    var pid: pid_t { root.pid }
    var rootIsAlive: Bool { root.current != nil }

    private init(channel: Channel, root: ChildID) {
        self.channel = channel
        self.root = root
        recovery = ClientTree(root: root)
    }

    private static func prepare(supervisor: URL, arguments: [String], environment: [String: String]) throws -> (Channel, ChildID) {
        let input = Pipe()
        let output = Pipe()
        let control = input.fileHandleForWriting
        let replies = output.fileHandleForReading
        let process = Process()
        process.executableURL = supervisor
        process.arguments = [Self.supervisorArgument] + arguments
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard fcntl(control.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw LauncherError.message(tr("Не удалось включить защиту сессии.", "Could not enable session protection."))
        }
        try process.run()
        var pid: pid_t = 0
        guard withUnsafeMutableBytes(of: &pid, { read(replies, into: $0, timeout: 10_000) }),
              let info = ChildID.info(pid), info.pbi_ppid == UInt32(process.processIdentifier) else {
            try? control.close()
            throw LauncherError.message(tr("Antigravity не подтвердил защищённый запуск.", "Antigravity did not confirm a protected launch."))
        }
        return (Channel(process: process, control: control, replies: replies), ChildID(info))
    }

    @MainActor
    static func start(supervisor: URL, arguments: [String], environment: [String: String],
                      allowStart: () -> Bool) async throws -> ManagedClient {
        let (channel, root) = try await Task.detached { try prepare(supervisor: supervisor, arguments: arguments, environment: environment) }.value
        guard allowStart() else {
            try? channel.control.close()
            throw LauncherError.message(tr("Условия запуска изменились. Проверь соединение и открытые окна Antigravity.", "Launch conditions changed. Check the connection and open Antigravity windows."))
        }
        let managed = ManagedClient(channel: channel, root: root)
        do { try channel.control.write(contentsOf: Data([3])) } catch {
            try? channel.control.close()
            throw LauncherError.message(tr("Не удалось передать команду запуска Antigravity.", "Could not send the command to start Antigravity."))
        }
        return managed
    }

    func reconcile() -> Bool {
        recovery.refresh()
        if process.isRunning { return true }
        // If the supervisor itself crashed, the launcher still owns these exact processes.
        if !recovery.members.isEmpty {
            recovery.terminate()
            recovery.refresh()
        }
        return !recovery.members.isEmpty
    }

    fileprivate static func read(_ handle: FileHandle, into bytes: UnsafeMutableRawBufferPointer, timeout: Int32) -> Bool {
        var pollFD = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var received = 0
        while received < bytes.count {
            guard poll(&pollFD, 1, timeout) > 0 else { return false }
            let n = Darwin.read(pollFD.fd, bytes.baseAddress!.advanced(by: received), bytes.count - received)
            guard n > 0 else { return false }
            received += n
        }
        return true
    }

    func setPaused(_ paused: Bool) -> Bool {
        var reply: UInt8 = 0
        do {
            try channel.control.write(contentsOf: Data([paused ? 1 : 2]))
            return withUnsafeMutableBytes(of: &reply) { Self.read(channel.replies, into: $0, timeout: 2000) } && reply == 1
        } catch {
            return false
        }
    }

    func finish() { try? channel.control.close() }

    // Keep the same PID across exec. If the supervisor dies before the launcher takes ownership, EOF cancels the launch.
    static func executeAfterRelease(arguments: [String], executable: () throws -> URL) -> Int32 {
        var go: UInt8 = 0
        guard withUnsafeMutableBytes(of: &go, { read(.standardInput, into: $0, timeout: 30_000) }), go == 3,
              let null = FileHandle(forReadingAtPath: "/dev/null"), dup2(null.fileDescriptor, STDIN_FILENO) != -1 else { return EXIT_FAILURE }
        guard let url = try? executable() else { return signatureFailure }
        var argv = ([url.path] + arguments).map { strdup($0) }
        defer { argv.forEach { free($0) } }
        guard argv.allSatisfy({ $0 != nil }) else { return EXIT_FAILURE }
        argv.append(nil)
        execv(url.path, &argv)
        return EXIT_FAILURE
    }

    // EOF also works if the launcher crashes or is forcibly quit. The IDE never inherits the control pipe.
    static func supervise(bootstrap: URL, arguments: [String]) -> Int32 {
        let output = FileHandle.standardOutput
        guard fcntl(output.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { return EXIT_FAILURE }
        let release = Pipe()
        let writer = release.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { return EXIT_FAILURE }
        let child = Process()
        child.executableURL = bootstrap
        child.arguments = [executeArgument] + arguments
        child.standardInput = release
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { return EXIT_FAILURE }
        var pid = child.processIdentifier
        guard var tree = ClientTree(pid: pid) else {
            if child.isRunning { child.terminate() }
            return EXIT_FAILURE
        }
        defer { tree.terminate() }
        do {
            try output.write(contentsOf: withUnsafeBytes(of: &pid) { Data($0) })
            var go: UInt8 = 0
            guard withUnsafeMutableBytes(of: &go, { read(.standardInput, into: $0, timeout: 15_000) }), go == 3 else { return EXIT_FAILURE }
            try writer.write(contentsOf: Data([go]))
            try writer.close()
            var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            while child.isRunning {
                tree.refresh()
                let result = poll(&input, 1, 500)
                if result < 0 && errno == EINTR { continue }
                if result < 0 { return EXIT_FAILURE }
                if result == 0 { continue }
                var command: UInt8 = 0
                guard Darwin.read(input.fd, &command, 1) == 1 else { return EXIT_SUCCESS }
                let ok: Bool
                switch command {
                case 1: ok = tree.pause()
                case 2: ok = tree.resume()
                default: return EXIT_FAILURE
                }
                try output.write(contentsOf: Data([ok ? 1 : 0]))
                if !ok { return EXIT_FAILURE }
            }
            return child.terminationStatus
        } catch {
            return EXIT_FAILURE
        }
    }
}

// The launcher owns the only writer. EOF stops the exact transport even on SIGKILL of the launcher.
// stdin carries a length-prefixed secret followed by control commands. stdout returns the child PID and acknowledgements.
final class ManagedTransport: Sendable {
    static let supervisorArgument = "--supervise-transport"
    let process: Process
    private let child: ChildID
    private let control: FileHandle
    private let replies: FileHandle
    var pid: pid_t { child.pid }
    var isAlive: Bool { process.isRunning && child.current != nil }

    private init(process: Process, child: ChildID, control: FileHandle, replies: FileHandle) {
        self.process = process
        self.child = child
        self.control = control
        self.replies = replies
    }

    static func start(arguments: [String], environment: [String: String], payload: Data, diagnostics: Pipe) throws -> ManagedTransport {
        let input = Pipe()
        let output = Pipe()
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        let failure = LauncherError.message(tr("Не удалось запустить транспорт. Проверь целостность приложения и настройки подключения.", "Could not start the transport. Check the app’s integrity and connection settings."))
        guard let executable = Bundle.main.executableURL, payload.count <= 8192,
              fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw failure }
        let supervisor = Process()
        supervisor.executableURL = executable
        supervisor.arguments = [supervisorArgument] + arguments
        supervisor.environment = environment
        supervisor.standardInput = input
        supervisor.standardOutput = output
        supervisor.standardError = diagnostics
        try supervisor.run()
        do {
            try writer.write(contentsOf: withUnsafeBytes(of: UInt16(payload.count)) { Data($0) } + payload)
            var pid: pid_t = 0
            guard withUnsafeMutableBytes(of: &pid, { ManagedClient.read(reader, into: $0, timeout: 10_000) }),
                  let info = ChildID.info(pid), info.pbi_ppid == UInt32(supervisor.processIdentifier) else { throw failure }
            return ManagedTransport(process: supervisor, child: ChildID(info), control: writer, replies: reader)
        } catch {
            try? writer.close()
            throw failure
        }
    }

    func removeConfiguration() throws {
        var reply: UInt8 = 0
        try control.write(contentsOf: Data([1]))
        guard withUnsafeMutableBytes(of: &reply, { ManagedClient.read(replies, into: $0, timeout: 1000) }), reply == 1 else {
            throw LauncherError.message(tr("Не удалось удалить временный файл настроек клиента.", "Could not remove the temporary client configuration."))
        }
    }

    @discardableResult
    func stop(port: UInt16? = nil) -> Bool {
        try? control.close()
        let deadline = ContinuousClock.now + .milliseconds(500)
        while child.current != nil && ContinuousClock.now < deadline { usleep(5_000) }
        if child.current != nil { _ = kill(pid, SIGKILL) }
        let limit = ContinuousClock.now + .milliseconds(250)
        while process.isRunning && ContinuousClock.now < limit { usleep(5_000) }
        return child.current == nil && !process.isRunning && process.terminationStatus != 125
            && (port.map(Self.portReleased) ?? true)
    }

    private static func portReleased(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var reuse: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout.size(ofValue: reuse))) == 0 else { return false }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        address.sin_port = port.bigEndian
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    deinit { try? control.close() }

    static func supervise(arguments: [String]) -> Int32 {
        let output = FileHandle.standardOutput
        var length: UInt16 = 0
        guard fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1) != -1,
              withUnsafeMutableBytes(of: &length, { ManagedClient.read(.standardInput, into: $0, timeout: 5000) }),
              length <= 8192 else { return EXIT_FAILURE }
        var payload = Data(count: Int(length))
        guard payload.withUnsafeMutableBytes({ ManagedClient.read(.standardInput, into: $0, timeout: 5000) }) else { return EXIT_FAILURE }

        let child = Process()
        child.standardError = FileHandle.standardError
        child.standardOutput = FileHandle.nullDevice
        child.standardInput = FileHandle.nullDevice
        var directory: URL?
        var status = EXIT_FAILURE
        do {
            if arguments.first == "ssh" {
                child.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                child.arguments = Array(arguments.dropFirst())
                if !payload.isEmpty {
                    guard payload.count <= 1023 else { return EXIT_FAILURE }
                    let password = Pipe()
                    try password.fileHandleForWriting.write(contentsOf: payload)
                    try password.fileHandleForWriting.close()
                    child.standardInput = password.fileHandleForReading
                }
            } else if let name = arguments.first, let kind = ManagedProxyKind(rawValue: name) {
                directory = try EmbeddedProxy.prepare(child, kind: kind, config: payload)
            } else { return EXIT_FAILURE }
            try child.run()
            status = try monitor(child, output: output, directory: &directory)
        } catch { status = EXIT_FAILURE }
        if let directory {
            do { try FileManager.default.removeItem(at: directory) } catch { return 125 }
        }
        return status
    }

    private static func monitor(_ child: Process, output: FileHandle, directory: inout URL?) throws -> Int32 {
        let pid = child.processIdentifier
        guard var tree = ClientTree(pid: pid) else {
            if child.isRunning { child.terminate() }
            return EXIT_FAILURE
        }
        defer {
            tree.terminate()
            child.waitUntilExit()
        }
        try output.write(contentsOf: withUnsafeBytes(of: pid) { Data($0) })
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        while child.isRunning {
            let result = poll(&input, 1, 100)
            if result < 0 && errno == EINTR { continue }
            if result < 0 { return EXIT_FAILURE }
            if result == 0 { continue }
            var command: UInt8 = 0
            guard Darwin.read(STDIN_FILENO, &command, 1) == 1 else { return EXIT_SUCCESS }
            guard command == 1, let folder = directory else { return EXIT_FAILURE }
            try FileManager.default.removeItem(at: folder)
            directory = nil
            try output.write(contentsOf: Data([1]))
        }
        return child.terminationStatus
    }
}
