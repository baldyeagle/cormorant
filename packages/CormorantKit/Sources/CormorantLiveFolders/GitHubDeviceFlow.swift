import Foundation

// MARK: - Signing in to GitHub
//
// GitHub's device flow, with no server and no secret: Cormorant ships only its GitHub App's public
// client ID. It asks GitHub for a code, the user enters it at github.com/login/device (on any device),
// and Cormorant polls until GitHub hands back a token. The app is registered with "Expire user
// authorization tokens" off, so the token lasts until it's revoked and there's no refresh to share
// between devices (a refresh token is spent on use, so two devices refreshing one would sign one out).

/// The code the user enters at GitHub, and what Cormorant polls with. Its description leaves out the
/// device code, which with the public client ID is enough to collect the token until the code expires.
public struct GitHubDeviceCode: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    /// What the user types, e.g. `WDJB-MJHT`.
    public var userCode: String
    /// Where they type it.
    public var verificationURL: URL
    var deviceCode: String
    /// How long to wait between polls; GitHub raises it when polled too fast.
    var interval: Duration
    public var expiresAt: Date

    public var description: String { "GitHubDeviceCode(\(userCode), expires \(expiresAt))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["userCode": userCode, "expiresAt": expiresAt]) }
}

/// A signed-in account's token, kept in the Keychain and nowhere else: not `Codable`, so it can't
/// end up in the state file or sync, and its descriptions never show it (logs, `dump`, previews).
public struct GitHubToken: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public var accessToken: String
    /// Nil for a token that lasts until revoked, as the app is set up to give. Set if GitHub gave one
    /// that expires anyway; it then has to be signed in again when it does.
    public var expiresAt: Date?

    public init(accessToken: String, expiresAt: Date? = nil) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
    }

    public var description: String { "GitHubToken(redacted\(expiresAt.map { ", expires \($0)" } ?? ""))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["expiresAt": expiresAt as Any]) }
}

/// Why signing in didn't finish.
public enum GitHubSignInError: Error, Hashable, Sendable {
    /// The code ran out before it was entered: start again.
    case expired
    /// The user said no at GitHub.
    case denied
    /// The GitHub App doesn't have device flow turned on (a setup mistake, not the user's).
    case deviceFlowDisabled
    case offline
    /// Anything else GitHub said, as it said it.
    case failed(String)
}

public struct GitHubDeviceFlow: Sendable {
    public static let codeURL = URL(string: "https://github.com/login/device/code")!
    public static let tokenURL = URL(string: "https://github.com/login/oauth/access_token")!
    /// Where the user enters the code: always this, whatever the answer names, so a forged answer
    /// can't send them to a look-alike page.
    public static let verificationURL = URL(string: "https://github.com/login/device")!

    public let clientID: String
    private let transport: any HTTPTransport
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(clientID: String, transport: any HTTPTransport = URLSessionTransport(),
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.clientID = clientID
        self.transport = transport
        self.sleep = sleep
    }

    /// Asks GitHub for a code to show the user.
    public func start(now: Date = .now) async throws -> GitHubDeviceCode {
        let reply = try await post(Self.codeURL, ["client_id": clientID])
        if let error = reply.error { throw Self.signInError(error, description: reply.errorDescription) }
        guard let deviceCode = reply.deviceCode, let userCode = reply.userCode else {
            throw GitHubSignInError.failed("GitHub sent no code")
        }
        return GitHubDeviceCode(
            userCode: userCode, verificationURL: Self.verificationURL, deviceCode: deviceCode,
            interval: .seconds(max(reply.interval ?? 5, 1)),
            expiresAt: now.addingTimeInterval(TimeInterval(reply.expiresIn ?? 900))
        )
    }

    /// Polls until the user has entered the code and said yes. Throws `GitHubSignInError`, or
    /// `CancellationError` when the task is cancelled (the user closed the sign-in).
    public func token(for code: GitHubDeviceCode, now: @Sendable () -> Date = { .now }) async throws -> GitHubToken {
        var interval = code.interval
        while true {
            try await sleep(interval)
            if now() >= code.expiresAt { throw GitHubSignInError.expired }
            let reply = try await post(Self.tokenURL, [
                "client_id": clientID,
                "device_code": code.deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ])
            if let token = reply.accessToken {
                return GitHubToken(accessToken: token,
                                   expiresAt: reply.expiresIn.map { now().addingTimeInterval(TimeInterval($0)) })
            }
            switch reply.error {
            case "authorization_pending":
                continue
            case "slow_down":
                // At least the spec's five seconds more; longer if GitHub says so.
                interval = max(interval + .seconds(5), .seconds(min(reply.interval ?? 0, 60)))
            case let error?:
                throw Self.signInError(error, description: reply.errorDescription)
            case nil:
                throw GitHubSignInError.failed("GitHub sent neither a token nor an error")
            }
        }
    }

    static func signInError(_ error: String, description: String?) -> GitHubSignInError {
        switch error {
        case "expired_token", "incorrect_device_code": .expired
        case "access_denied": .denied
        case "device_flow_disabled": .deviceFlowDisabled
        default: .failed(description ?? error)
        }
    }

    // MARK: HTTP

    private struct Reply: Decodable {
        var deviceCode: String?
        var userCode: String?
        var expiresIn: Int?
        var interval: Int?
        var accessToken: String?
        var error: String?
        var errorDescription: String?

        enum CodingKeys: String, CodingKey {
            case deviceCode = "device_code", userCode = "user_code"
            case expiresIn = "expires_in", interval, accessToken = "access_token", error
            case errorDescription = "error_description"
        }
    }

    private func post(_ url: URL, _ form: [String: String]) async throws -> Reply {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30
        var components = URLComponents()
        components.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = components.percentEncodedQuery?.data(using: .utf8)
        let (data, response) = try await send(request, with: transport, unreachable: GitHubSignInError.offline)
        // GitHub answers the device flow's errors with 200 and an `error` field; anything else is a
        // status of its own.
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.error != nil { return reply }
            throw GitHubSignInError.failed("HTTP \(status)")
        }
        do {
            return try JSONDecoder().decode(Reply.self, from: data)
        } catch {
            throw GitHubSignInError.failed("Unreadable reply from GitHub")
        }
    }
}

/// Cormorant's GitHub App (owned by baldyeagle, App ID 6013679): read-only Pull requests, Checks,
/// Commit statuses and Metadata; device flow on; user tokens that don't expire. Its client ID is
/// public: it's all the device flow needs, with no secret.
public enum GitHubApp {
    public static let clientID = "Iv23liK1iL45vn6WxiQ1"
    /// Where the user installs it on their accounts and organizations, or changes which repositories.
    public static let installURL = URL(string: "https://github.com/apps/cormorant-browser/installations/new")!
    /// Where the user revokes Cormorant's access.
    public static let authorizationsURL = URL(string: "https://github.com/settings/apps/authorizations")!
}
