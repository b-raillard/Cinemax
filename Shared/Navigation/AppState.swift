import SwiftUI
import CinemaxKit
import Nuke
import OSLog
import JellyfinAPI

private let logger = Logger(subsystem: "com.cinemax", category: "Servers")

@MainActor @Observable
final class AppState {
    /// Placeholder used before a real server is configured. `URL(string:)` is Optional
    /// so a force unwrap here would crash on a malformed literal — a static URL built
    /// from components is infallible and keeps the rest of the code crash-free.
    static let placeholderServerURL: URL = {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "localhost"
        return components.url ?? URL(fileURLWithPath: "/")
    }()

    var isAuthenticated = false
    var hasServer = false
    /// The server this client talks to. A plain stored property: `imageBuilder`
    /// below is DERIVED from it on read instead of being rewritten by a
    /// `didSet`, which the `@Observable` RULE forbids (audit 2026-09-22, Q8).
    var serverURL: URL?
    var serverInfo: ServerInfo?
    var currentUserId: String?
    var accessToken: String?

    /// Full `UserDto` for the signed-in user. Hydrated by `refreshCurrentUser()`
    /// after session restore / login / user switch. Screens that need the
    /// policy or primary image tag read from here rather than re-fetching.
    var currentUser: UserDto?

    /// Cached admin flag — single source of truth for gating admin surfaces
    /// (Settings categories, "Edit metadata" button on MediaDetail). Always
    /// kept in sync with `currentUser?.policy?.isAdministrator`. Derived so
    /// that non-admins never *see* admin UI in the first place; the server
    /// still enforces authorization on every endpoint.
    private(set) var isAdministrator: Bool = false

    /// Re-entrancy guard for the confirm-before-logout cycle. MainActor-confined
    /// (no lock needed) — every trigger hops to MainActor before reading it, so
    /// concurrent 401s / a foreground revalidation collapse into one probe.
    private var sessionRevalidationInFlight = false

    /// Reachability probe injected from the view layer (`NetworkMonitor.isOnline`).
    /// Wired once in `AppNavigation.task`. Defaults to `true` so unit tests that
    /// don't set it still exercise the validate path. Never log out while this
    /// reports offline — turning the box off/on must not disconnect the user.
    var isOnlineProvider: @MainActor () -> Bool = { true }
    /// Validates a token against a server WITHOUT repointing the shared client
    /// (`ServerSessionValidator`). A seam like `isOnlineProvider`: the switch
    /// tests route it to their mock client's `validateSession()`.
    var sessionValidator: @MainActor (URL, String) async -> SessionValidity = { url, token in
        await ServerSessionValidator.validate(
            url: url, accessToken: token, deviceId: KeychainService.getOrCreateDeviceID()
        )
    }
    /// Schedules the decision of the active server's route (LAN first) for
    /// the restored session. Called SYNCHRONOUSLY by `restoreSession`, before
    /// it returns, so the evaluation is already recorded when the UI's first
    /// loads ask `ServerRouteController.awaitPendingProbe()`; its task is
    /// awaited first inside the background task, never on the awaited path.
    /// Wired by `AppNavigation` to `ServerRouteController.scheduleLaunchEvaluation()`.
    var prepareRoute: @MainActor () -> Task<Void, Never>? = { nil }
    /// Called right after every `apiClient.reconnect` of `applyActiveServer`
    /// (server AND same-server account switches): the rebuilt client dials
    /// the identity, the route owner re-evaluates. Wired by `AppNavigation`.
    var onClientRepointed: @MainActor () -> Void = {}
    /// The URL to dial for a registered entry (its LAN address when it
    /// answers as that server). Wired by `AppNavigation` to
    /// `ServerRouteController.dialURL(for:)`.
    var routeURL: @MainActor (ServerEntry) async -> URL = { $0.url }
    /// Called when `setLocalAddress` saved or removed the ACTIVE server's LAN
    /// address: the route owner re-evaluates. Wired by `AppNavigation` to
    /// `ServerRouteController.evaluate(.addressChanged)`.
    var onLocalAddressChanged: @MainActor () -> Void = {}
    /// Called by `logout` once the session is gone (both reasons): the route
    /// owner drops its published route. Wired by `ServerRouteController.attach`.
    @ObservationIgnored var onSessionEnded: @MainActor () -> Void = {}
    /// The save probe of `setLocalAddress`: its own token-less session, never
    /// the shared client. A seam for the tests.
    var localProbe: @Sendable (URL, TimeInterval) async -> LocalProbeOutcome = { url, timeout in
        await LocalRouteProbe.probe(url, timeout: timeout)
    }
    /// Learns a missing `serverID` from the public URL (`/System/Info/Public`).
    var publicPing: @Sendable (URL) async -> PingResult = { await ServerReachability.ping(url: $0) }
    /// Whether iOS's local-network permission refused a failed save probe.
    var localNetworkDenied: @Sendable (URL) async -> Bool = { await LocalNetworkPermission.isDenied($0) }
    /// The LAN certificate's standing after a failed save probe (pending
    /// approval, pinned, or unknown) — read from `ServerTrustDelegate`.
    var localCertificateState: @MainActor (URL) -> LocalCertificateState = { AppState.certificateState(ofLocalURL: $0) }
    /// Revokes ONE token server-side (`ServerSessionRevoker`, `POST /Sessions/Logout`).
    /// A seam so the multi-account tests can see which tokens were revoked.
    var sessionRevoker: @Sendable (URL, String) async -> Void = { url, token in
        await ServerSessionRevoker.revoke(url: url, accessToken: token, deviceId: KeychainService.getOrCreateDeviceID())
    }
    /// Whether several accounts may be REMEMBERED per server (a Pro feature,
    /// `ProFeatureGate`). Wired by `AppNavigation` from the entitlement stores;
    /// `false` = free behaviour: signing in as someone else replaces the account.
    var multiAccountProvider: @MainActor () -> Bool = { false }
    /// Where the per-account settings live (`AccountSettingsStore`) and the age
    /// cap is read from. `.standard` in the app; tests inject an isolated suite.
    var settingsDefaults: UserDefaults = .standard
    /// Whether an account (`accountKey`) carries a code (`AccountLockStore`).
    /// Wired by `AppNavigation`; the switch refuses such an account unless the
    /// caller has just verified the code — the check lives HERE, not only in
    /// the switcher's UI, so no other path can open a protected profile.
    var accountLockProvider: @MainActor (String) -> Bool = { _ in false }
    /// Whether the parental code is enrolled (`ParentalLockController.isEnabled`).
    /// With it, opening an account LESS restricted than the current one needs a
    /// code (that account's, or the parental one): the age cap follows the
    /// account, so without this a child could lift it by picking a parent's
    /// profile. Wired by `AppNavigation`.
    var parentalLockProvider: @MainActor () -> Bool = { false }
    /// Called with an account's key when it leaves this device for good (sign-
    /// out, removal, replacement in free mode, its server removed), so what
    /// lives outside `AppState` — its code in `AccountLockStore` — goes with it.
    /// Wired by `AppNavigation`.
    var onAccountForgotten: @MainActor (String) -> Void = { _ in }
    /// Called with a server's id (`ServerEntry.id`) when it is removed, AFTER
    /// `onAccountForgotten` for each of its accounts — what is keyed by server
    /// outside `AppState` (the Seerr device key) goes with it. Wired by
    /// `AppNavigation`.
    var onServerForgotten: @MainActor (String) -> Void = { _ in }
    /// Called at the end of EVERY `refreshCurrentUser` — the signed-out early
    /// return included — i.e. after sign-in, switch, restore, foreground and
    /// `UserUpdated`: the Seerr session re-reads the account's configuration
    /// and policy there. Wired by `AppNavigation`.
    var onCurrentUserRefreshed: @MainActor () -> Void = {}
    /// Called when the ACTIVE account's age cap changes (`setAgeCap`): lifting
    /// it must bring back what it hid with no other step — the Seerr session
    /// re-reads its identity there. Wired by `AppNavigation`.
    var onAgeCapChanged: @MainActor () -> Void = {}

    /// Accounts whose token a switch found revoked (`accountKey`). They stay in
    /// the list, marked « Session expirée », until reconnected or removed.
    private(set) var expiredAccountIds: Set<String> = []

    // MARK: - Multi-server state
    //
    // Plain stored properties with NO `didSet` (see the `@Observable` RULE):
    // every mutation goes through one of the methods in the "Multi-server"
    // section below, which mutate *and* persist.

    /// Every registered server, Keychain-backed. Hydrated by `restoreSession`.
    private(set) var servers: [ServerEntry] = []
    /// Id of the entry currently mirrored into the legacy Keychain items.
    private(set) var activeServerId: String?
    /// Snapshot of the entry to fall back to when an add / re-login flow is
    /// abandoned (the user backs out of `ServerSetupScreen` / `LoginScreen`).
    private(set) var pendingRollbackServer: ServerEntry?
    /// `true` while the pre-auth flow is being reused to ADD a server rather
    /// than to configure the first one — drives the cancel affordance.
    var isAddingServer = false

    /// Bumped synchronously by every server-transition entry point. A transition
    /// that awaits the network re-checks it before writing, so a slow one can
    /// never overwrite the state a newer one already committed — same pattern as
    /// `NowPlayingInfoController.generation`. Readable outside: the route
    /// owner drops a decision taken across a transition.
    private(set) var serverTransitionGeneration = 0

    /// Sign-ins in flight through the SHARED client (`beginSignIn` /
    /// `endSignIn`, `withSignInHold`). While one is, the route owner applies
    /// nothing: `setDialURL` rebuilds the client and the sign-in would fail
    /// with `CancellationError` (or the credentials leave on the old route).
    @ObservationIgnored private(set) var signInsInFlight = 0
    /// Called when the last sign-in hold is released — the route owner runs
    /// ONE evaluation then (which also routes a session that sign-in has just
    /// established). Wired by `ServerRouteController.attach`.
    @ObservationIgnored var onSignInHoldReleased: @MainActor () -> Void = {}

