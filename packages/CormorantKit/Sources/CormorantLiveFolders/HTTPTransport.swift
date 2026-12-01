import Foundation

/// Sends a request and hands back what came back: `URLSessionTransport` in the apps, a fake in tests.
public protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

/// GitHub's requests go through a session of their own: no cookies, no cache, nothing kept on disk,
/// and no redirects followed (GitHub's API and sign-in endpoints never redirect, and a redirect would
/// carry a sign-in's form body to wherever it pointed). A redirect comes back as its 3xx response.
public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = URLSessionTransport.github) { self.session = session }

    public static let github: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

/// Runs a request, turning a transport failure into "couldn't reach GitHub" (no network, a captive
/// portal, a certificate that didn't check out: all worth retrying quietly later) and a cancelled one
/// into `CancellationError`.
func send(_ request: URLRequest, with transport: any HTTPTransport, unreachable: any Error) async throws
    -> (Data, URLResponse) {
    do {
        return try await transport.data(for: request)
    } catch let error as URLError {
        if error.code == .cancelled { throw CancellationError() }
        throw unreachable
    }
}

enum GitHubURL {
    /// Whether `url` is a github.com page over https: the only kind a live folder opens or shows.
    /// GitHub builds these URLs itself; this keeps a forged or corrupted answer (or cache) from
    /// handing over `javascript:`, another app's scheme, or a look-alike host.
    static func isGitHub(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host()?.lowercased() == "github.com"
    }
}

extension GitHubPullRequest {
    /// Whether the pull request's URL is safe to open (see `GitHubURL`). Checked again where a row is
    /// opened, since rows come back from a cache too.
    public var hasGitHubURL: Bool { GitHubURL.isGitHub(url) }
}
