import Foundation

enum ReleaseChecks {
    static func run() throws {
        func parse(_ version: String, host: String = "github.com", draft: Bool = false,
                   preview: Bool = false, state: String = "uploaded") throws -> ReleaseDownload? {
            let url = "https://\(host)/Shosetsu01/sh-antigravity-proxy/releases/download/v\(version)/Antigravity-Proxy-\(version).dmg"
            let data = try JSONSerialization.data(withJSONObject: [
                "tag_name": "v" + version, "draft": draft, "prerelease": preview,
                "assets": [["browser_download_url": url, "state": state]]
            ])
            return try ReleaseDownload.parse(data, current: "1.10.0")
        }
        let next = try parse("1.11.0")
        let same = try parse("1.10.0")
        let older = try parse("1.9.9")
        precondition(next?.version == "1.11.0" && same == nil && older == nil)
        precondition((try? parse("2.0.0", host: "github.com.invalid")) == nil)
        precondition((try? parse("2.0.0", draft: true)) == nil)
        precondition((try? parse("2.0.0", preview: true)) == nil)
        precondition((try? parse("2.0.0", state: "starter")) == nil)
        for tag in ["2.0.0-beta", "2..0", "2.0.0/../", "2.0", "02.0.0", "2.-1.0"] {
            precondition((try? parse(tag)) == nil)
        }
    }
}
