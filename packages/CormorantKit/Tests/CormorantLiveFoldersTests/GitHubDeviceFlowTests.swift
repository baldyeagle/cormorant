import Foundation
import Synchronization
import Testing
@testable import CormorantLiveFolders

/// The sleeps a flow asked for.
private final class Sleeps: Sendable {
    private let durations = Mutex<[Duration]>([])
    func append(_ duration: Duration) { durations.withLock { $0.append(duration) } }
    var all: [Duration] { durations.withLock { $0 } }
}

@Suite struct GitHubDeviceFlowTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// A flow whose sleeps return at once and are kept, and whose clock moves only with them.
    private func flow(_ replies: [FakeTransport.Reply]) -> (GitHubDeviceFlow, FakeTransport, Sleeps) {
        let transport = FakeTransport(replies)
        let sleeps = Sleeps()
        let flow = GitHubDeviceFlow(clientID: "Iv23liTEST", transport: transport) { sleeps.append($0) }
        return (flow, transport, sleeps)
    }

    private func clock(_ sleeps: Sleeps) -> @Sendable () -> Date {
        { [t0] in t0.addingTimeInterval(TimeInterval(sleeps.all.reduce(.zero, +).components.seconds)) }
    }

    private let codeReply = FakeTransport.Reply.ok(
        #"{"device_code":"dev123","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#)

    @Test func startAsksForACodeWithOnlyTheClientID() async throws {
        let (flow, transport, _) = flow([codeReply])
        let code = try await flow.start(now: t0)
        #expect(code.userCode == "WDJB-MJHT")
        #expect(code.verificationURL == URL(string: "https://github.com/login/device"))
        #expect(code.expiresAt == t0.addingTimeInterval(900))
        #expect(code.interval == .seconds(5))
        let request = try #require(transport.requests.first)
        #expect(request.url == GitHubDeviceFlow.codeURL)
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.formBody == ["client_id": "Iv23liTEST"])
    }

    @Test func pollsUntilTheUserSaysYesSlowingDownWhenAsked() async throws {
        let (flow, transport, sleeps) = flow([
            codeReply,
            .ok(#"{"error":"authorization_pending"}"#),
            .ok(#"{"error":"slow_down","interval":10}"#),
            .ok(#"{"error":"authorization_pending"}"#),
            .ok(#"{"access_token":"ghu_abc","token_type":"bearer","scope":""}"#),
        ])
        let code = try await flow.start(now: t0)
        let token = try await flow.token(for: code, now: clock(sleeps))
        #expect(token == GitHubToken(accessToken: "ghu_abc"))
        #expect(sleeps.all == [.seconds(5), .seconds(5), .seconds(10), .seconds(10)])
        let poll = transport.requests[1]
        #expect(poll.url == GitHubDeviceFlow.tokenURL)
        #expect(poll.formBody == ["client_id": "Iv23liTEST", "device_code": "dev123",
                                  "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
    }

    @Test func aTokenThatExpiresAnywayKeepsWhenItDoes() async throws {
        let (flow, _, sleeps) = flow([codeReply, .ok(#"{"access_token":"ghu_abc","expires_in":28800,"refresh_token":"ghr_x"}"#)])
        let code = try await flow.start(now: t0)
        let token = try await flow.token(for: code, now: clock(sleeps))
        #expect(token.expiresAt == t0.addingTimeInterval(5 + 28800))
    }

    @Test func gitHubsRefusalsBecomeTypedErrors() async throws {
        for (reply, expected) in [
            (#"{"error":"access_denied"}"#, GitHubSignInError.denied),
            (#"{"error":"expired_token"}"#, .expired),
            (#"{"error":"device_flow_disabled"}"#, .deviceFlowDisabled),
            (#"{"error":"incorrect_client_credentials","error_description":"The client_id is not valid."}"#, .failed("The client_id is not valid.")),
        ] {
            let (flow, _, sleeps) = flow([codeReply, .ok(reply)])
            let code = try await flow.start(now: t0)
            await #expect(throws: expected) { try await flow.token(for: code, now: clock(sleeps)) }
        }
    }

    @Test func givesUpOnceTheCodeHasRunOut() async throws {
        let (flow, transport, sleeps) = flow([
            .ok(#"{"device_code":"d","user_code":"U","verification_uri":"https://github.com/login/device","expires_in":12,"interval":5}"#),
            .ok(#"{"error":"authorization_pending"}"#),
            .ok(#"{"error":"authorization_pending"}"#),
        ])
        let code = try await flow.start(now: t0)
        await #expect(throws: GitHubSignInError.expired) { try await flow.token(for: code, now: clock(sleeps)) }
        #expect(transport.requests.count == 3, "polled at 5 s and 10 s, not after 15 s")
    }

    @Test func theCodeIsAlwaysEnteredOnGitHubsOwnPage() async throws {
        let (flow, _, _) = flow([.ok(#"{"device_code":"d","user_code":"U","verification_uri":"https://github-login.evil.example/device","expires_in":900,"interval":5}"#)])
        #expect(try await flow.start(now: t0).verificationURL == URL(string: "https://github.com/login/device"))
    }

    @Test func slowDownAlwaysSlowsDown() async throws {
        let (flow, _, sleeps) = flow([
            codeReply,
            .ok(#"{"error":"slow_down","interval":0}"#),
            .ok(#"{"error":"slow_down","interval":-3}"#),
            .ok(#"{"access_token":"ghu_abc"}"#),
        ])
        let code = try await flow.start(now: t0)
        _ = try await flow.token(for: code, now: clock(sleeps))
        #expect(sleeps.all == [.seconds(5), .seconds(10), .seconds(15)])
    }

    @Test func theTokenAndDeviceCodeNeverShowInDescriptions() async throws {
        let token = GitHubToken(accessToken: "ghu_secret123")
        for text in [String(describing: token), String(reflecting: token), "\(token)", { var out = ""; dump(token, to: &out); return out }()] {
            #expect(!text.contains("ghu_secret123"), "\(text)")
        }
        let (flow, _, _) = flow([codeReply])
        let code = try await flow.start(now: t0)
        for text in [String(describing: code), String(reflecting: code), { var out = ""; dump(code, to: &out); return out }()] {
            #expect(!text.contains("dev123"), "\(text)")
            #expect(text.contains("WDJB-MJHT"))
        }
    }

    @Test func noConnectionIsOffline() async {
        let (flow, _, _) = flow([.failure(.notConnectedToInternet)])
        await #expect(throws: GitHubSignInError.offline) { try await flow.start(now: t0) }
    }
}
