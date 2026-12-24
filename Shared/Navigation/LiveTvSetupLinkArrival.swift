import SwiftUI
import CinemaxKit

/// What the scan of the Apple TV's Live TV setup code comes to on an iPhone or
/// iPad (`DeepLinkRoute.liveTvSetup`). Pure.
///
/// Any app, page or printed code can emit the link, so it only NAVIGATES: it
/// never adds anything, never switches server without the user's own tap, and
/// an unknown server gets a sentence — whatever is on screen stays there.
enum LiveTvSetupLinkArrival {
    /// A registered server other than the active one, as far as a link cares.
    struct Server: Equatable, Sendable {
        /// `ServerEntry.id`.
        let id: String
        /// Jellyfin's own id, in any spelling.
        let serverID: String?
        let hasSession: Bool
        let lastUsedAt: Date

        init(id: String, serverID: String?, hasSession: Bool, lastUsedAt: Date) {
            self.id = id
            self.serverID = serverID
            self.hasSession = hasSession
            self.lastUsedAt = lastUsedAt
        }

        init(_ entry: ServerEntry) {
            self.init(id: entry.id, serverID: entry.serverID, hasSession: entry.hasUsableSession,
                      lastUsedAt: entry.lastUsedAt)
        }
    }

    struct Situation: Equatable, Sendable {
        /// The code's server (`DeepLinkRoute.canonicalServerId`).
        var linked: String
        var isSignedIn: Bool
        /// The active server's Jellyfin id; nil while nobody knows it.
        var active: String?
        /// Whether the signed-in account manages Live TV; nil = not read yet.
        var canManage: Bool?
        var others: [Server] = []
        /// The setup assistant is open here (iOS sheet).
        var isAssistantOpen = false
    }

    enum Decision: Equatable {
        /// Réglages → « TV en direct » → the sources, with the assistant asked for.
        case open
        /// Already there: a second scan leaves the assistant, and what was
        /// typed in it, alone.
        case stay
        /// The active server's id is missing: read it, never guess it.
        case learnActiveServer
        /// The account's rights are not read yet: read them, never guess them.
        case refreshAccount
        case notManager
        /// Another registered server: ask before switching (`ServerEntry.id`).
        case askToSwitch(to: String)
        /// Unknown server, one signed out of, or nobody signed in.
        case signInFirst
    }

    /// The ACTIVE server wins over any other entry of the same Jellyfin server
    /// (a LAN and a public one); among the others, the last one used with a
    /// session. An account without the right is told so — never moved to
    /// another account of that server.
    static func decision(_ situation: Situation) -> Decision {
        guard situation.isSignedIn else { return .signInFirst }
        guard let active = DeepLinkRoute.canonicalServerId(situation.active) else { return .learnActiveServer }
        if active == situation.linked {
            guard let canManage = situation.canManage else { return .refreshAccount }
            guard canManage else { return .notManager }
            return situation.isAssistantOpen ? .stay : .open
        }
        let known = situation.others.filter {
            $0.hasSession && DeepLinkRoute.canonicalServerId($0.serverID) == situation.linked
        }
        return known.max { $0.lastUsedAt < $1.lastUsedAt }.map { .askToSwitch(to: $0.id) } ?? .signInFirst
    }
}

/// Follows ONE scan to its end: decides, reads what is missing (each at most
/// once), then acts. It belongs to the session it started in — a sign-out, an
/// account or server change meanwhile ends it in silence — and it never waits
/// for later: a server that does not answer is said now, or the assistant
/// would open minutes after the scan.
@MainActor
struct LiveTvSetupLinkRun {
    let appState: AppState
    let settingsNav: SettingsNavCoordinator
    let toasts: ToastCenter
    let loc: LocalizationManager
    /// `refreshCurrentUser`, on the session's decided route.
    let refreshAccount: @MainActor () async -> Void
    /// « Passer sur … ? »
    let ask: @MainActor (ServerEntry) -> Void
    /// Closes what is over the tabs, then `LiveTvSettingsRoute.open`.
    let open: @MainActor () -> Void

    func run(_ serverId: String) async {
        let session = appState.activeAccountKey
        let url = appState.serverURL
        var learned: String?
        var hasLearned = false, hasRefreshed = false
        while true {
            switch LiveTvSetupLinkArrival.decision(situation(serverId, learned: learned)) {
            case .open: return open()
            case .stay: return
            case .notManager: return toasts.info(loc.localized("liveTvLink.notManager"), duration: 4)
            case .signInFirst: return toasts.info(loc.localized("liveTvLink.signInFirst"), duration: 4)
            case .askToSwitch(let id):
                guard let entry = appState.servers.first(where: { $0.id == id }) else { return }
                return ask(entry)
            case .learnActiveServer:
                guard !hasLearned else { return toasts.error(loc.localized("error.network")) }
                hasLearned = true
                learned = await appState.learnActiveServerID()
            case .refreshAccount:
                guard !hasRefreshed else { return toasts.error(loc.localized("error.network")) }
                hasRefreshed = true
                await refreshAccount()
            }
            guard !Task.isCancelled, appState.activeAccountKey == session, appState.serverURL == url else { return }
        }
    }

