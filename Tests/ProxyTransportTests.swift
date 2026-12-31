import Foundation

@main
struct ProxyTransportTests {
    static func main() async throws {
        let input = CommandLine.arguments.dropFirst()
        if input.first == ManagedTransport.supervisorArgument {
            exit(ManagedTransport.supervise(arguments: Array(input.dropFirst())))
        }
        if input.first == "transport-owner" { try TransportLifecycleChecks.owner() }
        // The SSH diagnostics below assert specific Russian text.
        if input.isEmpty {
            LanguageChecks.run()
            DiagnosticsChecks.run()
            try await SetupChecks.run()
            UserDefaults.standard.register(defaults: [AppLanguage.key: "ru"])

            try await TransportLifecycleChecks.run()
            try ReleaseChecks.run()
        }
        if input.first == "profile-keychain-checks" { try await ProfileKeychainChecks.run(); return }
        if input.first == "layout-checks" { try LauncherLayoutChecks.run(); return }
        if let action = input.first, try await RoutingProxyChecks.runAction(action) { return }
        if let action = input.first, try await SessionChecks.runAction(action) { return }
        if input.first == "socks", let value = input.last, let port = ProxyTransport.localPort(value) {
            exit(ProxyTransport.acceptsLocalSOCKS(port: port) ? 0 : 1)
        }
        if input.first == "owns", input.count == 3,
           let port = ProxyTransport.localPort(input[input.startIndex + 1]), let pid = Int32(input.last ?? "") {
            exit(ProxyTransport.sshOwnsPort(port, pid: pid) ? 0 : 1)
        }
        if input.first == "ssh-traffic", let value = input.last, let port = ProxyTransport.localPort(value) {
            let meter = SSHTrafficMeter(port: port)
            meter.consume(FileHandle.standardInput.readDataToEndOfFile())
            print(meter.confirmedConnections)
            return
        }
        if input.first == "client-arguments", input.count == 3,
           let port = ProxyTransport.localPort(input[input.startIndex + 1]),
           let text = input.last, let hosts = ProxyTransport.parseBypassHosts(text) {
            print(ProxyTransport.clientArguments(port: port, bypassHosts: hosts).joined(separator: "\n"))
            return
        }
        if input.first == "client-environment", input.count == 3,
           let port = ProxyTransport.localPort(input[input.startIndex + 1]), let hosts = ProxyTransport.parseBypassHosts(input.last!) {
            let env = ProxyTransport.clientEnvironment(port: port, inherited: [:], bypassHosts: hosts)
            print(String(decoding: try JSONEncoder().encode(env), as: UTF8.self))
            return
        }
        if input.first == "health", let port = input.last.flatMap(ProxyTransport.localPort) {
            exit(ProxyTransport.proxyIsReachable(port: port) ? 0 : 1)
        }

        precondition(ProxyTransport.validSSHHost("my-vps"))
        precondition(ProxyTransport.validSSHHost("tester@vps.example"))
        precondition(!ProxyTransport.validSSHHost("-oProxyCommand=cmd"))
        precondition(!ProxyTransport.validSSHHost("vps name"))
        precondition(!ProxyTransport.validSSHHost("vps\n"))
        precondition(ProxyTransport.validSSHAddress("203.0.113.10"))
        precondition(ProxyTransport.validSSHAddress("vps.example"))
        precondition(ProxyTransport.validSSHAddress("2001:db8::1"))
        precondition(!ProxyTransport.validSSHAddress("root@vps.example"))
        precondition(!ProxyTransport.validSSHAddress("https://vps.example"))
        precondition(!ProxyTransport.validSSHAddress("-oProxyCommand"))
        precondition(ProxyTransport.validSSHLogin("root"))
        precondition(ProxyTransport.validSSHLogin("debian-user"))
        precondition(!ProxyTransport.validSSHLogin("ssh root"))
        precondition(ProxyTransport.sshPort("") == 22)
        precondition(ProxyTransport.sshPort("2200") == 2200)
        precondition(ProxyTransport.sshPort("0") == nil)
        precondition(ProxyTransport.sshPort("65536") == nil)
        precondition(ProxyTransport.validSSHPassword(" Test password + символы "))
        precondition(!ProxyTransport.validSSHPassword(""))
        precondition(!ProxyTransport.validSSHPassword("two\nlines"))
        precondition(!ProxyTransport.validSSHPassword(String(repeating: "x", count: 1024)))
        precondition(ProxyTransport.localPort("1080") == 1080)
        precondition(ProxyTransport.localPort("1023") == nil)
        precondition(ProxyTransport.localPort("65536") == nil)
        precondition(ProxyTransport.localPort("localhost:1080") == nil)

        let fixtureSecret = Data(repeating: 1, count: 16).base64EncodedString()
        let shadowsocks = try RemoteProxyProfile.parse(
            "ss://2022-blake3-aes-128-gcm:\(fixtureSecret)@vps.example:28388", kind: .shadowsocks
        )
        precondition(shadowsocks.host == "vps.example" && shadowsocks.port == 28388 && shadowsocks.secret == fixtureSecret)
        precondition((try? RemoteProxyProfile.parse("ss://2022-blake3-aes-128-gcm:abc@vps.example:28388", kind: .shadowsocks)) == nil)
        let hysteria = try RemoteProxyProfile.parse("hy2://fixture@vps.example", kind: .hysteria)
        precondition(hysteria.port == 443 && hysteria.requireTrustedChain)
        precondition((try? RemoteProxyProfile.parse("hy2://fixture@vps.example/?insecure=1", kind: .hysteria)) == nil)
        precondition(VPSInstaller.result("AG_RESULT \(fixtureSecret) -", kind: .shadowsocks, host: "vps.example", port: 28388)?.secret == fixtureSecret)
        precondition(VPSInstaller.result("AG_RESULT \(fixtureSecret) -", kind: .hysteria, host: "vps.example", port: 24443) == nil)

        let key = URL(fileURLWithPath: "/tmp/key with space")
        let ssh = ProxyTransport.sshArguments(host: "my-vps", port: 1080, authentication: .key(key))
        precondition(ssh.contains("127.0.0.1:1080"))
        precondition(ssh.contains("LogLevel=DEBUG2"))
        precondition(ssh.contains("BatchMode=yes"))
        precondition(ssh.contains("StrictHostKeyChecking=yes"))
        precondition(ssh.contains("/tmp/key with space"))
        precondition(ssh.last == "my-vps")

        let passwordSSH = ProxyTransport.sshArguments(host: "tester@vps.example", port: 1080, authentication: .password(sshPort: 2200))
        precondition(passwordSSH.contains("-F") && passwordSSH.contains("/dev/null"))
        precondition(passwordSSH.contains("HostName=vps.example"))
        precondition(!ssh.contains("-F"))
        precondition(ProxyTransport.googleSignature.contains("com.google.antigravity"))
        precondition(ProxyTransport.validProbeHost("test.example"))
        for bad in ["localhost", "https://example.test", "a..b", "u@a.b", "127.0.0.1", "*.test", "a.b:80", "-a.b"] {
            precondition(!ProxyTransport.validProbeHost(bad))
        }
        precondition(ProxyTransport.healthResponseFailure(exitCode: 0, status: "204") == nil)
        for status in ["", "000", "200", "302", "403", "503"] {
            precondition(ProxyTransport.healthResponseFailure(exitCode: 0, status: status) != nil)
        }
        precondition(ProxyTransport.healthResponseFailure(exitCode: 28, status: "204") != nil)
        precondition(passwordSSH.contains("BatchMode=no"))
        precondition(passwordSSH.contains("StrictHostKeyChecking=ask"))
        precondition(passwordSSH.contains("PreferredAuthentications=password"))
        precondition(passwordSSH.contains("NumberOfPasswordPrompts=1"))
        precondition(passwordSSH.contains("StdinNull=no"))
        precondition(Array(passwordSSH.suffix(3)) == ["-p", "2200", "tester@vps.example"])
        precondition(passwordSSH.contains("127.0.0.1:1080"))
        precondition(!passwordSSH.contains("-i"))
        let automatic = ProxyTransport.sshArguments(host: "tester@vps.example", port: 1080,
                                                     authentication: .password(sshPort: 2200), automatic: true)
        precondition(automatic == passwordSSH.map { $0 == "StrictHostKeyChecking=ask" ? "StrictHostKeyChecking=yes" : $0 })
        precondition(ProxyTransport.sshArguments(host: "my-vps", port: 1080, authentication: .key(key), automatic: true) == ssh)
        checkFailures()

        let askpass = ProxyTransport.passwordSSHEnvironment(executable: key, inherited: ["SSH_ASKPASS_PROMPT": "none"])
        precondition(askpass["SSH_ASKPASS"] == key.path)
        precondition(askpass["SSH_ASKPASS_REQUIRE"] == "force")
        precondition(askpass[ProxyTransport.askpassMode] == "1")
        precondition(askpass["SSH_ASKPASS_PROMPT"] == nil)

        let fingerprint = "The authenticity of host 'vps.example (192.0.2.1)' can't be established.\nED25519 key fingerprint is SHA256:example.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? "
        precondition(ProxyTransport.SSHChallenge(fingerprint) == .hostFingerprint)
        precondition(ProxyTransport.SSHChallenge("tester@vps.example's password: ") == .password)
        precondition(ProxyTransport.SSHChallenge("Enter passphrase for key '/tmp/key': ") == nil)
        precondition(ProxyTransport.SSHChallenge("REMOTE HOST IDENTIFICATION HAS CHANGED!") == nil)

        let inherited = ["HTTPS_PROXY": "old", "NO_PROXY": "*", "UNCHANGED": "value"]
        let environment = ProxyTransport.clientEnvironment(port: 1080, inherited: inherited)
        precondition(environment["HTTPS_PROXY"] == "socks5h://127.0.0.1:1080")
        precondition(environment["https_proxy"] == environment["HTTPS_PROXY"])
        precondition(environment["NO_PROXY"] == "localhost,127.0.0.1,::1")
        precondition(environment["UNCHANGED"] == "value")
        precondition(inherited["HTTPS_PROXY"] == "old")

        let arguments = ProxyTransport.clientArguments(port: 1080)
        precondition(arguments.contains("--proxy-server=socks5://127.0.0.1:1080"))
        precondition(arguments.contains("--force-webrtc-ip-handling-policy=disable_non_proxied_udp"))
        precondition(!arguments.joined().lowercased().contains("direct://"))

        precondition(ProxyTransport.parseBypassHosts("") == [])
        precondition(ProxyTransport.parseBypassHosts("localhost,127.0.0.1,::1") == [])
        precondition(ProxyTransport.parseBypassHosts("https://dev.example.test:9999") == nil)
        precondition(ProxyTransport.parseBypassHosts("dev.example.test:9999") == nil)
        precondition(ProxyTransport.parseBypassHosts("*.corp") == ["*.corp"])
        for invalid in ["*", "*bad.test", "a.*.test", "*.127.0.0.1", "*..test", "*.bad..test", "*.test:443", "*.test/name", "*.example.test;*"] {
            precondition(ProxyTransport.parseBypassHosts(invalid) == nil)
        }
        precondition(ProxyTransport.parseBypassHosts("<-loopback>") == nil)
        for conflict in ["*.com", "googleapis.com", "*.googleapis.com", "AICODE.googleapis.com.", "accounts.google.com", "*.google.com"] {
            precondition(ProxyTransport.parseBypassHosts(conflict) == nil)
        }
        precondition(ProxyTransport.parseBypassHosts("mygoogleapis.com") == ["mygoogleapis.com"])
        let hosts = ["dev.example.test", "192.0.2.10", "2001:db8::10"]
        precondition(ProxyTransport.parseBypassHosts(" Dev.Example.test,\nlocalhost dev.example.test,192.0.2.10,2001:db8::10 ") == hosts)
        let withBypass = ProxyTransport.clientEnvironment(port: 1080, inherited: inherited, bypassHosts: hosts)
        let expected = "localhost,127.0.0.1,::1,dev.example.test,192.0.2.10,2001:db8::10"
        precondition(withBypass["NO_PROXY"] == expected && withBypass["no_proxy"] == expected)
        let bypassArguments = ProxyTransport.clientArguments(port: 1080, bypassHosts: hosts)
        precondition(bypassArguments.contains("--proxy-bypass-list=dev.example.test;192.0.2.10;[2001:db8::10]"))
        let zones = ProxyTransport.parseBypassHosts("*.Work.Example, .work.example, exact.example")!
        precondition(zones == ["*.work.example", "exact.example"])
        let zoneArgs = ProxyTransport.clientArguments(port: 1080, bypassHosts: zones)
        precondition(zoneArgs.contains("--proxy-bypass-list=work.example;*.work.example;exact.example"))
        let env = ProxyTransport.clientEnvironment(port: 1080, inherited: ["no_proxy": "*", "NO_PROXY": "*"], bypassHosts: zones)
        precondition(env["no_proxy"] == "localhost,127.0.0.1,::1,work.example,.work.example,exact.example")
        precondition(env["no_proxy"] == env["NO_PROXY"])

        let meter = SSHTrafficMeter(port: 1080)
        meter.consume(Data("""
        debug1: Connection to port 1080 forwarding to socks port 0 requested.
        debug1: channel 1: new dynamic-tcpip [dynamic-tcpip]
        debug2: channel 1: socks5 auth done
        debug1: channel 1: free: dynamic-tcpip, nchannels 2
        debug1: Connection to port 2080 forwarding to socks port 0 requested.
        debug1: channel 1: new dynamic-tcpip [dynamic-tcpip]
        debug2: channel 1: dynamic request: socks5 host fixture port 443 command 1
        debug2: channel 1: open confirm rwindow 0 rmax 32
        debug1: Connection to port 1080 forwarding to socks port 0 requested.
        debug1: channel 1: new dynamic-tcpip [dynamic-tcpip]
        debug2: channel 1: dynamic request: socks5 host fixture port 443 command 1
        debug2: channel 1: open failed: connect failed
        debug1: Connection to port 1080 forwarding to socks port 0 requested.
        debug1: channel 1: new dynamic-tcpip [dynamic-tcpip]
        debug2: channel 1: dynamic request: socks5 host fixture port 443 command 1
        debug2: channel 1: open conf
        """.utf8))
        precondition(meter.confirmedConnections == 0)
        meter.consume(Data("irm rwindow 2097152 rmax 32768\r\n".utf8))
        precondition(meter.confirmedConnections == 1)
        meter.consume(Data("""
        debug1: Connection to port 1080 forwarding to socks port 0 requested.
        debug1: channel 3: new dynamic-tcpip [dynamic-tcpip]
        debug2: channel 3: dynamic request: socks5 host \(ProxyTransport.healthHost) port 443 command 1
        debug2: channel 3: open confirm rwindow 0 rmax 32

        """.utf8))
        precondition(meter.confirmedConnections == 1)
        print("Transport configuration checks passed")
    }

