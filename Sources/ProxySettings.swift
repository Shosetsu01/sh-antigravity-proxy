import Foundation
import Security

struct VPSProfile: Codable, Equatable, Sendable {
    let address: String
    let login: String
    let port: UInt16
}

struct SavedVPS: Codable {
    static let defaultsKey = "lastSuccessfulVPS"
    static let rememberPasswordKey = "rememberVPSPassword"

    let profile: VPSProfile
    let hasPassword: Bool

    static func read(from defaults: UserDefaults) -> Self? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func write(to defaults: UserDefaults) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.defaultsKey)
    }
}

// Keep the service and account stable across renames. Refresh the label only when saving.
private func storeSecret(_ data: Data, label: String, matching query: [String: Any]) -> OSStatus {
    let values: [String: Any] = [kSecValueData as String: data, kSecAttrLabel as String: label]
    let item = query.merging(values) { _, value in value }
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecDuplicateItem else { return status }
    return SecItemUpdate(query as CFDictionary, values as CFDictionary)
}

actor VPSKeychain {
    private let suffix: String
    init(scope: UUID? = nil) { suffix = scope.map { "." + $0.uuidString } ?? "" }

    private struct Entry: Codable {
        let profile: VPSProfile
        let password: String
    }

    private struct KeychainError: Error {
        let status: OSStatus
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.antigravity-proxy.launcher.vps",
            kSecAttrAccount as String: "last-vps-password" + suffix,
        ]
    }

    func password(for profile: VPSProfile) throws -> String? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = result as? Data else { return nil }
        let entry = try JSONDecoder().decode(Entry.self, from: data)
        guard entry.profile == profile, ProxyTransport.validSSHPassword(entry.password) else { return nil }
        return entry.password
    }

    func save(_ password: String, for profile: VPSProfile) throws {
        let data = try JSONEncoder().encode(Entry(profile: profile, password: password))
        let label = LauncherVersion.name + tr(" — пароль VPS", " — VPS password")
        let status = storeSecret(data, label: label, matching: query)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func deletePassword() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

protocol ManagedProxyStore: Actor {
    func profile(for kind: ManagedProxyKind) throws -> RemoteProxyProfile?
    func save(_ profile: RemoteProxyProfile) throws
    func delete(_ kind: ManagedProxyKind) throws
}

actor ManagedProxyKeychain: ManagedProxyStore {
    private let suffix: String
    init(scope: UUID? = nil) { suffix = scope.map { "." + $0.uuidString } ?? "" }

    private struct StorageError: Error {}

    private func query(for kind: ManagedProxyKind) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.antigravity-proxy.launcher.managed-proxy",
            kSecAttrAccount as String: kind.rawValue + suffix,
        ]
    }

    func profile(for kind: ManagedProxyKind) throws -> RemoteProxyProfile? {
        var attributes = query(for: kind)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw StorageError() }
        let profile = try JSONDecoder().decode(RemoteProxyProfile.self, from: data)
        guard profile.kind == kind else { throw StorageError() }
        return profile
    }

    func save(_ profile: RemoteProxyProfile) throws {
        let attributes = query(for: profile.kind)
        let data = try JSONEncoder().encode(profile)
        let label = LauncherVersion.name + " — " + profile.kind.title
        let status = storeSecret(data, label: label, matching: attributes)
        guard status == errSecSuccess else { throw StorageError() }
    }

    func delete(_ kind: ManagedProxyKind) throws {
        let status = SecItemDelete(query(for: kind) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError() }
    }
}

struct SSHDraft {
    var sshAddress = "" { didSet { if sshAddress != oldValue { password = "" } } }
    var sshLogin = "" { didSet { if sshLogin != oldValue { password = "" } } }
    var sshPort = "22" { didSet { if sshPort != oldValue { password = "" } } }
    var sshProfile = ""
    var sshKey: URL?
    var password = ""

    private var address: String { sshAddress.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var login: String { sshLogin.trimmingCharacters(in: .whitespacesAndNewlines) }
    var profile: String { sshProfile.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var remotePort: UInt16? { ProxyTransport.sshPort(sshPort.trimmingCharacters(in: .whitespacesAndNewlines)) }

    var passwordFormError: String? {
        if !address.isEmpty, !ProxyTransport.validSSHAddress(address) { return tr("В поле адреса нужен только IP или домен сервера.", "Enter only the server IP address or domain.") }
        if !login.isEmpty, !ProxyTransport.validSSHLogin(login) { return tr("В поле логина нужно только имя пользователя, например root.", "Enter only the username, such as root.") }
        if remotePort == nil { return tr("Порт SSH должен быть числом от 1 до 65535.", "The SSH port must be a number from 1 to 65535.") }
        return nil
    }

    var currentVPS: VPSProfile? {
        guard !address.isEmpty, !login.isEmpty, passwordFormError == nil, let remotePort else { return nil }
        return VPSProfile(address: address.lowercased(), login: login, port: remotePort)
    }
}

extension RemoteProxyProfile {
    var endpoint: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }
}