    private func situation(_ linked: String, learned: String?) -> LiveTvSetupLinkArrival.Situation {
        .init(linked: linked, isSignedIn: appState.isAuthenticated,
              active: appState.activeJellyfinServerID ?? learned,
              canManage: LiveTvStore.currentPolicy(appState).map { LiveTvSettingsVisibility.canManage($0) },
              others: appState.servers.filter { $0.id != appState.activeServerId }.map(LiveTvSetupLinkArrival.Server.init),
              isAssistantOpen: settingsNav.isLiveTvSetupSheetUp)
    }
}

/// The one place inbound links enter the app, and where a scanned setup code
/// is answered. At the ROOT rather than in `MainTabView`: the login, server
/// and onboarding screens answer too. One link of `AppNavigation.body`'s chain
/// (its type-checker RULE), in place of the bare `.onOpenURL`.
struct InboundLinkHost: ViewModifier {
    let appState: AppState
    let settingsNav: SettingsNavCoordinator
    let toasts: ToastCenter
    let loc: LocalizationManager
    let themeManager: ThemeManager
    /// The launch restored its session (or found none): a scan that STARTED
    /// the app is decided from then on, never on a half-read session.
    let isReady: Bool

    #if os(iOS)
    @State private var question = LiveTvSetupSwitchQuestion()
    /// The server asked for whose account carries a code (`SwitchDecision.locked`).
    @State private var locked: ServerEntry?

    /// A new scan restarts the run (the latest wins).
    private struct Trigger: Equatable {
        let scan: UUID?
        let isReady: Bool
    }

    func body(content: Content) -> some View {
        content
            .onOpenURL { appState.handleDeepLink($0) }
            .task(id: Trigger(scan: appState.pendingLiveTvSetupLink?.token, isReady: isReady)) {
                guard isReady, let link = appState.pendingLiveTvSetupLink else { return }
                question.withdraw()
                await LiveTvSetupLinkRun(
                    appState: appState, settingsNav: settingsNav, toasts: toasts, loc: loc,
                    refreshAccount: {
                        // LAN first: the launch decides the route before the
                        // session's first request.
                        await ServerRouteController.shared.awaitPendingProbe()
                        await appState.refreshCurrentUser()
                    },
                    ask: { entry in
                        question.present(name: entry.displayName, loc: loc) { switchServer(to: entry, for: link) }
                    },
                    open: openSetup
                ).run(link.serverId)
                // Spent, whatever came of it — unless a newer scan took its place.
                if appState.pendingLiveTvSetupLink == link { appState.pendingLiveTvSetupLink = nil }
            }
            .sheet(item: $locked) { entry in
                AccountUnlockSheet(
                    accountKey: ServerRegistry.accountKey(serverId: entry.id, userId: entry.userId ?? ""),
                    name: entry.username ?? entry.displayName
                ) {
                    guard let serverId = DeepLinkRoute.canonicalServerId(entry.serverID) else { return }
                    switchServer(to: entry, for: .init(serverId: serverId), unlocked: true)
                }
                .environment(themeManager)
                .environment(loc)
            }
    }

    /// Whatever is open over the tabs goes first, as for every inbound link:
    /// the sources cannot be shown under a sheet or a player.
    private func openSetup() {
        let session = appState.activeAccountKey
        PlayerPresentation.dismissPresentations { [appState, settingsNav] in
            guard appState.activeAccountKey == session else { return }
            LiveTvSettingsRoute.open(appState: appState, settingsNav: settingsNav)
        }
    }

    /// « Changer de serveur » tapped: the switch « Mes serveurs » makes, its
    /// code included. Then the scan is decided AGAIN, on the server now active,
    /// as a new run — after the update in which the account's change closed the
    /// Réglages pages (`accountDidChange`), or that would drop the request.
    private func switchServer(to entry: ServerEntry, for link: AppState.LiveTvSetupLink, unlocked: Bool = false) {
        PlayerPresentation.dismissPresentations {
            Task {
                let decision = await appState.switchTo(entry, unlocked: unlocked)
                ServerSwitchToast.show(decision, server: entry, toasts: toasts, loc: loc)
                switch decision {
                case .commit: appState.pendingLiveTvSetupLink = .init(serverId: link.serverId)
                case .locked where !unlocked: locked = entry
                case .locked, .offline, .unreachable, .needsLogin: break
                }
            }
        }
    }
    #else
    // The Apple TV shows the code; it has nothing to do with the link.
    func body(content: Content) -> some View {
        content.onOpenURL { appState.handleDeepLink($0) }
    }
    #endif
}

#if os(iOS)
/// « Passer sur … ? », over whatever is on screen: a UIKit alert from the top
/// controller, because a root SwiftUI alert cannot show over a sheet or the
/// player — and closing those first would let any link interrupt a film.
@MainActor
private final class LiveTvSetupSwitchQuestion {
    private weak var alert: UIAlertController?

    func present(name: String, loc: LocalizationManager, onSwitch: @escaping @MainActor () -> Void) {
        guard var top = PlayerPresentation.topMostViewController() else { return }
        // A sheet on its way out presents nothing: from what is under it.
        while top.isBeingDismissed, let under = top.presentingViewController { top = under }
        let alert = UIAlertController(title: loc.localized("liveTvLink.switch.title", name),
                                      message: loc.localized("liveTvLink.switch.message"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: loc.localized("action.cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: loc.localized("servers.switch.action"), style: .default) { _ in onSwitch() })
        top.present(alert, animated: true)
        self.alert = alert
    }

    /// Another scan: the question of the previous one goes.
    func withdraw() {
        alert?.dismiss(animated: false)
        alert = nil
    }
}
#endif
