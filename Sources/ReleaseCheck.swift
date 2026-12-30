import Foundation
import Observation

struct ReleaseDownload: Equatable {
    let version: String
    let url: URL

    private struct Release: Decodable {
        struct Asset: Decodable {
            let browser_download_url: String
            let state: String
        }
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    private static func parts(_ value: String) throws -> [Int] {
        let numbers = value.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map(String.init).joined(separator: ".") == value else { throw URLError(.cannotParseResponse) }
        return numbers
    }

    static func parse(_ data: Data, current: String) throws -> Self? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease, release.tag_name.hasPrefix("v") else {
            throw URLError(.cannotParseResponse)
        }
        let version = String(release.tag_name.dropFirst())
        guard try parts(current).lexicographicallyPrecedes(parts(version)) else { return nil }
        let expected = "https://github.com/Shosetsu01/sh-antigravity-proxy/releases/download/v\(version)/Antigravity-Proxy-\(version).dmg"
        guard let url = URL(string: expected),
              release.assets.contains(where: { $0.state == "uploaded" && $0.browser_download_url == expected })
        else { throw URLError(.fileDoesNotExist) }
        return Self(version: version, url: url)
    }
}

private final class NoReleaseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@Observable @MainActor
final class ReleaseCheck {
    var available: ReleaseDownload?
    private(set) var busy = false
    private(set) var status = ""

    func check() async {
        guard !busy, let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return }
        busy = true
        defer { busy = false }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 10
        let session = URLSession(configuration: config, delegate: NoReleaseRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let endpoint = URL(string: "https://api.github.com/repos/Shosetsu01/sh-antigravity-proxy/releases/latest")!
            let (bytes, response) = try await session.bytes(from: endpoint)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 524288 else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            available = try ReleaseDownload.parse(data, current: current)
            status = available == nil ? "Установлена актуальная версия" : "Обновление доступно"
        } catch {
            status = "Не удалось проверить обновления. Попробуй позже."
        }
    }
}
