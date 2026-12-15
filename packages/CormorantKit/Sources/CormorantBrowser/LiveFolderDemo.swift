#if DEBUG
import CormorantCore
import CormorantLiveFolders
import Foundation

// MARK: - A pretend GitHub, for UI tests and screenshots (debug builds only)
//
// Answers GitHub's endpoints with the approved mockup's pull requests: one of each status (waiting on
// my review, a stack of two (checks running on one), changes requested with checks failed, a Dependabot one
// approved, a draft), signed in as octocat, installed on octocat and octo-org. Sign-in succeeds at once.
// A pull request looked up for a tab (`c0`, `c1`, …) has checks running, failed or passed by its
// number (`tabChecks`); `tabPullRequests` are real ones whose tabs show each.

public final class DemoGitHubTransport: HTTPTransport {
    public init() {}

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let body: String = switch url {
        case GitHubClient.endpoint: Self.graphQL(request)
        // #66 and #69 are the top two of a stack of three, built on main (the one under them merged,
        // so closed, still in the stack): the folder draws them as one group.
        case GitHubClient.stacksURL("octocat/cormorant"):
            #"[{"number":70,"open":true,"base":{"ref":"main"},"pull_requests":[{"number":65,"state":"closed","merged_at":"2026-12-01T09:00:00Z","head":{"ref":"lf/1-model"}},{"number":66,"state":"open","head":{"ref":"lf/2-search"}},{"number":69,"state":"open","head":{"ref":"lf/3-stacks"}}]}]"#
        case let url where url.path().hasSuffix("/stacks"): "[]"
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
                                    minutesAgo: Int) -> String {
        let updated = Date.now.addingTimeInterval(TimeInterval(-60 * minutesAgo)).formatted(.iso8601)
        return """
            {"__typename":"PullRequest","id":"PR_demo\(number)","number":\(number),"title":"\(title)",\
            "url":"https://github.com/\(repo)/pull/\(number)","isDraft":\(draft),"updatedAt":"\(updated)",\
            "reviewDecision":\(review.map { "\"\($0)\"" } ?? "null"),"headRefOid":"sha\(number)",\
            "repository":{"nameWithOwner":"\(repo)"},"author":{"__typename":"\(bot ? "Bot" : "User")","login":"\(author)"},\
            "statusCheckRollup":\(checks.map { "{\"state\":\"\($0)\"}" } ?? "null"),"reviews":{"nodes":[]}}
            """
    }

    static let mine = [
        pullRequest(66, "Live folders: GitHub search", repo: "octocat/cormorant", checks: "PENDING", minutesAgo: 9),
        pullRequest(69, "Live folders: stacks as one group", repo: "octocat/cormorant", checks: "SUCCESS", minutesAgo: 5),
        pullRequest(12, "Importer for Arc sidebar", repo: "octocat/cascade", review: "CHANGES_REQUESTED", checks: "FAILURE",
                    minutesAgo: 40),
        pullRequest(68, "Split view, first pass", repo: "octocat/cormorant", draft: true, checks: "SUCCESS", minutesAgo: 90),
    ]
    static let waitingOnMe = pullRequest(645, "Shall: fee tiers", repo: "octo-org/shall", author: "hubot", checks: "SUCCESS",
                                         minutesAgo: 3)
    static let dependabot = pullRequest(67, "Bump astro to 7.0.3", repo: "octocat/cormorant", author: "dependabot", bot: true,
                                        review: "APPROVED", checks: "SUCCESS", minutesAgo: 25)

    /// Real pull requests for tabs to open (their pages load from github.com), whose looked-up checks
    /// are running, failed and passed, in that order (`tabChecks`).
    public static let tabPullRequests = [
        URL(string: "https://github.com/swiftlang/swift/pull/94879")!,
        URL(string: "https://github.com/withastro/astro/pull/18914")!,
        URL(string: "https://github.com/WebKit/WebKit/pull/82887")!,
    ]

    /// A looked-up pull request's checks, by its number: running, failed or passed in turn.
    static func tabChecks(_ number: Int) -> String { ["SUCCESS", "PENDING", "FAILURE"][number % 3] }

    /// Each search by its query: who it's for decides what it holds.
    private static func graphQL(_ request: URLRequest) -> String {
        let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let allVariables = body["variables"] as? [String: Any] ?? [:]
        let variables = allVariables.compactMapValues { $0 as? String }.filter { $0.key.hasPrefix("q") }
        var aliases: [String] = []
        for (name, number) in allVariables.compactMapValues({ $0 as? Int }) where name.hasPrefix("p") {
            let index = name.dropFirst()
            aliases.append(#""c\#(index)":{"pullRequest":{"statusCheckRollup":{"state":"\#(tabChecks(number))"}}}"#)
        }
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

extension BrowserStore {
    /// Opens a background tab on each of the demo's real pull requests (`tabPullRequests`) not open
    /// yet, in the active Space: their favicons show the dot for running, failed and passed checks once
    /// the folder refreshes (`-liveFoldersDemoTabs`).
    public func openLiveFolderDemoTabs() {
        for url in DemoGitHubTransport.tabPullRequests where !state.tabs.contains(where: { $0.url == url }) {
            _ = openLink(url, inBackground: true, inSpace: state.activeSpaceID, from: nil, handoff: nil)
        }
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
