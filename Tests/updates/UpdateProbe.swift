import AppKit
import CryptoKit

@main @MainActor
enum UpdateProbe {
    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "make-test-key" {
            let key = Curve25519.Signing.PrivateKey()
            try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
            print(key.publicKey.rawRepresentation.base64EncodedString())
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let home = Bundle.main.bundleURL.deletingLastPathComponent()
        let result = home.appendingPathComponent("result")
        func finish(_ message: String) {
            do { try message.write(to: result, atomically: true, encoding: .utf8) }
            catch { fatalError(error.localizedDescription) }
            app.terminate(nil)
        }
        let driver = ReleaseCheck()
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        Task { @MainActor in
            if build == "2" {
                finish("restarted \(getpid())")
                return
            }
            driver.check()
            for _ in 0..<900 {
                try? await Task.sleep(for: .milliseconds(100))
                if driver.failed {
                    finish(driver.status)
                    return
                }
                if driver.available != nil {
                    driver.install { true }
                    precondition(!driver.installing && driver.available != nil)
                    driver.install { false }
                    precondition(driver.installing)
                } else if !driver.busy {
                    finish("idle " + driver.status)
                    return
                }
            }
            finish("timeout " + driver.status)
        }
        app.run()
    }
}
