import Foundation
import Get
import JellyfinAPI

/// Tells the client that owns it how each request of its `JellyfinClient`
/// ended — answered, or nobody there. The one place that sees them all: a
/// refused connection and a 502 included, which reach `Get` by two paths.
///
/// `/System/Info/Public` is left out when it answers: Jellyfin serves that
/// route alone while it starts, and 503 everywhere else.
final class RequestOutcomeDelegate: APIClientDelegate, @unchecked Sendable {
    private weak var owner: JellyfinAPIClient?
    /// Set once, right after the client is built and before it is used.
    weak var client: JellyfinClient?

    init(owner: JellyfinAPIClient) {
        self.owner = owner
    }

    /// `Get`'s own rule (2xx or an error), which a delegate replaces.
    func client(
        _ client: APIClient, validateResponse response: HTTPURLResponse, data: Data, task: URLSessionTask
    ) throws {
        guard (200..<300).contains(response.statusCode) else {
            let error = APIError.unacceptableStatusCode(response.statusCode)
            owner?.noteOutcome(error, of: self.client)
            throw error
        }
        guard response.url?.path.hasSuffix("/System/Info/Public") != true else { return }
        owner?.noteOutcome(nil, of: self.client)
    }

    /// Only told of the requests that got no response at all.
    func client(
        _ client: APIClient, shouldRetry task: URLSessionTask, error: any Error, attempts: Int
    ) async throws -> Bool {
        owner?.noteOutcome(error, of: self.client)
        return false
    }
}
