import Foundation
import Get

/// Why a request failed when the reason is « the server is not there », as
/// opposed to a server that answered and said no (401, 403, 404, 500) or an
/// answer the app could not read. Only an outage is worth trying again without
/// being asked.
///
/// The ONE classification: the error message (`userFacingMessage`), the error
/// page's cloud and its automatic retry (`ServerErrorView`) all read it.
public enum ServerOutage: Sendable, Equatable {
    /// Nothing answered: no network, no route, a refused or silent host.
    case unreachable
    /// The proxy in front of the server answered for it: the server behind is
    /// stopped or still starting.
    case stopped

    public init?(_ error: any Error) {
        if case Get.APIError.unacceptableStatusCode(let code) = error {
            guard Self.stoppedStatusCodes.contains(code) else { return nil }
            self = .stopped
            return
        }
        let raw = error as NSError
        guard raw.domain == NSURLErrorDomain, Self.unreachableCodes.contains(raw.code) else { return nil }
        self = .unreachable
    }

    /// 502 / 503 / 504, plus what Cloudflare says for the same thing: 521 to
    /// 524 (origin down, unreachable or silent) and 530, its answer when the
    /// tunnel's own connector is away — a tunnel running on the server that
    /// sleeps. Jellyfin itself answers 503 while it starts.
    private static let stoppedStatusCodes: Set<Int> = [502, 503, 504, 521, 522, 523, 524, 530]

    private static let unreachableCodes: Set<Int> = [
        NSURLErrorNotConnectedToInternet,
        NSURLErrorNetworkConnectionLost,
        NSURLErrorCannotConnectToHost,
        NSURLErrorCannotFindHost,
        NSURLErrorTimedOut,
        NSURLErrorDNSLookupFailed
    ]
}
