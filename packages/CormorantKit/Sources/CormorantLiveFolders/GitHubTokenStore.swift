import Foundation
import Security
import Synchronization

/// Where the signed-in GitHub token is kept.
public protocol GitHubTokenStore: Sendable {
    func token() throws -> GitHubToken?
    /// Replaces any token there (signing in again).
    func save(_ token: GitHubToken) throws
    /// Removes the token, but only if it's still `token`: another device may have just signed in
    /// again, and its new token, arriving here through iCloud Keychain, isn't this one's to remove.
    /// Nil removes whatever is there (Sign Out).
    func delete(ifStill token: GitHubToken?) throws
}

public struct GitHubKeychainError: Error, LocalizedError, Equatable, Sendable {
    public let status: OSStatus
    public var errorDescription: String? {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return "The keychain couldn't be used: \(message)."
    }
}

/// The token in iCloud Keychain: one generic password marked synchronizable, so signing in on one
/// device signs in the others (end to end encrypted). Every query names it synchronizable, or the
/// Keychain wouldn't find it. Readable after the first unlock, so a refresh can run with the phone
/// locked.
public struct KeychainGitHubTokenStore: GitHubTokenStore {
    private let service: String
    private let account = "token"

    public init(service: String = "dev.baldyeagle.cormorant.github") {
        self.service = service
    }

    private var base: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrSynchronizable: true,
            // The iOS-style keychain on the Mac too: the only one iCloud Keychain syncs.
            kSecUseDataProtectionKeychain: true,
        ]
    }

    public func token() throws -> GitHubToken? {
        var query = base
        query[kSecMatchLimit] = kSecMatchLimitOne
        query[kSecReturnData] = true
        var data: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &data)
        guard status != errSecItemNotFound else { return nil }
        guard status == errSecSuccess else { throw GitHubKeychainError(status: status) }
        guard let data = data as? Data, let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return GitHubToken(accessToken: text)
    }

    public func save(_ token: GitHubToken) throws {
        let data = Data(token.accessToken.utf8)
        var item = base
        item[kSecAttrLabel] = "Cormorant GitHub"
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        item[kSecValueData] = data
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock]
            let updated = SecItemUpdate(base as CFDictionary, update as CFDictionary)
            guard updated == errSecSuccess else { throw GitHubKeychainError(status: updated) }
        } else if status != errSecSuccess {
            throw GitHubKeychainError(status: status)
        }
    }

    public func delete(ifStill token: GitHubToken?) throws {
        if let token, try self.token() != token { return }
        let status = SecItemDelete(base as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw GitHubKeychainError(status: status) }
    }
}

/// A token store in memory: tests, and a build that keeps nothing (UI tests).
public final class MemoryGitHubTokenStore: GitHubTokenStore {
    private let stored: Mutex<GitHubToken?>

    public init(_ token: GitHubToken? = nil) { stored = Mutex(token) }

    public func token() throws -> GitHubToken? { stored.withLock { $0 } }
    public func save(_ token: GitHubToken) throws { stored.withLock { $0 = token } }
    public func delete(ifStill token: GitHubToken?) throws {
        stored.withLock { if token == nil || $0 == token { $0 = nil } }
    }
}
