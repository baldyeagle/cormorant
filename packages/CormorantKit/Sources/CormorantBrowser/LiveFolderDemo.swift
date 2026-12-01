#if DEBUG
import CormorantCore
import CormorantLiveFolders
import Foundation

// MARK: - A pretend GitHub, for UI tests and screenshots (debug builds only)
//
// Answers GitHub's endpoints with the approved mockup's pull requests: one of each status (waiting on
// my review, stacked with checks running, changes requested with checks failed, a Dependabot one
// approved, a draft), signed in as octocat, installed on octocat and octo-org. Sign-in succeeds at once.

public final class DemoGitHubTransport: HTTPTransport {
    public init() {}

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let body: String = switch url {
        case GitHubClient.endpoint: Self.graphQL(request)
        case GitHubClient.userURL: #"{"login":"octocat"}"#
        case GitHubClient.installationsURL:
            #"{"installations":[{"account":{"login":"octocat","type":"User"}},{"account":{"login":"octo-org","type":"Organization"}}]}"#
        case GitHubDeviceFlow.codeURL:
            #"{"device_code":"demo","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":1}"#
        default: #"{"access_token":"ghu_demo"}"#
        }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [:])!)
    }

    private static func pullRequest(_ number: Int, _ title: String, repo: String, author: String = "octocat",
                                    bot: Bool = false, draft: Bool = false, review: String? = nil, checks: String?,
                                    stack: (Int, Int)? = nil, minutesAgo: Int) -> String {
        let updated = Date.now.addingTimeInterval(TimeInterval(-60 * minutesAgo)).formatted(.iso8601)
        let stackJSON = stack.map { #""stack":{"size":\#($0.1)},"stackEntry":{"position":\#($0.0)}"# }
            ?? #""stack":null,"stackEntry":null"#
        return """
            {"__typename":"PullRequest","id":"PR_demo\(number)","number":\(number),"title":"\(title)",\
            "url":"https://github.com/\(repo)/pull/\(number)","isDraft":\(draft),"updatedAt":"\(updated)",\
            "reviewDecision":\(review.map { "\"\($0)\"" } ?? "null"),"headRefOid":"sha\(number)",\
            "repository":{"nameWithOwner":"\(repo)"},"author":{"__typename":"\(bot ? "Bot" : "User")","login":"\(author)"},\
            "statusCheckRollup":\(checks.map { "{\"state\":\"\($0)\"}" } ?? "null"),\(stackJSON),"reviews":{"nodes":[]}}
            """
    }

    static let mine = [
        pullRequest(66, "Live folders: GitHub search", repo: "octocat/cormorant", checks: "PENDING", stack: (2, 3), minutesAgo: 9),
        pullRequest(12, "Importer for Arc sidebar", repo: "octocat/cascade", review: "CHANGES_REQUESTED", checks: "FAILURE",
                    minutesAgo: 40),
        pullRequest(68, "Split view, first pass", repo: "octocat/cormorant", draft: true, checks: "SUCCESS", minutesAgo: 90),
    ]
    static let waitingOnMe = pullRequest(645, "Shall: fee tiers", repo: "octo-org/shall", author: "hubot", checks: "SUCCESS",
                                         minutesAgo: 3)
    static let dependabot = pullRequest(67, "Bump astro to 7.0.3", repo: "octocat/cormorant", author: "dependabot", bot: true,
                                        review: "APPROVED", checks: "SUCCESS", minutesAgo: 25)

    /// Each search by its query: who it's for decides what it holds.
    private static func graphQL(_ request: URLRequest) -> String {
        let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let variables = body["variables"] as? [String: String] ?? [:]
        var aliases: [String] = []
        for (name, query) in variables.sorted(by: { $0.key < $1.key }) {
            let nodes: [String] =
                if query.contains("author:@me") { mine }
                else if query.contains("user-review-requested:@me") { [waitingOnMe] }
                else if query.contains("user:octocat") || query.contains("repo:") { mine + [dependabot] }
                else if query.contains("org:octo-org") { [waitingOnMe] }
                else { [] }
            let index = name.dropFirst()
            aliases.append(#""s\#(index)":{"issueCount":\#(nodes.count),"nodes":[\#(nodes.joined(separator: ","))]}"#)
        }
        let reset = Date.now.addingTimeInterval(3600).formatted(.iso8601)
        return #"{"data":{"viewer":{"login":"octocat"},"rateLimit":{"remaining":4990,"resetAt":"\#(reset)"},\#(aliases.joined(separator: ","))}}"#
    }
}

extension LiveFolders {
    /// Live folders against the pretend GitHub, signed in (`signedIn`) or not, with nothing kept on
    /// disk or in the Keychain.
    public static func demo(store: BrowserStore, policy: LiveFolderRefreshPolicy, signedIn: Bool = true) -> LiveFolders {
        LiveFolders(store: store, tokens: MemoryGitHubTokenStore(signedIn ? GitHubToken(accessToken: "ghu_demo") : nil),
                    transport: DemoGitHubTransport(), cacheURL: nil, policy: policy)
    }
}
#endif
