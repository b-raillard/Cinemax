import SwiftUI

/// What Réglages says of the server in use: this device's own network first,
/// then the outage state (`ServerAbsence`). A page that shows it carries
/// `.watchesServer()`, or « En ligne » would stand until some request fails.
enum ServerPresence: Equatable {
    case online, away, offline

    init(isOnline: Bool, isAway: Bool) {
        self = !isOnline ? .offline : isAway ? .away : .online
    }

    var titleKey: String {
        switch self {
        case .online: "settings.state.online"
        case .away: "settings.state.away"
        case .offline: "server.offline"
        }
    }

    /// The dot: green for a server that is there, and for nothing else.
    var color: Color { self == .online ? CinemaColor.success : CinemaColor.onSurfaceVariant }
}

extension NetworkMonitor {
    var serverPresence: ServerPresence {
        ServerPresence(isOnline: isOnline, isAway: ServerAbsence.shared.isAway)
    }
}