    let apiClient: any APIClientProtocol
    let keychain: any SecureStorageProtocol

    init(
        apiClient: any APIClientProtocol = JellyfinAPIClient(),
        keychain: any SecureStorageProtocol = KeychainService()
    ) {
        self.apiClient = apiClient
        self.keychain = keychain

        // Wire lazy session-expiry recovery. The callback is `@Sendable` and
        // called from whatever actor the failing API call ran on, so it can
        // NOT capture `self` (a `@MainActor`-isolated reference). Bridge
        // through `NotificationCenter` — `AppNavigation` listens on MainActor
        // and runs `logout()` + the toast.
        apiClient.setOnUnauthorized {
            NotificationCenter.default.post(name: .cinemaxSessionExpired, object: nil)
        }
    }

    var isSignInInFlight: Bool { signInsInFlight > 0 }

    /// Marks a sign-in through the shared client as in flight; pair with
    /// `endSignIn()` on every exit.
    func beginSignIn() { signInsInFlight += 1 }

    func endSignIn() {
        guard signInsInFlight > 0 else { return }
        signInsInFlight -= 1
        if signInsInFlight == 0 { onSignInHoldReleased() }
    }

    /// `body` with the sign-in hold set, released on every exit.
    func withSignInHold<T>(_ body: () async throws -> T) async rethrows -> T {
        beginSignIn()
        defer { endSignIn() }
        return try await body()
    }

    /// Image URLs for the current server. Derived from `serverURL` — reading it
    /// reads `serverURL`, so observation follows the server exactly as the old
    /// `didSet` did — and cached per URL, so it is still rebuilt only when the
    /// server changes, not on every card that asks for a poster.
    var imageBuilder: ImageURLBuilder {
        let url = serverURL ?? Self.placeholderServerURL
        if let cached = imageBuilderCache, cached.url == url { return cached.builder }
        let builder = ImageURLBuilder(serverURL: url)
        imageBuilderCache = (url, builder)
        return builder
    }
    @ObservationIgnored private var imageBuilderCache: (url: URL, builder: ImageURLBuilder)?

    /// Hydrates auth state from the keychain. Network probes (server info,
    /// admin flag) are dispatched in the background so the UI doesn't wait
    /// on them — important when the user launches the app offline, where
    /// each probe would otherwise eat a request timeout before the launch
    /// screen disappears.
    func restoreSession() async {
        // Multi-server: seed the registry from the legacy single-server items
        // (idempotent, non-destructive) and hydrate the observable copy. Both
        // run BEFORE the guard below so a signed-out install still exposes its
        // registered servers. Everything after this point is byte-identical to
        // the single-server behavior — it still reads only the legacy trio, so
        // an offline cold launch stays non-blocking and a failed migration
        // cannot log anyone out.
        // First of all: take the app-private items out of the group the
        // extensions can read (one-shot, a move — nothing is deleted).
        keychain.migrateToPrivateAccessGroupIfNeeded()
        // The one place the S1 move can be checked on a signed device: this
        // line reaches the diagnostics export (« private » expected).
        if let real = keychain as? KeychainService {
            logger.notice("Keychain ▸ access_token in \(real.accessGroupPlacement(ofAccount: "access_token").rawValue, privacy: .public) group")
        }
        keychain.migrateToMultiServerIfNeeded()
        loadServersFromKeychain()

        guard let serverURL = keychain.getServerURL(),
              let session = keychain.getUserSession() else {
            return
        }

        self.serverURL = serverURL   // imageBuilder follows (derived)
        self.hasServer = true
        self.accessToken = session.accessToken
        self.currentUserId = session.userID
        // The ACTIVE account's look and cap live in the global keys; its
        // snapshot is only written when it is left, so it is stale by now.
        // Refresh it before the root's account observer reads it back
        // (`AppNavigation.accountDidChange`), or the launch re-applied the look
        // of the last switch over what the user chose since — light mode
        // picked, app closed, reopened in dark (owner, 2026-11-21).
        saveLeavingAccountSettings()
        self.isAuthenticated = true

        // The items just read back successfully, so it's safe to upgrade them
        // to the cold-boot-readable accessibility class (idempotent, one-shot).
        keychain.migrateAccessibilityIfNeeded()

        // Reconnect client with stored token
        apiClient.reconnect(url: serverURL, accessToken: session.accessToken)
        // Re-apply the user's Privacy & Security content-rating cap, since a
        // `reconnect` rebuilds the Jellyfin client and resets its in-memory state.
        let storedAge = UserDefaults.standard.integer(forKey: SettingsKey.privacyMaxContentAge)
        apiClient.applyContentRatingLimit(maxAge: storedAge)
        // LAN first: the launch evaluation is recorded NOW, before
        // `isAuthenticated` reaches the UI's first loads (Home, the library
        // views, the remote-control socket), which wait for it.
        let launchRoute = prepareRoute()

        // Non-blocking: kick the server-info + admin-policy fetches behind the
        // launch transition. They populate `serverInfo` / `isAdministrator`
        // when (and if) they succeed; failures are non-fatal and leave the
        // user authenticated with last-known values.
        Task { [weak self] in
            guard let self else { return }
            // LAN first: the route is decided before the session's first
            // request (bounded by the launch probe timeout, ~1 s).
            await launchRoute?.value
            // Side by side: neither reads the other's answer, and the user
            // refresh is what starts the admin flag and the Seerr chain
            // (audit 2026-11-19, PN-12).
            async let info = try? self.apiClient.fetchServerInfo()
            await self.refreshCurrentUser()
            if let info = await info { self.serverInfo = info }
        }
    }

    /// Refreshes `currentUser` + `isAdministrator` from the server. Call on
    /// login success, user switch, and session restore. Failures leave the
    /// cached values untouched (we prefer a stale admin flag over kicking a
    /// real admin out of the admin UI during a blip). `isAdministrator` only
    /// flips to `false` on an explicit successful fetch that says so, or on
    /// logout.
    func refreshCurrentUser() async {
        currentUserRefreshesInFlight += 1
        // Fires on every exit, the signed-out early return below included.
        defer {
            currentUserRefreshesInFlight -= 1
            onCurrentUserRefreshed()
        }
        // Single hook covering all three session-establishing paths (login,
        // user switch, restore): hand the session to the widget / Top Shelf
        // extensions via the App Group.
        // The parental cap travels with the session: it lives in app-private
        // `UserDefaults`, which the extensions cannot read, so without this the
        // widget and the Top Shelf display titles the app itself hides (#230).
        // One publish body for both paths: `republishExtensionSession()`.
        republishExtensionSession()
        guard let id = currentUserId else {
            if currentUser != nil { currentUser = nil }
            if isAdministrator { isAdministrator = false }
            return
        }
        // The cached record belongs to ANOTHER account (a user or server
        // switch): drop it now rather than keep that account's name and
        // admin rights on screen until — or, if the fetch fails, beyond — the
        // answer (audit 2026-09-22, low). A blip for the same account still
        // keeps the last-known values below.
        if Self.cachedUserBelongsElsewhere(cachedId: currentUser?.id, currentId: id) {
            currentUser = nil
            if isAdministrator { isAdministrator = false }
        }
        do {
            let user = try await apiClient.getUserByID(id: id)
            // The account moved while the request was out (a switch, a
            // sign-out): this answer is the previous account's, and `reconnect`
            // never cancels a request already sent. Its own refresh writes the
            // new one (audit 2026-11-13, BUG-03).
            guard currentUserId == id else { return }
            // Equality-guarded: this runs on EVERY return to the foreground and
            // on every `UserUpdated` socket frame, and `@Observable` fires
            // `withMutation` even for an identical value — which invalidated
            // every view reading either property (each library card reads
            // `isAdministrator` on iOS) for an answer that almost never changes.
            // Compared on what the UI reads, not the whole DTO: `UserDto`
            // carries `lastActivityDate`, which the server moves every minute
            // of activity, so a plain `!=` let nearly every refresh through.
            if !Self.sameVisibleUser(user, currentUser) { currentUser = user }
            let admin = user.policy?.isAdministrator ?? false
            if admin != isAdministrator { isAdministrator = admin }
        } catch {
            // Network blip — keep last-known values.
        }
    }

    /// How many `refreshCurrentUser` calls are out (launch, foreground, socket
    /// frame, `ensureCurrentUserKnown`). Not observed: nothing draws it.
    @ObservationIgnored private var currentUserRefreshesInFlight = 0
    /// The re-ask `ensureCurrentUserKnown` started, until it ends — set in the
    /// same turn as the guard, so two callers of one turn start one request.
    @ObservationIgnored private var currentUserRecovery: Task<Void, Never>?

