import Foundation
import Synchronization
@testable import CormorantLiveFolders

/// Answers requests from a queue of canned replies, and keeps the requests.
final class FakeTransport: HTTPTransport {
    enum Reply {
        case response(status: Int, headers: [String: String], body: String)
        case failure(URLError.Code)
    }

    private let state: Mutex<(replies: [Reply], requests: [URLRequest])>

    init(_ replies: [Reply]) { state = Mutex((replies, [])) }

    var requests: [URLRequest] { state.withLock { $0.requests } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let reply: Reply = state.withLock {
            $0.requests.append(request)
            return $0.replies.isEmpty ? .failure(.badServerResponse) : $0.replies.removeFirst()
        }
        switch reply {
        case .response(let status, let headers, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/2", headerFields: headers)!
            return (Data(body.utf8), response)
        case .failure(let code):
            throw URLError(code)
        }
    }
}

extension FakeTransport.Reply {
    static func ok(_ body: String, headers: [String: String] = [:]) -> Self {
        .response(status: 200, headers: headers, body: body)
    }
}

extension URLRequest {
    /// The JSON body's fields.
    var jsonBody: [String: Any] {
        (httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
    }

    /// The form body's fields.
    var formBody: [String: String] {
        var components = URLComponents()
        components.percentEncodedQuery = httpBody.flatMap { String(data: $0, encoding: .utf8) }
        return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }
}