    private static func checkFailures() {
        let cases: [(String, Bool, String)] = [
            ("private-user@secret.example: Permission denied (publickey,password).", true, "вход"),
            ("Received disconnect from secret.example port 22:2: Too many authentication failures", true, "вход"),
            ("@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @\r\nHost key verification failed.", true, "изменился"),
            ("No ED25519 host key is known for secret.example and you have requested strict checking.", true, "подтвержд"),
            ("Host key verification failed.", true, "ключ"),
            ("Warning: Identity file /private-user/private-key not accessible: No such file or directory.", true, "ключ"),
            ("Load key \"private-key\": invalid format", true, "ключ"),
            ("ssh: Could not resolve hostname secret.example: unknown host", false, "DNS"),
            ("ssh: connect to host secret.example port 22: Connection refused", false, "отклонил"),
            ("ssh: connect to host secret.example port 22: Operation timed out", false, "время"),
            ("Timeout, server secret.example not responding.", false, "время"),
            ("Connection reset by secret.example port 22", false, "сброшено"),
            ("Connection to secret.example closed by remote host.", false, "закрыл"),
            ("client_loop: send disconnect: Broken pipe", false, "оборвалось"),
            ("bind [127.0.0.1]:12345: Address already in use", false, "занят"),
            ("kex_exchange_identification: banner line 0: Exceeded MaxStartups\nConnection closed by secret.example", false, "лимит"),
        ]
        for (text, requiresUser, fragment) in cases {
            let meter = SSHTrafficMeter(port: 1080)
            let bytes = Data(("private-password\n" + text).utf8)
            meter.consume(bytes.prefix(bytes.count - 4))
            meter.consume(bytes.suffix(4))
            precondition(!meter.isFinished)
            meter.finish()
            meter.finish()
            precondition(meter.isFinished)
            guard let failure = meter.failure else { preconditionFailure("Missing SSH diagnosis") }
            precondition(failure.requiresUser == requiresUser && failure.message.contains(fragment))
            precondition(failure.localizedDescription == failure.message)
            precondition(!failure.message.contains("private-") && !failure.message.contains("secret.example"))
        }

        let meter = SSHTrafficMeter(port: 1080)
        meter.consume(Data("""
        Warning: Identity file /private-key not accessible: No such file or directory.
        Authenticated to secret.example using "publickey".
        channel 4: open failed: connect failed: Connection refused
        channel 5: open failed: administratively prohibited: open failed
        debug2: channel 6: dynamic request: socks5 host private-password port 443 command 1
        Unknown diagnostic

        """.utf8))
        precondition(meter.failure == nil)
        let health = """
        debug1: Connection to port 1080 forwarding to socks port 0 requested.
        debug1: channel 2: new dynamic-tcpip [dynamic-tcpip]
        debug2: channel 2: dynamic request: socks5 host \(ProxyTransport.healthHost) port 443 command 1

        """
        meter.consume(Data((health + "channel 2: open failed: administratively prohibited: open failed\n").utf8))
        precondition(meter.failure?.requiresUser == true && meter.failure?.message.contains("пересыл") == true)
        meter.consume(Data((health + "debug2: channel 2: open confirm rwindow 0 rmax 32\n").utf8))
        precondition(meter.failure == nil && meter.confirmedConnections == 0)
        meter.consume(Data("client_loop: send disconnect: Broken pipe".utf8))
        precondition(meter.failure == nil)
        meter.finish()
        precondition(meter.isFinished && meter.failure?.requiresUser == false)

        precondition(ProxyTransport.curlFailure(exitCode: 0) == nil)
        for (code, fragment): (Int32, String) in [(7, "SOCKS5"), (28, "время"), (35, "TLS"), (60, "сертификат"), (97, "SOCKS5"), (999, "999")] {
            precondition(ProxyTransport.curlFailure(exitCode: code)?.contains(fragment) == true)
        }
    }
}
