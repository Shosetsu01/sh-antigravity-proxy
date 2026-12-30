import Foundation
import Sparkle

@MainActor
enum ReleaseChecks {
    static func run() throws {
        let driver = ReleaseCheck()
        var decision: SPUUserUpdateChoice?
        driver.showReady { decision = $0 }
        precondition(decision == .skip && driver.failed)
        driver.dismissUpdateInstallation()
        precondition(!driver.installing && !driver.busy && driver.available == nil)
        var acknowledged = false
        driver.showUpdaterError(URLError(.notConnectedToInternet)) { acknowledged = true }
        precondition(driver.failed && acknowledged && !driver.status.isEmpty && !driver.installing)
    }
}