    /// Re-asks the account — and the server's info — when the session has none:
    /// `restoreSession`'s one refresh failed with the server down at launch,
    /// and nothing re-ran it short of a background / foreground cycle, so the
    /// avatar stayed « ? » after the server came back (sweep D-2). The ONE
    /// owner of that recovery: the screens call it once a load of theirs got
    /// an answer (Home, the library rubriques, Collections / Playlists — their
    /// « Réessayer », their pulls and their automatic loads alike). A no-op
    /// when the account is known, signed out, or a refresh is already out;
    /// `refreshCurrentUser` keeps its stale-answer guard. Its own task: a
    /// pull-to-refresh's is cancelled by SwiftUI almost at once. Returned for
    /// tests only.
    @discardableResult
    func ensureCurrentUserKnown() -> Task<Void, Never>? {
        guard Self.needsCurrentUserRecovery(
            signedIn: isAuthenticated && currentUserId != nil,
            userKnown: currentUser != nil,
            refreshInFlight: currentUserRefreshesInFlight > 0 || currentUserRecovery != nil
        ) else { return nil }
        // The launch fetches it beside the user and lost it the same way.
        let needsServerInfo = serverInfo == nil
        let serverId = activeServerId
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.currentUserRecovery = nil }
            async let info = needsServerInfo ? try? self.apiClient.fetchServerInfo() : nil
            await self.refreshCurrentUser()
            // Not another server's answer (a switch nils it, then refills it).
            if let info = await info, self.serverInfo == nil, self.activeServerId == serverId { self.serverInfo = info }
        }
        currentUserRecovery = task
        return task
    }

    /// Pure reading of `ensureCurrentUserKnown`'s guard.
    nonisolated static func needsCurrentUserRecovery(signedIn: Bool, userKnown: Bool, refreshInFlight: Bool) -> Bool {
        signedIn && !userKnown && !refreshInFlight
    }

    /// What a return to `.active` owes the session.
    enum ForegroundAction: Sendable, Equatable {
        /// No background came before it (a Control Center swipe, a banner, the
        /// app switcher peeked at, the launch's own first `.active`).
        case none
        /// A short background: the token is not in question, the policy may be.
        case refreshUser
        /// A background long enough for the session to have been reaped.
        case revalidateSession
    }

    /// `.inactive` → `.active` with no `.background` in between used to run the
    /// user refresh — and through `onCurrentUserRefreshed` the Seerr reload, the
    /// badge counts and the arrival check — for a mere peek; and a stamp left
    /// in place by a short background made every later peek re-run it (audit
    /// 2026-11-19, PN-09). The caller clears the stamp on every `.active`.
    nonisolated static func foregroundAction(
        backgroundedAt: Date?, now: Date, revalidateAfter: TimeInterval = 60
    ) -> ForegroundAction {
        guard let backgroundedAt else { return .none }
        return now.timeIntervalSince(backgroundedAt) > revalidateAfter ? .revalidateSession : .refreshUser
    }

    /// Whether the cached user record is another account's. `nonisolated` +
    /// static: a pure comparison (testable without a Keychain-publishing
    /// `refreshCurrentUser`).
    nonisolated static func cachedUserBelongsElsewhere(cachedId: String?, currentId: String) -> Bool {
        guard let cachedId else { return false }
        return cachedId != currentId
    }

    /// The fields of the signed-in user the app actually reads (name, avatar,
    /// policy, and the playback languages the player applies —
    /// `TrackDefaultsPolicy`), plus its id. Without the languages, a change made
    /// in Lecture → Langues (or on another client) never reached the player:
    /// this guard kept the stale configuration forever. `nonisolated` + static:
    /// a pure comparison.
    nonisolated static func sameVisibleUser(_ fresh: UserDto, _ current: UserDto?) -> Bool {
        guard let current else { return false }
        return fresh.id == current.id
            && fresh.name == current.name
            && fresh.primaryImageTag == current.primaryImageTag
            && fresh.policy == current.policy
            && UserPlaybackPreferences(configuration: fresh.configuration)
                == UserPlaybackPreferences(configuration: current.configuration)
    }

    /// Users eligible for the quick-switch surfaces (`UserSwitchSheet` grid +
    /// tvOS Settings profile section). Single source of the visibility rule:
    /// `getUsers()` is admin-only (guaranteed 401 for regular accounts — skip
    /// it), accounts flagged "Hide from login screens" are filtered out, and
    /// when the filtered admin list is empty we fall through to
    /// `getPublicUsers()` rather than showing a misleading empty state.
    func fetchSwitchableUsers() async -> [UserDto] {
        if isAdministrator,
           let fetched = try? await apiClient.getUsers() {
            // The signed-in user stays visible even when their own account is
            // flagged hidden (admins commonly hide their account from login
            // screens — their profile tile must not vanish from Settings).
            let visible = fetched.filter { $0.policy?.isHidden != true || $0.id == currentUserId }
            if !visible.isEmpty { return visible }
        }
        return (try? await apiClient.getPublicUsers()) ?? []
    }

    /// Item id to navigate to — from a `cinemax://item/{id}` deep link (widget
    /// tap / Top Shelf selection), or set alongside `pendingIntentPlaybackItemId`
    /// by an intent / inbound remote-control command.
    ///
    /// **ONE consumer**: `MainTabView`, which presents the detail modally from
    /// the tab root and clears this. Home used to push it instead when a Home
    /// tab existed, and that route drops the link whenever a fiche is already
    /// pushed there — see the one-route RULE on that observer (#171).
    var pendingDeepLinkItemId: String?
    /// Tab id from a `cinemax://home` deep link (widget "See all" tile).
    /// Consumed by `MainTabView`, which switches tabs and clears it.
    var pendingDeepLinkTabId: String?

    /// The Apple TV's setup QR code was scanned (`jellyglass://live-tv-setup/{id}`,
    /// iOS). Consumed at the ROOT, not by `MainTabView`: it must also answer on
    /// the login and server screens (`LiveTvSetupLinkHost`).
    var pendingLiveTvSetupLink: LiveTvSetupLink?

    /// One scan. The token makes a second scan of the same code a new request.
    struct LiveTvSetupLink: Equatable {
        let serverId: String
        let token = UUID()
    }

    /// Item an App Intent asked to **play**, as opposed to merely open.
    ///
    /// Deliberately separate from `pendingDeepLinkItemId`, and written only
    /// in-process by an intent: the public `cinemax://` scheme has no play
    /// verb, so no URL can ever reach this. Adding one would turn an
    /// unauthenticated entry point into "start playing an arbitrary id".
    ///
    /// The intent sets BOTH this and `pendingDeepLinkItemId` — the latter
    /// navigates, this one tells the detail screen to start playback on
    /// arrival. Routing through the detail screen is what gives a
    /// Siri-initiated playback the same fidelity as a tap: series → next-up
    /// resolution, resume position, and the prev/next episode buttons.
    /// `MediaDetailScreen` consumes it once, and only on the matching item.
    var pendingIntentPlaybackItemId: String?

    /// The position the request must open at, in Jellyfin ticks, when it came
    /// from a Watch Together queue. `nil` — and only `nil` — means "no group
    /// position given, use the fiche's own resume".
    ///
    /// Set alongside `pendingIntentPlaybackItemId` and cleared by the same
    /// consumer. It exists because in a session the GROUP's position is
    /// authoritative: without it the joiner opened at its own resume point and
    /// two people watched different parts of the same film with no signal. See
    /// `SyncPlayJoinStart` for the rule and the measurement.
    var pendingIntentPlaybackStartTicks: Int?

    /// A player is opening: a request still armed is over. Its own fiche clears
    /// it before it plays, so what is left here is one the person got ahead of
    /// by pressing « Lecture » — it would replace their player (tvOS), or start
    /// when they close it (iOS).
    func dropPlaybackRequest() {
        pendingIntentPlaybackItemId = nil
        pendingIntentPlaybackStartTicks = nil
    }

    /// Drops the request of a Watch Together session still waiting for the
    /// fiche of `itemId`, which has just gone. `true`: the group is to be left.
    func dropSessionRequest(of itemId: String) -> Bool {
        guard pendingIntentPlaybackItemId == itemId, pendingIntentPlaybackStartTicks != nil else { return false }
        dropPlaybackRequest()
        return true
    }

    // NOTE — `isPendingIntentPlayback(_:)` lived here as the routing SSOT that
    // kept two deep-link observers in step: `MainTabView` sent playback
    // requests to its modal and `HomeScreen.consumeDeepLink` skipped them. Both
    // callers are gone (#171) — every item deep link now takes the one modal
    // route — so the predicate had nothing left to arbitrate and was deleted
    // rather than left as a second, unread opinion on where a link should go.

    /// Search term raised by an App Intent. `SearchScreen` consumes it once and
    /// runs the search; `pendingDeepLinkTabId` gets the user to that tab.
    var pendingIntentSearchQuery: String?

    /// Asks again for the tab of a search raised while « Qui regarde ? » was up
    /// at launch (tvOS): it waited for the profile, whose age cap applies.
    func reraiseHeldIntentSearch() {
        guard pendingIntentSearchQuery != nil else { return }
        pendingDeepLinkTabId = MenuEntry.searchID
    }

    /// Both carriers — the custom scheme the app's own extensions emit and the
    /// Universal Links form (`https://<host>/item/{id}`, delivered by iOS only
    /// after the host's AASA verified this app) — read through the one pure
    /// `DeepLinkRoute.parse`, which also applies `isValidItemId`: a malformed
    /// link is dropped before it can drive a lookup with attacker-controlled
    /// path text. `onOpenURL` receives Universal Links as well as scheme URLs.
    func handleDeepLink(_ url: URL) {
        switch DeepLinkRoute.parse(url, isValidItemId: Self.isValidItemId) {
        case .item(let id):
            pendingDeepLinkItemId = id
        case .home:
            pendingDeepLinkTabId = "home"
        case .liveTvSetup(let serverId):
            // iPhone / iPad only: the Apple TV SHOWS that code, and reads the
            // link without acting on it (plan of 24/12).
            #if os(iOS)
            pendingLiveTvSetupLink = LiveTvSetupLink(serverId: serverId)
            #else
            break
            #endif
        case nil:
            break
        }
    }

    /// Accepts the two Jellyfin item-id forms only: a 32-character undashed hex
    /// string (`a1b2…`) or a canonical dashed GUID (`UUID(uuidString:)`).
    /// Everything else is rejected.
    ///
    /// `nonisolated` (pure `String` in, `Bool` out — the documented escape hatch
    /// for Sendable-in/Sendable-out statics on a `@MainActor` type) so this stays
    /// the ONE definition of a well-formed item id. `MediaEntityID` validates
    /// persisted shortcut identities against it from a non-isolated context;
    /// a second copy would be free to drift from the deep-link check.
    nonisolated static func isValidItemId(_ id: String) -> Bool {
        // `isASCII` too: `Character.isHexDigit` also answers yes for the
        // FULL-WIDTH digits and letters (`０`…`９`, `ａ`…`ｆ`), which no
        // Jellyfin id contains (audit 2026-09-22, S11).
        // Never the NIL id: the server resolves it to the root « Media
        // Folders », opened from a forged link with its mutation buttons
        // (recette 2026-10-08, M5-14).
        guard id.contains(where: { $0 != "0" && $0 != "-" }) else { return false }
        if id.count == 32, id.allSatisfy({ $0.isASCII && $0.isHexDigit }) { return true }
        return UUID(uuidString: id) != nil
    }

    /// Returns the user from `LoginScreen` to `ServerSetupScreen` so they can pick a different
    /// server. Only clears server-side state — auth state is already empty at that point in
    /// the flow, so there's nothing user-related to wipe.
    func disconnectServer() {
        // Multi-server: this is now reachable concurrently with a switch / an
        // add (the `LoginScreen` escape hatch sits next to them), so it counts
        // as a server transition — an in-flight `beginReLogin` handshake must
        // not resurrect `hasServer` after the user backed out. Every method
        // that mutates `hasServer` / `serverURL` bumps this.
        serverTransitionGeneration &+= 1
        keychain.deleteServerURL()
        hasServer = false
        serverURL = nil
        serverInfo = nil
    }

    // MARK: - Multi-server

    /// Why the session is being torn down — the two reasons behave differently
    /// on purpose. See `logout(reason:)`.
    enum LogoutReason: Sendable {
        /// The user tapped "Log out": revoke server-side, then hop to another
        /// registered server if one still holds a token.
        case userInitiated
        /// `handlePossibleSessionExpiry` confirmed the token is revoked: no
        /// revoke call (it would just 401) and **no auto-hop** — the user stays
        /// on this server's `LoginScreen` behind the "session expired" toast.
        case sessionExpired
    }

    /// What `logout(reason:)` ended up doing, so the calling screen can toast
    /// without re-deriving the decision.
    enum LogoutOutcome: Sendable, Equatable {
        /// Signed out and switched to another registered server.
        case switchedTo(ServerEntry)
        /// Signed out and switched to another account remembered on the SAME
        /// server (its display name, for the toast).
        case switchedAccount(name: String)
        /// Signed out; the app is now on `LoginScreen` (same server) or
        /// `ServerSetupScreen` (nothing left to hop to).
        case signedOut
    }

    /// The entry whose session is mirrored into the legacy Keychain items.
    var currentActiveEntry: ServerEntry? {
        ServerRegistry.activeEntry(in: servers, activeId: activeServerId)
    }

    /// The user's own label for the server the app is ON, when they gave one.
    /// Keyed on `activeServerId`, never `currentActiveEntry` — its MRU fallback
    /// names a server the app isn't on while signed out. Note it does NOT name
    /// a re-login target either (`beginReLogin` leaves `activeServerId` on the
    /// previous server), which is why `LoginScreen` keeps the server's own name.
    var activeServerNameOverride: String? {
        guard let activeServerId else { return nil }
        return servers.first { $0.id == activeServerId }?.displayNameOverride
    }

    /// The name the chrome shows for the server the app is ON: the user's label,
    /// else the name stored on the registry entry, else the live `serverInfo`.
    /// The entry comes first because `serverInfo` is nil'd on every switch and
    /// only refilled by a background fetch — reading it alone printed the
    /// placeholder, then the name, on every switch. Keyed on `activeServerId`
    /// for the same reason as `activeServerNameOverride`.
    var activeServerDisplayName: String {
        // `ServerEntry.displayName` is the one reading of override-vs-name;
        // only the placeholder falls through to the live `serverInfo`.
        if let activeServerId, let entry = servers.first(where: { $0.id == activeServerId }) {
            let name = entry.displayName
            if !name.isEmpty, name != ServerEntry.fallbackName { return name }
        }
        return serverInfo?.name ?? ServerEntry.fallbackName
    }

    /// The active server's host (or whole URL when it has none) — `nil`
    /// before a server is known. The views supply the localized placeholder.
    var activeServerAddress: String? {
        serverURL?.host ?? serverURL?.absoluteString
    }

    /// Hydrates the observable registry from the Keychain. Called once from
    /// `restoreSession`; every later change goes through a mutator here.
    func loadServersFromKeychain() {
        servers = keychain.getServers()
        activeServerId = keychain.getActiveServerId()
    }

    private func persistRegistry() {
        do {
            try keychain.saveServers(servers)
        } catch {
            // In-memory state stays correct for this session; the next mutation
            // retries. Logged because a silent failure here means the server
            // list quietly reverts on relaunch.
            logger.error("Persisting the server registry failed: \(error.localizedDescription, privacy: .public)")
        }
        keychain.saveActiveServerId(activeServerId)
    }

    /// **The single writer of the legacy Keychain mirror** (`server_url` /
    /// `access_token` / `user_session`) — see the RULE on `KeychainService`.
    /// Makes `entry` the active server end to end: mirror, registry, API
    /// client, observable state, extensions, catalogue refresh.
    func applyActiveServer(_ entry: ServerEntry) async {
        // Any transition ends a pending reconnection (`pendingSignInKey`): a
        // marker must never outlive the switch that set it.
        pendingSignInKey = nil
        // A usable session needs BOTH a token and a user id. A token-without-user
        // entry is reachable (a migrated install whose `access_token` survived but
        // whose `user_session` didn't) and applying it would persist a
        // `UserSession(userID: "")` mirror and flip `isAuthenticated` with a nil
        // `currentUserId` — a signed-in shell that can't load anything. Both
        // incomplete shapes fall through to a real login instead.
        guard let token = entry.accessToken, !token.isEmpty,
              let userId = entry.userId, !userId.isEmpty else {
            await beginReLogin(for: entry)
            return
        }
        serverTransitionGeneration &+= 1
        // Captured BEFORE anything moves: step 2 already repoints
        // `activeServerId`, which would pair the new server with the old user.
        let previousAccountKey = activeAccountKey

        // 1. Legacy mirror. Every existing read path (`restoreSession`,
        //    `SettingsScreen`, `ExtensionSessionBridge`) keeps working unchanged.
        do {
            try keychain.saveServerURL(entry.url)
            try keychain.saveAccessToken(token)
            try keychain.saveUserSession(UserSession(
                userID: userId,
                username: entry.username ?? "",
                accessToken: token,
                serverID: entry.serverID ?? ""
            ))
        } catch {
            // The in-memory session below still works for this launch; the next
            // relaunch would fall back to the previously mirrored server.
            logger.error("Writing the active-session mirror failed: \(error.localizedDescription, privacy: .public)")
        }

        // 2. Registry: bump `lastUsedAt`, mark active, persist.
        var used = entry
        used.lastUsedAt = Date()
        servers = ServerRegistry.upsert(used, into: servers)
        activeServerId = used.id
        persistRegistry()

        // 3. API client. `reconnect` rebuilds the Jellyfin client and resets its
        //    in-memory state, so the Privacy & Security rating cap MUST be
        //    re-applied after it — same sequence as `restoreSession`, and easy
        //    to forget. (`reconnect` already clears the cache; the explicit call
        //    keeps the intent visible at this call site.)
        //    The settings that follow the ACCOUNT are swapped first, so the age
        //    cap applied below — and every load the tier-1 post triggers — is
        //    the target account's, never the one being left.
        AccountSettingsStore.swap(
            from: previousAccountKey,
            to: ServerRegistry.accountKey(serverId: used.id, userId: userId),
            defaults: settingsDefaults
        )
        apiClient.reconnect(url: used.url, accessToken: token)
        // The rebuilt client dials the identity: the route owner re-decides.
        onClientRepointed()
        apiClient.clearCache()
        let storedAge = settingsDefaults.integer(forKey: SettingsKey.privacyMaxContentAge)
        apiClient.applyContentRatingLimit(maxAge: storedAge)

        // 4. Observable state. `serverURL` FIRST, `currentUserId` LAST: a switch
        //    changes both in the same transaction and `AppNavigation` depends on
        //    its `serverURL` observer (invalidate) being delivered before its
        //    `currentUserId` observer (refresh) — see the ordering comment there.
        serverURL = used.url
        serverInfo = nil
        hasServer = true
        accessToken = token
        currentUserId = userId
        isAuthenticated = true

        // The switch committed — nothing left to roll back to.
        pendingRollbackServer = nil
        isAddingServer = false

        // 5. Republish the session to the widget / Top Shelf + refresh the admin
        //    flag for the new server's user.
        await refreshCurrentUser()

        // 6. Tier-1: every mounted screen reloads against the new server.
        NotificationCenter.default.post(
            name: .cinemaxShouldRefreshCatalogue, object: previousAccountKey == activeAccountKey ? nil : self)

        // 7. Background: the real name / version, written back into the entry so
        //    the servers list stops showing the placeholder.
        Task { [weak self] in
            guard let self else { return }
            guard let info = try? await self.apiClient.fetchServerInfo() else { return }
            // Race guard: a slow fetch for server A must never land after a
            // switch to B — it would paint A's name in B's chrome and, through
            // `upsertActiveEntry`, persist A's identity onto B's entry.
            guard self.activeServerId == used.id else { return }
            self.serverInfo = info
            self.updateServerMetadata(id: used.id, name: info.name, version: info.version, serverID: info.serverID)
        }
    }

    /// Whether this refresh follows a change of ACCOUNT: the tab on screen was
    /// rebuilt with it (`TabStackID`) and has just asked for everything; only
    /// what was mounted before is behind.
    nonisolated static func followsAccountChange(_ note: Notification) -> Bool { note.object is Self }

    /// Write-back for metadata discovered about a registered server — the
    /// `fetchServerInfo` after a switch, or the servers list's reachability
    /// ping. Empty / nil values never overwrite a known one.
    func updateServerMetadata(id: String, name: String? = nil, version: String? = nil, serverID: String? = nil) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        var entry = servers[index]
        if let name, !name.isEmpty { entry.name = name }
        if let version, !version.isEmpty { entry.serverVersion = version }
        if let serverID, !serverID.isEmpty { entry.serverID = serverID }
        guard entry != servers[index] else { return }   // no spurious Observation cycle
        servers[index] = entry
        persistRegistry()
    }

    /// Gives a registered server the user's own label (local to this device).
    /// Empty input — or input identical to the server's own name — clears the
    /// label, so the entry follows the server's name again
    /// (`ServerEntry.normalizedDisplayNameOverride`). One of the two writers of
    /// the user-owned fields `ServerRegistry.upsert` preserves.
    @discardableResult
    func renameServer(id: String, to raw: String) -> ServerEntry? {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return nil }
        var entry = servers[index]
        entry.displayNameOverride = ServerEntry.normalizedDisplayNameOverride(raw, serverName: entry.name)
        guard entry != servers[index] else { return entry }   // no spurious Observation cycle
        servers[index] = entry
        persistRegistry()
        return entry
    }

    /// Sets (or clears, with `nil`) the optional LAN address of a registered
    /// server. The only writer of `ServerEntry.localURL`; `url` is expected to
    /// come from `ServerURLNormalizer.normalizeLocal`.
    @discardableResult
    func setLocalURL(id: String, to url: URL?) -> ServerEntry? {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return nil }
        var entry = servers[index]
        entry.localURL = url
        guard entry != servers[index] else { return entry }   // no spurious Observation cycle
        servers[index] = entry
        persistRegistry()
        return entry
    }

    /// Records Jellyfin's server id on an entry that has none yet. Never
    /// overwrites a known one — a different id means a different server.
    @discardableResult
    func adoptServerID(id: String, serverID: String) -> ServerEntry? {
        guard !serverID.isEmpty, let index = servers.firstIndex(where: { $0.id == id }) else { return nil }
        var entry = servers[index]
        guard entry.serverID == nil || entry.serverID?.isEmpty == true else { return entry }
        entry.serverID = serverID
        servers[index] = entry
        persistRegistry()
        return entry
    }

    // MARK: - Local address

    /// Saves the LAN address typed for a registered server — blank removes
    /// it — after probing it, through the owner's decision table
    /// (`LocalAddressSavePolicy`). https only; an unpinned or changed LAN
    /// certificate saves nothing and asks for its approval
    /// (`trustLocalCertificate`). Never touches the shared client: the probe
    /// and the public ping run on their own token-less sessions.
    func setLocalAddress(id: String, raw: String) async -> LocalAddressSaveOutcome {
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            commitLocalAddress(id: id, to: nil, adopting: nil)
            return .removed
        }
        let url: URL
        switch ServerURLNormalizer.normalizeLocal(raw) {
        case .success(let normalized): url = normalized
        case .failure(.notHTTPS): return .refusedNotHTTPS
        case .failure: return .refusedNotLocal
        }
        guard let entry = servers.first(where: { $0.id == id }) else { return .needsSignIn }
        let known = entry.serverID.flatMap { $0.isEmpty ? nil : $0 }
        var publicID: String?
        if known == nil { publicID = await learnedServerID(of: entry.url) }
        let decision = await localSaveDecision(for: url, knownServerID: known, publicServerID: publicID)
        logger.notice("[Servers] adresse locale : \(String(describing: decision.outcome), privacy: .public)")
        guard decision.saves else { return decision.outcome }
        // The entry may have been removed while the probe ran.
        guard servers.contains(where: { $0.id == id }) else { return .needsSignIn }
        commitLocalAddress(id: id, to: url, adopting: decision.serverIDToAdopt)
        return decision.outcome
    }

    /// Approves the LAN certificate the user was SHOWN (`fingerprint`, read
    /// from `pendingLocalCertificate`) and saves again — pinned as
    /// `ServerSetupViewModel.trustPendingCertificate` does, but only while the
    /// pending summary for that host:port still carries exactly that
    /// fingerprint; otherwise nothing is pinned and the save answers
    /// `needsCertificateApproval` again with the new summary.
    ///
    /// The approval STANDS only once the server proved itself over that
    /// certificate (`.reachable`: its `Id`, on a local peer). Anything else —
    /// refused, another server, or a probe that did not answer — puts the pin
    /// that host:port had before back (or none): approving a « certificat a
    /// CHANGÉ » away from home must never replace the genuine pin with the
    /// leaf of whatever answered there (review 2026-11-11).
    func trustLocalCertificate(id: String, raw: String, fingerprint: String) async -> LocalAddressSaveOutcome {
        guard let pending = pendingLocalCertificate(raw: raw), pending.fingerprint == fingerprint,
              case .success(let url) = ServerURLNormalizer.normalizeLocal(raw) else {
            return await setLocalAddress(id: id, raw: raw)
        }
        let previous = ServerTrustDelegate.shared.pinnedFingerprint(for: url)
        ServerTrustDelegate.shared.trust(fingerprint: pending.fingerprint, forTrustKey: pending.trustKey)
        let outcome = await setLocalAddress(id: id, raw: raw)
        guard outcome != .reachable else { return outcome }
        if let previous {
            ServerTrustDelegate.shared.trust(fingerprint: previous, forTrustKey: pending.trustKey)
            return outcome
        }
        ServerTrustDelegate.shared.forget(trustKey: pending.trustKey)
        // Saved, but its certificate is not pinned after all: say so.
        return outcome == .savedUnreachable ? .savedNeedsApproval : outcome
    }

    /// The LAN certificate awaiting approval for a typed address, for the UI.
    func pendingLocalCertificate(raw: String) -> ServerCertificateSummary? {
        guard case .success(let url) = ServerURLNormalizer.normalizeLocal(raw),
              let key = ServerCertificateTrust.trustKey(for: url) else { return nil }
        return ServerTrustDelegate.shared.pendingApproval(forTrustKey: key)
    }

    static func certificateState(ofLocalURL url: URL) -> LocalCertificateState {
        guard let key = ServerCertificateTrust.trustKey(for: url) else { return .unknown }
        if ServerTrustDelegate.shared.pendingApproval(forTrustKey: key) != nil { return .pendingApproval }
        return ServerTrustDelegate.shared.isPinned(trustKey: key) ? .trusted : .unknown
    }

    /// The ACTIVE server's Jellyfin id: what it answered, else what the
    /// registry keeps of it. nil until one of them knows (never guessed).
    var activeJellyfinServerID: String? {
        if let id = serverInfo?.serverID, !id.isEmpty { return id }
        guard let activeServerId, let id = servers.first(where: { $0.id == activeServerId })?.serverID,
              !id.isEmpty else { return nil }
        return id
    }

    /// Asks the active server for its id (public, unauthenticated) and keeps it.
    func learnActiveServerID() async -> String? {
        guard let url = serverURL else { return nil }
        let id = await learnedServerID(of: url)
        guard serverURL == url, let id, !id.isEmpty else { return nil }
        if let activeServerId { updateServerMetadata(id: activeServerId, serverID: id) }
        return id
    }

    private func learnedServerID(of url: URL) async -> String? {
        guard case .online(_, _, let serverID) = await publicPing(url) else { return nil }
        return serverID
    }

    private func localSaveDecision(
        for url: URL, knownServerID: String?, publicServerID: String?
    ) async -> LocalAddressSaveDecision {
        // A pending approval read after a failed probe must be THIS probe's
        // challenge, never one left by an earlier attempt or a route probe.
        if let key = ServerCertificateTrust.trustKey(for: url) {
            ServerTrustDelegate.shared.clearPending(forTrustKey: key)
        }
        var probe = await localProbe(url, LocalRouteProbe.runtimeTimeout)
        // A TLS pass is trust: the certificate only matters on a failure.
        var certificate = LocalCertificateState.trusted
        if case .failed(let deniedByProbe) = probe {
            var denied = deniedByProbe
            if !denied { denied = await localNetworkDenied(url) }
            probe = .failed(localNetworkDenied: denied)
            certificate = localCertificateState(url)
        }
        return LocalAddressSavePolicy.decide(
            knownServerID: knownServerID, publicServerID: publicServerID,
            probe: probe, certificate: certificate
        )
    }

    /// Writes a saved (or removed) LAN address, forgets the previous one's pin
    /// when nothing uses its host:port any more, and has the route owner
    /// re-evaluate when the server is the active one — even for an unchanged
    /// address, re-saved from home after its certificate was approved.
    private func commitLocalAddress(id: String, to url: URL?, adopting serverID: String?) {
        guard let before = servers.first(where: { $0.id == id }) else { return }
        setLocalURL(id: id, to: url)
        if let serverID { adoptServerID(id: id, serverID: serverID) }
        if let old = before.localURL { forgetLocalPinIfUnused(old) }
        if id == activeServerId, url != nil || before.localURL != nil { onLocalAddressChanged() }
        // The extensions read the address, the id and the LAN pin from the
        // shared blob, whose only other publishers run at sign-in and on
        // foreground. Idempotent: an unchanged session costs nothing.
        if id == activeServerId { republishExtensionSession() }
    }

    /// A LAN pin outliving its address would pre-approve whatever answers on
    /// that host:port later — unless some entry's public or local URL (the
    /// edited one's own public URL included) still names it.
    private func forgetLocalPinIfUnused(_ oldURL: URL) {
        guard let key = ServerCertificateTrust.trustKey(for: oldURL) else { return }
        let inUse = servers.contains { entry in
            [entry.url, entry.localURL].contains { $0.flatMap(ServerCertificateTrust.trustKey(for:)) == key }
        }
        if !inUse { ServerTrustDelegate.shared.forget(trustKey: key) }
    }

    /// Stores a manual order for the servers list — `orderedIds` is the
    /// COMPLETE list as displayed after the user's move (see
    /// `ServerRegistry.applyingOrder`). The other writer of the user-owned
    /// fields `ServerRegistry.upsert` preserves.
    func reorderServers(orderedIds: [String]) {
        let reordered = ServerRegistry.applyingOrder(orderedIds, to: servers)
        guard reordered != servers else { return }
        servers = reordered
        persistRegistry()
    }

    /// Switches the app to `entry`.
    ///
    /// Two-phase by design: a pre-flight `decideSwitch` short-circuits the cases
    /// that must never reach the network (offline, no stored token), then the
    /// token is validated against that server before anything is committed.
    @discardableResult
    func switchTo(_ entry: ServerEntry, unlocked: Bool = false) async -> SwitchDecision {
        guard entry.id != activeServerId else { return .commit }
        // Same code / parental checks as an account switch: a server switch
        // opens that server's account, with ITS age cap (security review).
        if !unlocked, let userId = entry.userId, !userId.isEmpty,
           requiresCode(forAccountKey: ServerRegistry.accountKey(serverId: entry.id, userId: userId)) {
            return .locked
        }

        switch ServerRegistry.decideSwitch(entry: entry, isOnline: isOnlineProvider(), validity: nil) {
        case .offline:
            return .offline                     // caller toasts; nothing mutated
        case .needsLogin:
            return await beginReLogin(for: entry) ? .needsLogin : .unreachable
        default:
            break
        }
        guard let token = entry.accessToken else {
            return await beginReLogin(for: entry) ? .needsLogin : .unreachable
        }

        // Validated OFF the shared client: it stays on the working server until
        // the target is known good, so nothing on screen can reach the target
        // with the wrong user id, and a refusal has nothing to undo (B4/B10).
        // On the TARGET's route (its LAN address when it answers as that
        // server), decided for its own entry — still off the shared client.
        switch await sessionValidator(await routeURL(entry), token) {
        case .valid:
            await applyActiveServer(entry)       // the one repoint of a switch
            return .commit
        case .invalid:
            // Server-confirmed revocation — drop THIS entry's credentials only.
            clearSession(of: entry)
            return await beginReLogin(for: entry) ? .needsLogin : .unreachable
        case .indeterminate:
            // Unprovable failure: KEEP the target's token (the "never destroy
            // on indeterminate" rule). The client was never repointed, so the
            // working server — its screens, its learned version — is untouched.
            return .unreachable
        }
    }

    /// Points the shared client at `entry` without a token and leaves the app in
    /// the `hasServer && !isAuthenticated` state, which `AppNavigation` already
    /// renders as `LoginScreen` — password and Quick Connect both scoped to that
    /// server for free. A successful login commits the entry through
    /// `upsertActiveEntry(session:)`.
    ///
    /// Returns `false` when the handshake failed: nothing moved, the app stays
    /// where it was (`switchTo` answers `.unreachable`). `connectToServer`
    /// installs the new client only once the server answered, so B's login
    /// screen over a failed handshake posted B's credentials to A, on A's
    /// client (audit 2026-11-13, BUG-01).
    @discardableResult
    func beginReLogin(for entry: ServerEntry) async -> Bool {
        serverTransitionGeneration &+= 1
        let generation = serverTransitionGeneration
        // The session still reads as A's until the handshake lands: no route
        // change may rebuild the client under it (its install would be refused
        // and B's credentials would then go to A).
        beginSignIn()
        defer { endSignIn() }
        // Handshake on the entry's route (its LAN address at home), the
        // identity unchanged; a dial URL only when it is not the identity.
        let route = await routeURL(entry)
        let info: ServerInfo
        do {
            info = try await apiClient.connectToServer(url: entry.url, dialURL: route == entry.url ? nil : route)
        } catch {
            logger.error("Re-login handshake failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        // Race guard: a newer transition (another switch, an add, a logout)
        // started while this handshake was in flight — its state has already been
        // committed and must not be overwritten by this stale one.
        guard generation == serverTransitionGeneration else { return true }
        // Set only once the handshake landed: a failed one leaves no rollback
        // target behind.
        if pendingRollbackServer == nil, let current = currentActiveEntry, current.id != entry.id {
            pendingRollbackServer = current
        }
        saveLeavingAccountSettings()
        serverURL = entry.url
        serverInfo = info
        hasServer = true
        isAuthenticated = false
        currentUserId = nil
        accessToken = nil
        return true
    }

    /// Reuses the pre-auth flow (`ServerSetupScreen` → `LoginScreen`) to add a
    /// server. Deliberately does NOT call `keychain.deleteServerURL()` /
    /// `clearAll()`: the registry and the legacy mirror must both survive a
    /// cancelled add, which `restorePreviousServer()` then replays.
    func beginAddServer() {
        serverTransitionGeneration &+= 1
        saveLeavingAccountSettings()
        pendingRollbackServer = currentActiveEntry
        isAddingServer = true
        hasServer = false
        isAuthenticated = false
        serverURL = nil
        serverInfo = nil
        currentUserId = nil
        accessToken = nil
    }

    /// Abandons an add / re-login and returns to the server the user came from.
    /// Falls back to today's `disconnectServer()` behavior when there is no
    /// previous server at all.
    func restorePreviousServer() async {
        serverTransitionGeneration &+= 1
        let snapshot = pendingRollbackServer ?? currentActiveEntry
        pendingRollbackServer = nil
        isAddingServer = false
        guard let snapshot else {
            disconnectServer()
            return
        }
        await applyActiveServer(snapshot)
    }

    /// Records a freshly authenticated session against the registry and marks it
    /// active. One method, every login path: first-ever login, add-server login,
    /// re-login after expiry (`LoginViewModel.completeSession`) and the quick
    /// user switch (`UserSwitchSheet.performAuth`).
    ///
    /// Does NOT write the legacy mirror — those call sites already saved it,
    /// which is exactly why they needed no other change.
    func upsertActiveEntry(session: UserSession) {
        // A sign-in from the login screen never completes a gated switch.
        pendingSignInKey = nil
        guard let url = serverURL else { return }
        let normalized = ServerURLNormalizer.normalize(url) ?? url
        let existing = ServerRegistry.contains(url: normalized, in: servers)
        // The id must match the one `upsert` will keep, otherwise `activeServerId`
        // would point at nothing and resolution would silently fall back to MRU.
        let entry = ServerEntry(
            id: existing?.id ?? UUID().uuidString,
            name: Self.firstNonEmpty(serverInfo?.name, existing?.name) ?? ServerEntry.fallbackName,
            url: normalized,
            serverID: Self.firstNonEmpty(session.serverID, serverInfo?.serverID, existing?.serverID),
            accessToken: session.accessToken,
            userId: session.userID,
            username: session.username,
            serverVersion: Self.firstNonEmpty(serverInfo?.version, existing?.serverVersion),
            lastUsedAt: Date()
        )
        servers = ServerRegistry.upsert(entry, into: servers)
        activeServerId = entry.id
        persistRegistry()
        pendingRollbackServer = nil
        isAddingServer = false
        // The login-screen path does not go through `applyActiveServer`: the
        // account's own settings (above all its age cap) are loaded here, so a
        // child signing in after the parent's session expired opens with the
        // child's cap, not the parent's. (Final review, I2.)
        let key = ServerRegistry.accountKey(serverId: entry.id, userId: session.userID)
        clampSignInAgeCap(forAccountKey: key)
        AccountSettingsStore.swap(from: nil, to: key, defaults: settingsDefaults)
        apiClient.applyContentRatingLimit(maxAge: settingsDefaults.integer(forKey: SettingsKey.privacyMaxContentAge))
    }

    /// Removes a NON-active server. The active one is never deletable — the user
    /// has to switch away first (mirrors the "THIS DEVICE" rule in the connected
    /// devices list).
    /// Re-publishes the extension session snapshot so the widget and the Top
    /// Shelf pick up a changed parental cap.
    ///
    /// Needed because `refreshCurrentUser()` — which publishes through this
    /// method — runs on session-establishing paths and on foreground, NOT when
    /// the user edits the cap (nor, for the LAN address, when it is saved). Without this the extensions would keep the old ceiling until the next
    /// login or app foreground, i.e. the setting would look applied and not be.
    /// `publish` is already idempotent (in-process memo + field-wise Keychain
    /// compare), and the cap is part of `Session`, so an unchanged cap costs
    /// nothing and a changed one is written and pokes both extensions.
    ///
    /// Also the body `refreshCurrentUser()` publishes through, and called when
    /// the ACTIVE server's LAN address changes (`commitLocalAddress`).
    func republishExtensionSession() {
        let entry = activeEntryIfAny
        let localURL = entry?.localURL
        ExtensionSessionBridge.publish(
            serverURL: serverURL,
            accessToken: accessToken,
            userId: currentUserId,
            maxContentAge: UserDefaults.standard.integer(forKey: SettingsKey.privacyMaxContentAge),
            // A self-signed server's approved certificate: the pins live in
            // the app-private Keychain group the extensions cannot read.
            pinnedCertificateSHA256: serverURL.flatMap(ServerTrustDelegate.shared.pinnedFingerprint(for:)),
            // « At home, the LAN first » in the extensions too: the address,
            // the id their probe must find there, and the LAN certificate's
            // own pin (https only, keyed on the LAN host:port).
            localServerURL: localURL,
            serverID: entry?.serverID,
            localPinnedCertificateSHA256: localURL.flatMap(ServerTrustDelegate.shared.pinnedFingerprint(for:)),
            hidesSpoilers: UserDefaults.standard.bool(forKey: SettingsKey.detailHideSpoilers)
        )
    }

    func removeServer(_ entry: ServerEntry) async {
        guard entry.id != activeServerId else { return }
        for account in ServerRegistry.accounts(of: entry) {
            revokeTokenInBackground(account.accessToken, on: entry.url)
            onAccountForgotten(ServerRegistry.accountKey(serverId: entry.id, userId: account.userId))
        }
        onServerForgotten(entry.id)
        servers.removeAll { $0.id == entry.id }
        persistRegistry()
        // Its LAN pin too, unless another entry still names that host:port
        // (read after the removal) — same reason as the public pin below.
        if let old = entry.localURL { forgetLocalPinIfUnused(old) }
        // Its search history goes with it. Nothing could ever read it again —
        // a re-added server mints a fresh id — so keeping it would only leave
        // that library's queries on the device.
        SearchHistoryStore.clearServer(serverId: entry.id)
        AccountSettingsStore.removeServer(serverId: entry.id, defaults: settingsDefaults)
        LiveTvCapMemory.forgetServer(entry.id, defaults: settingsDefaults)
        // So does its Home snapshot (`HomeSnapshot`): the cached rails of a
        // library nothing can sign into any more.
        HomeSnapshotStore.standard.clear(serverId: entry.id)
        // Its certificate approval goes with it: a pin outliving its server
        // would silently pre-approve whatever answers on that host:port later.
        if let key = ServerCertificateTrust.trustKey(for: entry.url) {
            ServerTrustDelegate.shared.forget(trustKey: key)
        }
    }

    /// Signs out of the ACTIVE server. See `LogoutReason` for the two behaviors.
    @discardableResult
    func logout(reason: LogoutReason = .userInitiated) async -> LogoutOutcome {
        let active = currentActiveEntry
        // An expired session comes back through the login screen: keep what
        // followed it. (`.userInitiated` forgets the account below instead.)
        if reason == .sessionExpired { saveLeavingAccountSettings() }

        if reason == .userInitiated, let active {
            revokeSessionInBackground(for: active)
        }
        let signedOutUserId = active?.userId
        if reason == .userInitiated, let active, let signedOutUserId, !signedOutUserId.isEmpty {
            forgetAccountData(ServerRegistry.accountKey(serverId: active.id, userId: signedOutUserId))
        }

        // Keep the entry, drop its credentials: the card stays in the list ready
        // for a re-login. ONLY the active entry is touched, so a confirmed-invalid
        // session can never reach another server's token.
        if let active {
            clearSession(of: active)
            // A signed-out server's Home must not paint from disk on the next
            // sign-in — possibly someone else's (`HomeSnapshot`).
            HomeSnapshotStore.standard.clear(serverId: active.id)
        }

        keychain.clearAll()     // legacy mirror only — the registry survives (RULE)
        ExtensionSessionBridge.publish(
            serverURL: nil, accessToken: nil, userId: nil, maxContentAge: nil, pinnedCertificateSHA256: nil,
            localServerURL: nil, serverID: nil, localPinnedCertificateSHA256: nil, hidesSpoilers: nil
        )
        serverTransitionGeneration &+= 1
        isAuthenticated = false
        currentUserId = nil
        accessToken = nil
        currentUser = nil
        isAdministrator = false
        onSessionEnded()
        // A logout ends whatever add / re-login flow was pending: a stale
        // snapshot would otherwise drive the LoginScreen's "go back to the
        // server you came from" affordance toward a session that no longer exists.
        pendingRollbackServer = nil
        isAddingServer = false
        // …and any pending reconnection (`pendingSignInKey`).
        pendingSignInKey = nil

        switch reason {
        case .userInitiated:
            // Another account remembered on THIS server comes first: the
            // household member signing out of the living-room TV expects the
            // next profile, not another server.
            // Only an account that still holds a session can take over — in
            // free none does, and trying one would leave a pending sign-in
            // marker behind (cleared below anyway).
            if keepsAccountSessions, let active, let signedOutUserId,
               let stored = servers.first(where: { $0.id == active.id }),
               let next = ServerRegistry.nextAccount(after: signedOutUserId, in: stored), next.hasSession,
               await switchAccount(to: next.userId) == .switched {
                return .switchedAccount(name: next.username)
            }
            pendingSignInKey = nil
            if let active, let candidate = ServerRegistry.nextCandidate(after: active.id, in: servers) {
                if await switchTo(candidate) == .commit {
                    return .switchedTo(candidate)
                }
                // The hop didn't commit. `hasServer` / `serverURL` are left
                // pointing at the server we just signed out of, so the user
                // lands on its `LoginScreen` — the same place a session-expiry
                // logout leaves them, and the one screen that is correct for
                // every failure here (`.offline` mutates nothing, `.needsLogin`
                // already routed to the candidate's login, `.unreachable` never
                // touched the client — it validated off-client). Known, and
                // shared with the `.sessionExpired` path: the shared client keeps
                // the revoked token until LoginScreen's sign-in replaces it.
                return .signedOut
            }
            // Nothing left to hop to → `ServerSetupScreen`. The tokenless entry
            // stays in the registry so re-adding that server dedups onto it.
            activeServerId = nil
            persistRegistry()
            hasServer = false
            serverURL = nil
            serverInfo = nil
            return .signedOut
        case .sessionExpired:
            // `hasServer` + `serverURL` deliberately preserved so the user lands
            // on `LoginScreen` for the SAME server behind the "session expired"
            // toast instead of being bounced back to server setup. Other entries
            // are untouched.
            return .signedOut
        }
    }

    // MARK: - Multi-account (several accounts on one server)

    enum AccountSwitchResult: Sendable, Equatable {
        case switched
        /// Offline: nothing dialled, nothing changed.
        case offline
        /// The server refused the remembered token (or the account is unknown):
        /// the account is marked expired and must be reconnected.
        case needsLogin
        /// The server could not be asked: nothing destroyed, still on the
        /// current account.
        case unreachable
        /// The account carries a code that was not verified for this switch.
        case locked
    }

    /// The registry entry of the server the app is ON (never the MRU fallback).
    private var activeEntryIfAny: ServerEntry? {
        guard let activeServerId else { return nil }
        return servers.first { $0.id == activeServerId }
    }

    /// `serverId|userId` of the account the app is on — the key of every
    /// per-account setting. `nil` while signed out.
    var activeAccountKey: String? {
        guard let activeServerId, let currentUserId, !currentUserId.isEmpty else { return nil }
        return ServerRegistry.accountKey(serverId: activeServerId, userId: currentUserId)
    }

    /// Every menu-profile key still meaningful: each server's id (legacy,
    /// pre-multi-account profiles) and each remembered account's key.
    var knownMenuProfileIds: Set<String> {
        var ids = Set(servers.map(\.id))
        for entry in servers {
            for account in ServerRegistry.accounts(of: entry) {
                ids.insert(ServerRegistry.accountKey(serverId: entry.id, userId: account.userId))
            }
        }
        return ids
    }

    /// Whether opening `key` needs a code: the account's own, or — while the
    /// parental code is set — one because it is LESS restricted than the
    /// current account (the age cap follows the account). Checked by both the
    /// account and the server switch, here rather than in a screen.
    func requiresCode(forAccountKey key: String) -> Bool {
        if accountLockProvider(key) { return true }
        return requiresParentalCode(forAccountKey: key)
    }

    /// The parental half of `requiresCode`.
    private func requiresParentalCode(forAccountKey key: String) -> Bool {
        guard parentalLockProvider() else { return false }
        return AccountSettingsStore.isLessRestrictive(
            AccountSettingsStore.ageCap(for: key, defaults: settingsDefaults),
            than: settingsDefaults.integer(forKey: SettingsKey.privacyMaxContentAge)
        )
    }

    /// A SIGN-IN (not a switch: « Ajouter », Quick Connect, the login screen)
    /// never lifts the age cap while the parental code is set. A switch asks for
    /// a code when the target is less restricted (`switchAccount` → `.locked`);
    /// a sign-in has no such step — the account's Jellyfin password (or the
    /// lack of one, common at home) is not the parent's code — so the target's
    /// stored cap is clamped to the current one. The parent raises it again
    /// behind the parental gate in « Gérer les comptes ». (Final review, C1.)
    private func clampSignInAgeCap(forAccountKey key: String) {
        guard parentalLockProvider(),
              var snapshot = AccountSettingsStore.load(for: key, defaults: settingsDefaults) else { return }
        let current = settingsDefaults.integer(forKey: SettingsKey.privacyMaxContentAge)
        guard AccountSettingsStore.isLessRestrictive(snapshot.maxContentAge, than: current) else { return }
        snapshot.maxContentAge = current
        AccountSettingsStore.save(snapshot, for: key, defaults: settingsDefaults)
    }

    /// Saves the ACTIVE account's settings (age cap, accent, light / dark) under
    /// its key before an exit through the login screen (`beginAddServer`,
    /// `beginReLogin`, `logout(.sessionExpired)`), and at launch
    /// (`restoreSession`), where the globals are the truth and the snapshot is not. `applyActiveServer` saves
    /// the account it leaves through `swap`; the login-screen path cannot
    /// (`upsertActiveEntry` swaps from `nil`, the account being already gone),
    /// and an account never saved came back with whatever cap was current —
    /// a child's lifted by the parent (audit 2026-11-13, BUG-02).
    private func saveLeavingAccountSettings() {
        guard let key = activeAccountKey else { return }
        AccountSettingsStore.save(AccountSettingsStore.current(defaults: settingsDefaults), for: key, defaults: settingsDefaults)
    }

    /// Everything that followed an account leaving this device for good: its
    /// settings snapshot, its last known server cap, its search history, and —
    /// through the hook — its code.
    private func forgetAccountData(_ key: String) {
        AccountSettingsStore.remove(accountKey: key, defaults: settingsDefaults)
        LiveTvCapMemory.forget(key, defaults: settingsDefaults)
        SearchHistoryStore.clear(serverId: key)
        onAccountForgotten(key)
    }

    /// Sets the age cap of one account (« Gérer les comptes », behind the
    /// parental gate). The ACTIVE account's cap is applied at once, exactly as
    /// the Privacy screen's row does; another account's is stored in its
    /// snapshot and applies when it opens.
    func setAgeCap(_ age: Int, forAccountKey key: String) {
        if key == activeAccountKey {
            settingsDefaults.set(age, forKey: SettingsKey.privacyMaxContentAge)
            apiClient.applyContentRatingLimit(maxAge: age)
            republishExtensionSession()
            NotificationCenter.default.post(name: .cinemaxShouldRefreshCatalogue, object: nil)
            onAgeCapChanged()
        } else {
            var snapshot = AccountSettingsStore.load(for: key, defaults: settingsDefaults)
                ?? AccountSettingsStore.current(defaults: settingsDefaults)
            snapshot.maxContentAge = age
            AccountSettingsStore.save(snapshot, for: key, defaults: settingsDefaults)
        }
    }

    /// The age cap an account opens with (its own, else the current one).
    func ageCap(forAccountKey key: String) -> Int {
        key == activeAccountKey
            ? settingsDefaults.integer(forKey: SettingsKey.privacyMaxContentAge)
            : AccountSettingsStore.ageCap(for: key, defaults: settingsDefaults)
    }

    /// The accounts the switcher offers for the active server.
    var activeAccounts: [SavedAccount] {
        guard let entry = activeEntryIfAny else { return [] }
        return ServerRegistry.accounts(of: entry)
    }

    /// The active account's name: the server's, or the one remembered on this
    /// device until the server has answered.
    var activeAccountName: String? {
        currentUser?.name ?? activeAccounts.first { $0.userId == currentUserId }?.username
    }

    /// Whether this device keeps the session of every remembered account (Pro
    /// or founder) — a one-tap switch — or only the active one (free: every
    /// switch is a sign-in, spec 2026-10-20). THE free / Pro question of the
    /// account screens.
    var keepsAccountSessions: Bool { multiAccountProvider() }

    /// The account a sign-in is expected for, once a switch has passed the
    /// gate (`switchAccount` → `.needsLogin`): that sign-in completes a switch
    /// the parental check already allowed, so it keeps the account's own age
    /// cap instead of clamping it. Cleared by the sign-in, or by the screen
    /// when the sign-in is abandoned (`clearPendingSignIn`) — else a later
    /// plain « Ajouter » of that account would skip the clamp.
    private var pendingSignInKey: String?

    func clearPendingSignIn() { pendingSignInKey = nil }

    /// Switches to another account remembered on the active server. Pro: the
    /// token is validated OFF the shared client first (same rule as
    /// `switchTo`); free: past the gate (parental code, being online) the
    /// switch is a sign-in — `.needsLogin` — whatever token the account may
    /// still hold. A switch NEVER revokes anything.
    @discardableResult
    func switchAccount(to userId: String, unlocked: Bool = false) async -> AccountSwitchResult {
        guard let entry = activeEntryIfAny else { return .needsLogin }
        if userId == currentUserId, isAuthenticated { return .switched }
        let key = ServerRegistry.accountKey(serverId: entry.id, userId: userId)
        // Both tiers: a code already set (during a Pro period) keeps guarding
        // the account even in free — a Jellyfin account may have no password,
        // so the sign-in that follows is not always a check (security review
        // 2026-10-20). Only SETTING a code is Pro.
        if !unlocked, requiresCode(forAccountKey: key) {
            return .locked
        }
        guard isOnlineProvider() else { return .offline }
        guard keepsAccountSessions,
              let target = ServerRegistry.activating(userId: userId, in: entry),
              let token = target.accessToken, !token.isEmpty else {
            pendingSignInKey = key
            return .needsLogin
        }
        switch await sessionValidator(await routeURL(entry), token) {
        case .valid:
            expiredAccountIds.remove(key)
            await applyActiveServer(target)
            return .switched
        case .invalid:
            expiredAccountIds.insert(key)
            pendingSignInKey = key
            return .needsLogin
        case .indeterminate:
            return .unreachable
        }
    }

    /// Records a freshly authenticated account of the ACTIVE server and makes
    /// it active, through the same tail as every other transition
    /// (`applyActiveServer`: mirror, client, age cap, extensions, tier-1 reload).
    ///
    /// Pro (or founder): the previous account stays remembered with its
    /// session. Free: every OTHER account of the server keeps its place in the
    /// list but loses its session — token revoked and emptied
    /// (`droppingSession`), its settings kept — so a free device holds one
    /// session per server and never accumulates them (spec 2026-10-20).
    func addAccount(session: UserSession) async {
        guard let index = servers.firstIndex(where: { $0.id == activeServerId }) else {
            // No registered server to attach to (should not happen once signed
            // in) — fall back to the historical path.
            upsertActiveEntry(session: session)
            return
        }
        if !keepsAccountSessions {
            // Fold the active triple into the list, THEN make the incoming
            // account the triple before dropping the others: `upsert` (via
            // `applyActiveServer`) rebuilds the list from the stored triple,
            // and a stored old triple would bring its token back.
            var entry = servers[index]
            entry.savedAccounts = ServerRegistry.accounts(of: entry)
            entry.accessToken = session.accessToken
            entry.userId = session.userID
            entry.username = session.username
            for account in ServerRegistry.accounts(of: entry) where account.userId != session.userID && account.hasSession {
                revokeTokenInBackground(account.accessToken, on: entry.url)
                entry = ServerRegistry.droppingSession(userId: account.userId, in: entry)
            }
            servers[index] = entry
            persistRegistry()
        }
        var entry = servers[index]
        entry.accessToken = session.accessToken
        entry.userId = session.userID
        entry.username = session.username
        if !session.serverID.isEmpty { entry.serverID = session.serverID }
        let key = ServerRegistry.accountKey(serverId: entry.id, userId: session.userID)
        expiredAccountIds.remove(key)
        if pendingSignInKey != key { clampSignInAgeCap(forAccountKey: key) }
        pendingSignInKey = nil
        await applyActiveServer(entry)
    }

    /// Removes one account from this device and revokes its token. Removing the
    /// ACTIVE account is a sign-out (`logout(.userInitiated)`), which moves on
    /// to another remembered account when there is one.
    @discardableResult
    func removeAccount(userId: String) async -> LogoutOutcome? {
        if userId == currentUserId {
            return await logout(reason: .userInitiated)
        }
        guard let index = servers.firstIndex(where: { $0.id == activeServerId }) else { return nil }
        if let account = ServerRegistry.accounts(of: servers[index]).first(where: { $0.userId == userId }) {
            revokeTokenInBackground(account.accessToken, on: servers[index].url)
        }
        let key = ServerRegistry.accountKey(serverId: servers[index].id, userId: userId)
        servers[index] = ServerRegistry.forgetting(userId: userId, in: servers[index])
        expiredAccountIds.remove(key)
        persistRegistry()
        // What followed this account leaves with it (its menu profile is pruned
        // at the next activation, being no longer in `knownMenuProfileIds`).
        forgetAccountData(key)
        return nil
    }

    /// Strips credentials from one entry, keeping the entry itself.
    private func clearSession(of entry: ServerEntry) {
        guard let index = servers.firstIndex(where: { $0.id == entry.id }) else { return }
        // The account leaves the remembered list too: a signed-out (or
        // server-revoked) token must never linger where the switcher can offer
        // it or a later sign-in can resurrect it.
        if let userId = servers[index].userId, !userId.isEmpty {
            servers[index] = ServerRegistry.forgetting(userId: userId, in: servers[index])
        }
        servers[index].accessToken = nil
        servers[index].userId = nil
        servers[index].username = nil
        persistRegistry()
    }

    /// Fire-and-forget server-side revocation. Deliberately not awaited: the
    /// local entry is dropped either way, and a dead server must not freeze the
    /// UI for the request timeout. Standalone helper — never the shared client.
    private func revokeSessionInBackground(for entry: ServerEntry) {
        guard let token = entry.accessToken, !token.isEmpty else { return }
        revokeTokenInBackground(token, on: entry.url)
    }

    /// Revokes exactly one token. Never on a plain switch: tokens of the
    /// accounts remembered on this device coexist on purpose.
    private func revokeTokenInBackground(_ token: String, on url: URL) {
        guard !token.isEmpty, isOnlineProvider() else { return }
        let revoker = sessionRevoker
        Task.detached(priority: .utility) {
            await revoker(url, token)
        }
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        values.compactMap { $0 }.first { !$0.isEmpty }
    }

    /// Confirm-before-logout. A single ambiguous 401 from a hot path (or a
    /// cold-wake socket) no longer tears the session down: we silently re-check
    /// the token against the server (`validateSession` → `GET /Users/Me`) with a
    /// small bounded retry, and only `logout()` on a server-CONFIRMED `.invalid`.
    /// This is a pure app↔server network check — no popup, no user question.
    ///
    /// Invoked from the lazy `.cinemaxSessionExpired` notification AND the
    /// foreground re-validation (scenePhase `.active` after a long background).
    /// Debounced so concurrent triggers collapse into one probe.
    func handlePossibleSessionExpiry() async {
        guard isAuthenticated else { return }
        guard !sessionRevalidationInFlight else { return }
        sessionRevalidationInFlight = true
        defer { sessionRevalidationInFlight = false }

        // Offline → never log out. We can't prove the token is bad, and the
        // user has every right to turn their box/network off.
        guard isOnlineProvider() else { return }

        // A cold-wake network stack often needs a beat: retry briefly before
        // trusting an `.indeterminate`. 3 attempts at 0 / 0.4s / 0.8s.
        let backoffMs: [UInt64] = [0, 400, 800]
        for (attempt, delay) in backoffMs.enumerated() {
            if delay > 0 { try? await Task.sleep(nanoseconds: delay * 1_000_000) }
            guard isAuthenticated, isOnlineProvider() else { return }
            switch await apiClient.validateSession() {
            case .valid:
                // Token still good — the 401 was spurious (cold-wake socket,
                // race). Opportunistically refresh the user + extension session.
                await refreshCurrentUser()
                return
            case .invalid:
                // Server-confirmed revocation — the one correct logout path.
                // `.sessionExpired` keeps `hasServer`/`serverURL` so the user
                // lands on this server's LoginScreen, never auto-hops to another
                // server, and never touches another entry's token.
                await logout(reason: .sessionExpired)
                NotificationCenter.default.post(name: .cinemaxSessionConfirmedInvalid, object: nil)
                return
            case .indeterminate:
                if attempt == backoffMs.count - 1 { return }   // out of retries → keep session
                continue
            }
        }
    }
}
