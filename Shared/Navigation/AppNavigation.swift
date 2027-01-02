import SwiftUI
import CinemaxKit
import Nuke
import OSLog
import JellyfinAPI

// `AppState` lives in `AppState.swift` (extracted 2026-09-22, audit Q8).

struct AppNavigation: View {
    /// SwiftUI may recreate the root `AppNavigation` struct on scene events,
    /// and every recreation re-evaluates the `@State` initial-value
    /// expressions — then discards the results (`@State` keeps the first
    /// instance). For these three stores that's not just wasted work:
    /// `NetworkMonitor` starts a long-lived `NWPathMonitor` (a throwaway
    /// second one would leak a system-level path monitor), `MenuConfigStore`
    /// synchronously reads + decodes the persisted menu entries on the main
    /// thread, and `AppState` owns the shared API client + auth state. Guarded
    /// statics make the initial values process-singletons (same rationale as
    /// `configurePipeline`). The cheap stores (`ThemeManager`, etc.) stay
    /// inline — rebuilding them costs nothing.
    ///
    /// `sharedAppState` is deliberately not `private`: an App Intent runs
    /// outside the view hierarchy and has no environment to read from, so it
    /// reaches this instance directly to post its pending navigation. Any other
    /// access point would be a *second* `AppState` — a separate API client and
    /// auth state that the UI would never observe.
    static let sharedAppState = AppState()
    private static let sharedNetworkMonitor = NetworkMonitor()
    private static let sharedMenuConfig = MenuConfigStore()
    /// Who sees Live TV (the « TV » tab) and its channel list — a process
    /// singleton: the session's confirmation lives in memory only (R1), so a
    /// scene-struct recreation must not forget it and pull the tab.
    private static let sharedLiveTv = LiveTvStore()
    /// Owns the inbound remote-control socket. A process singleton for the same
    /// reason as the three above — scene-event struct recreation must not open a
    /// second `/socket` connection, which the server would treat as the same
    /// session and feed duplicate commands.
    private static let sharedRemoteControl = RemoteControlListener()
    /// Owns the parental-controls lock. A process singleton for two reasons:
    /// it reads the Keychain at `init` (a synchronous `securityd` XPC hop on the
    /// main actor, the same cost that puts `MenuConfigStore` in this set), and
    /// its `isUnlocked` flag is session state — a scene-event recreation would
    /// either re-open a gate the parent had closed or drop an unlock they are
    /// mid-way through using. See the RULE on `ParentalLockController`.
    static let sharedParentalLock = ParentalLockController()
    /// Seasonal themes — a process singleton like the stores above, so a
    /// scene-struct recreation never re-reads the defaults. Forcing Halloween
    /// at any date is the Pro's (lot C): the controller asks the gate itself,
    /// from init — the root's `onChange` below re-evaluates on a tier change.
    private static let sharedSeasonal = SeasonalThemeController(
        allowsForcedSeason: { sharedProAccess.allows(.seasonalAllYear) }
    )
    /// Free / Pro — a process singleton like the stores above: its `init`
    /// reads the defaults AND the iCloud key-value store and starts listening
    /// for iCloud's external changes, none of which a scene-struct recreation
    /// may repeat. Read through `ProFeatureGate` (`Shared/Entitlements/CLAUDE.md`).
    private static let sharedEntitlements = EntitlementStore()
    /// Early adopters (installed before the Pro): a process singleton — its
    /// `init` reads the Keychain cache. The founders' grant, via `ProFeatureGate`.
    private static let sharedEarlyAdopter = EarlyAdopterService()
    /// The gate sites' one entry point and the root's contextual Pro sheet
    /// (lot B). Not `private`, for the same reason as `sharedAppState`: an App
    /// Intent has no environment and must ask THIS instance — built from the
    /// two stores above, so it answers before any view exists.
    static let sharedProAccess = ProFeatureAccess(entitlements: sharedEntitlements, earlyAdopter: sharedEarlyAdopter)
    /// The Pro purchase (StoreKit 2): a process singleton — it listens to
    /// `Transaction.updates` for the life of the process, which a scene-struct
    /// recreation must not start twice.
    private static let sharedProStore = ProStore(entitlements: sharedEntitlements)
    /// The per-account codes (multi-account) — a process singleton: it caches
    /// what it has read from the Keychain, per account.
    static let sharedAccountLocks = AccountLockStore()
    /// The active account's Seerr identity — a process singleton: every Seerr
    /// surface reads it at render, and its generation token is what keeps an
    /// answer for one profile off the next profile's screen. Not `private`, for
    /// the same reason as `sharedProAccess`. See `Shared/Seerr/SeerrSession.swift`.
    static let sharedSeerrSession = SeerrSession()

    @State private var appState = AppNavigation.sharedAppState
    @State private var themeManager = ThemeManager()
    @State private var loc = LocalizationManager()
    @State private var toasts = ToastCenter()
    @State private var network = AppNavigation.sharedNetworkMonitor
    @State private var menuConfig = AppNavigation.sharedMenuConfig
    @State private var liveTv = Self.sharedLiveTv
    @State private var parentalLock = AppNavigation.sharedParentalLock
    @State private var seasonal = Self.sharedSeasonal
    @State private var entitlements = Self.sharedEntitlements
    @State private var earlyAdopter = Self.sharedEarlyAdopter
    @State private var proStore = Self.sharedProStore
    @State private var proAccess = Self.sharedProAccess
    @State private var accountLocks = Self.sharedAccountLocks
    @State private var seerr = Self.sharedSeerrSession
    /// Read straight off the static rather than through `@State`: nothing here
    /// observes it (it publishes into `AppState` / `ToastCenter` instead), so a
    /// property wrapper would only add semantics without a purpose.
    private var remoteControl: RemoteControlListener { Self.sharedRemoteControl }
    /// The route owner (LAN first). A process singleton read directly, not
    /// `@State` and not injected: views read `ServerRouteController.shared`.
    private let serverRoute = ServerRouteController.shared
    @State private var playlistPresenter = AddToPlaylistPresenter()
    @State private var seerrRequests = SeerrRequestPresenter()
    @State private var cardActions = CardActionPresenter(access: Self.sharedProAccess)
    @State private var settingsNav = SettingsNavCoordinator()
    @State private var hasCheckedSession = false
    /// tvOS « Qui regarde ? » at launch (multi-account) — decided once, right
    /// after the session is restored, and shown BEFORE « Quoi de neuf ».
    @State private var showWhoIsWatching = false
    @AppStorage(SettingsKey.accountsAskOnLaunch) private var accountsAskOnLaunch = SettingsKey.Default.accountsAskOnLaunch
    /// Deliberately NOT one of the process singletons above: it holds two
    /// `UserDefaults` reads and a throttled network hop, so a scene-event
    /// recreation costs nothing — and the standing offer is re-derived from
    /// the stored release rather than held in memory.
    @State private var updateChecker = AppUpdateChecker()
    #if os(iOS)
    /// Not a process singleton either, same reason: three `UserDefaults` reads,
    /// and the count it keeps lives in storage, not in memory.
    @State private var reviewPrompt = ReviewPromptTracker()
    #endif
    /// The « Quoi de neuf » pages this launch owes the user; empty when it owes
    /// none. Filled once by the `.task` below, cleared by `finishWhatsNew()`.
    @State private var whatsNewPages: [WhatsNewPage] = []
    /// `isFirstRun` of a launch whose reel waits for « Qui regarde ? »
    /// (tvOS): decided by `decidePendingWhatsNew` once a profile is chosen.
    @State private var pendingWhatsNewFirstRun: Bool?
    /// The stamps the reel on screen writes when it closes (the account it
    /// was decided for included).
    @State private var whatsNewOwedStamps: WhatsNewAccountOffers.OwedStamps?
    /// One decision at a time: a trigger arriving while one runs (a sign-in
    /// right after the account switch that started it) asks for one more run.
    @State private var whatsNewDeciding = false
    @State private var whatsNewDecisionRequested = false
    /// `bootstrap()` has taken `isFirstRun`: until then an account change
    /// (the session restore moving `activeAccountKey`) owes no decision —
    /// the launch's own, after « Qui regarde ? », is the one that counts.
    @State private var whatsNewLaunchTaken = false
    /// An owed decision arrived while a reel was up: it runs when the reel
    /// closes, not at the next foreground (fix round 1, M2).
    @State private var whatsNewDecisionAfterReel = false
    /// The reel on screen carries the install's own pages: its last page may
    /// invite to rate the app; a profile's short reel never does (M6).
    @State private var whatsNewOffersRating = false
    /// Empty string = never stamped. See the key's own note: absent is NOT
    /// "first run" — it is also every install upgrading from a build that
    /// predates the reel, which is exactly who it exists for.
    @AppStorage(SettingsKey.whatsNewLastSeenVersion) private var whatsNewLastSeen: String = ""
    /// When the app last entered the background — drives Part E foreground
    /// re-validation (only after a long gap, e.g. overnight standby).
    @State private var lastBackgroundedAt: Date?
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage(SettingsKey.motionEffects) private var motionEffects: Bool = SettingsKey.Default.motionEffects
    /// The system's Reduce Motion. Combined with the app toggle into the ONE
    /// value the whole tree reads (`\.motionEffectsEnabled`), so turning it on in
    /// iOS / tvOS Settings stops the hero carousel, the Ken Burns drift and every
    /// pulse without touching the app's own switch.
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// Drives `RemoteControlListener`. Read here rather than inside the listener
    /// so flipping the toggle in Settings re-runs `onChange` and withdraws (or
    /// re-publishes) the capability declaration immediately.
    @AppStorage(SettingsKey.remoteControlEnabled) private var remoteControlEnabled: Bool = SettingsKey.Default.remoteControlEnabled
    /// Whether the first-run introduction has been finished, skipped, or made
    /// moot by a launch that already knew a server. Read ONLY through
    /// `OnboardingPolicy` — see its two decisions.
    @AppStorage(SettingsKey.onboardingSeen) private var onboardingSeen: Bool = SettingsKey.Default.onboardingSeen

    /// SwiftUI may recreate the root `AppNavigation` struct on scene events;
    /// guard the one-time `ImagePipeline.shared` replacement so we don't throw
    /// away the in-memory `ImageCache` (and orphan in-flight decodes) on every
    /// recreation.
    ///
    /// The in-memory cost limit is 256 MB: tvOS 4K backdrops decode to 4–8 MB
    /// each, and too few of them evicts mid-render when scrolling library /
    /// detail screens. Nuke's own default is higher: 15 % of the device's
    /// memory, 768 MB at most.
    private static let configurePipeline: Void = {
        var config = ImagePipeline.Configuration.withDataCache(
            name: "com.cinemax.images",
            sizeLimit: 500 * 1024 * 1024 // 500 MB disk cache
        )
        let memoryCache = ImageCache()
        memoryCache.costLimit = 256 * 1024 * 1024 // 256 MB decoded images
        config.imageCache = memoryCache
        // The app shows stills only: skip reading every frame's delay of an
        // animated image (`CinemaLazyImage` draws the first one).
        config.isAnimatedImageParsingEnabled = false
        // Nuke 14's default, the system's decoder, yields slightly different
        // pixels, and 24-bit ones for some JPEGs, which `HeroTextTone.average`
        // cannot always read: the heroes' text and logo are judged on them.
        config.isUsingPrepareForDisplay = false
        // Posters and backdrops come from the same server as everything else, so
        // they need the same explicit certificate approval — otherwise a
        // self-signed server would sign in and browse with every image blank.
        // The existing `DataLoader` is MUTATED and WRAPPED, never rebuilt: `withDataCache`
        // above already configured its session (notably `urlCache`), and a fresh
        // `DataLoader()` would silently restore Nuke's default HTTP cache on top
        // of the 500 MB data cache. Nuke's own documentation prescribes exactly
        // this line for handling authentication challenges.
        (config.dataLoader as? DataLoader)?.delegate = ServerTrustDelegate.shared
        // Image URLs and cache keys stay on the identity URL; the wrapper swaps
        // the base to the LAN dial URL at load time (`ImageRouteTable`). It
        // wraps the SAME mutated loader, so the pin delegate keeps answering.
        config.dataLoader = RoutedImageDataLoader(wrapping: config.dataLoader)
        ImagePipeline.shared = ImagePipeline(configuration: config)
    }()

    #if os(iOS)
    /// MetricKit subscription, once per process for the same reason as
    /// `configurePipeline`: scene events recreate this struct. iOS only — every
    /// MetricKit class is `API_UNAVAILABLE(tvos)`. See `MetricKitSubscriber`.
    private static let registerMetricKit: Void = {
        MetricKitSubscriber.register()
    }()
    #endif

    /// Once per process — see `AppLanguage.settleStoredLanguage`.
    private static let settleLanguage: Void = AppLanguage.settleStoredLanguage()

    /// Once per process — see `RetiredSettings`.
    private static let clearRetiredSettings: Void = RetiredSettings.clear(in: .standard)

    init() {
        _ = Self.configurePipeline
        // Before anything renders: a fresh install takes the device's
        // language, an upgraded one keeps the French it has been reading
        // (offered its device's language in « Quoi de neuf » instead).
        _ = Self.settleLanguage
        _ = Self.clearRetiredSettings
        #if os(iOS)
        _ = Self.registerMetricKit
        #endif
    }

    /// Decides the launch reel — only for a signed-in session whose menu is
    /// loaded. Its menu pages read the account's menu and Live TV, so it
    /// waits — bounded (`WhatsNewLaunchWait.timeout`) — for that menu and,
    /// when a « TV » page is a candidate, for Live TV's first answer: unknown
    /// is never read as « no Live TV ». Signed out (at launch or during the
    /// wait) it decides nothing and stamps nothing: the decision is owed
    /// (`pendingWhatsNewFirstRun`) and runs again at sign-in. On a timeout
    /// (offline, slow server) it decides as it can; the pager still adds the
    /// « TV » page if the answer lands while the reel is open. A reel decided
    /// while a player, another modal or the update alert is up is not shown
    /// over it: owed again, to the next foreground or launch, never stamped.
    /// A method, not `body` (type-checker limit).
    private func decideWhatsNew(isFirstRun: Bool) async {
        let installedVersion = AppUpdateChecker.installedVersion
        let defaults = UserDefaults.standard
        // The account this decision is for, read ONCE (fix round 1, M1): the
        // candidates, the wait and the stamps all use it. If another account
        // comes on during the wait, this decision is dropped — the account
        // change owes its own.
        let account = appState.activeAccountKey ?? appState.activeServerId
        let liveTvOwed = account.map { WhatsNewAccountOffers.liveTvOwed(for: $0, in: defaults) } ?? false
        // The install's pages AND the menu offers that account still owes
        // (owner, 02/12: once per profile) — a « TV » page among either makes
        // the launch wait for Live TV's answer.
        let candidates = WhatsNewCatalogue.pages(
            since: (whatsNewLastSeen.isEmpty ? nil : whatsNewLastSeen).flatMap(ServerVersion.init),
            upTo: installedVersion ?? ServerVersion(0, 0, 0))
            + WhatsNewAccountOffers.owedPages(
                accountStamp: account.flatMap { WhatsNewAccountOffers.stamp(for: $0, in: defaults) },
                baseline: WhatsNewAccountOffers.baseline(in: defaults), installed: installedVersion,
                liveTvOwed: liveTvOwed)
        let deadline = ContinuousClock.now + WhatsNewLaunchWait.timeout
        waiting: while true {
            guard (appState.activeAccountKey ?? appState.activeServerId) == account else { return }
            let menuMatches = menuConfig.activeProfileId == account
            switch WhatsNewLaunchWait.step(
                isFirstRun: isFirstRun, pages: candidates, isAuthenticated: appState.isAuthenticated,
                menuProfileMatches: menuMatches, liveTvStatus: liveTv.status
            ) {
            case .defer:
                pendingWhatsNewFirstRun = isFirstRun
                return
            case .decide:
                break waiting
            case .wait:
                guard ContinuousClock.now < deadline else {
                    // Never decided against a menu that is not the account's.
                    if !menuMatches { pendingWhatsNewFirstRun = isFirstRun; return }
                    break waiting
                }
                do {
                    try await Task.sleep(for: WhatsNewLaunchWait.pollInterval)
                } catch {
                    // Cancelled: no spin, no decision — still owed.
                    pendingWhatsNewFirstRun = isFirstRun
                    return
                }
            }
        }
        guard (appState.activeAccountKey ?? appState.activeServerId) == account else { return }
        let signedIn = appState.isAuthenticated && account != nil
        // The menu pages are kept UNRESOLVED for the pager, which reads the
        // menu live; the strict reading only decides whether there is a reel
        // at all, so it is never empty.
        let decision = WhatsNewAccountOffers.decide(
            lastSeenVersion: whatsNewLastSeen.isEmpty ? nil : whatsNewLastSeen,
            accountStamp: account.flatMap { WhatsNewAccountOffers.stamp(for: $0, in: defaults) },
            baseline: WhatsNewAccountOffers.baseline(in: defaults),
            installed: installedVersion,
            isFirstRun: isFirstRun,
            isSignedIn: signedIn,
            liveTvOwed: liveTvOwed,
            liveTvKnown: liveTv.status != .unknown,
            resolveInstall: { [loc] pages in
                WhatsNewCatalogue.resolvingOffers(
                    pages, appLanguage: loc.languageCode, preferredLanguages: AppLanguage.deviceLanguages())
            },
            resolveMenu: { [menuConfig] pages in WhatsNewMenuOffers.resolving(pages, menu: menuConfig.whatsNewSnapshot) }
        )
        if decision.setsBaseline, let stamp = WhatsNewPolicy.stamp(installed: installedVersion) {
            WhatsNewAccountOffers.setBaselineIfAbsent(stamp, in: defaults)
        }
        let stamps = WhatsNewAccountOffers.OwedStamps(
            install: decision.stampsInstall, account: signedIn ? account : nil,
            stampsAccount: decision.stampsAccount, liveTvStillOwed: decision.liveTvStillOwed)
        if decision.pages.isEmpty {
            // A genuine first run, a version shipping no pages at all, or
            // nothing that applies to this menu: stamped at once. Moving the
            // stamp is what stops the NEXT version's launch handing the user
            // everything accumulated since.
            writeWhatsNewStamps(stamps)
        } else {
            await presentWhatsNew(decision.pages, stamps: stamps, offersRating: decision.offersRating,
                                  isFirstRun: isFirstRun)
        }
    }

    /// The one writer of both stamps — the install's version, and the
    /// account's menu offers (`WhatsNewAccountOffers`).
    private func writeWhatsNewStamps(_ stamps: WhatsNewAccountOffers.OwedStamps) {
        guard let stamp = WhatsNewPolicy.stamp(installed: AppUpdateChecker.installedVersion) else { return }
        if stamps.install { whatsNewLastSeen = stamp }
        guard let account = stamps.account else { return }
        if stamps.stampsAccount { WhatsNewAccountOffers.setStamp(stamp, for: account, in: .standard) }
        WhatsNewAccountOffers.setLiveTvOwed(stamps.liveTvStillOwed, for: account, in: .standard)
        // A « TV » offer held back against an unknown Live TV status is
        // decided again at the next decision point (foreground, launch,
        // switch back) — never in a loop: nothing here starts a decision.
        if stamps.liveTvStillOwed, pendingWhatsNewFirstRun == nil { pendingWhatsNewFirstRun = false }
    }

    /// Shows a decided reel once the main window is free — no player, sheet,
    /// cover or update alert in the way — polled for up to
    /// `WhatsNewLaunchWait.presentationGrace`: « Qui regarde ? » is still
    /// reported presented while it slides out, a sign-in sheet while it
    /// closes, an update alert for the instant « Plus tard » takes. Still in
    /// the way at the deadline: owed to the next foreground (or launch),
    /// never stamped, never shown over it.
    private func presentWhatsNew(
        _ pages: [WhatsNewPage], stamps: WhatsNewAccountOffers.OwedStamps, offersRating: Bool, isFirstRun: Bool
    ) async {
        let deadline = ContinuousClock.now + WhatsNewLaunchWait.presentationGrace
        while true {
            switch WhatsNewLaunchWait.presentationStep(
                mayPresent: WhatsNewLaunchWait.mayPresent(
                    otherPresentationUp: PlayerPresentation.isPresentingOverMainWindow,
                    updateAlertUp: updateChecker.decision != .none),
                deadlinePassed: ContinuousClock.now >= deadline
            ) {
            case .decide:
                whatsNewOwedStamps = stamps
                whatsNewOffersRating = offersRating
                whatsNewPages = pages
                return
            case .defer:
                pendingWhatsNewFirstRun = isFirstRun
                return
            case .wait:
                do {
                    try await Task.sleep(for: WhatsNewLaunchWait.pollInterval)
                } catch {
                    pendingWhatsNewFirstRun = isFirstRun
                    return
                }
            }
        }
    }

    /// A reel decision still owed — held back by « Qui regarde ? », a
    /// signed-out launch, a presentation in the way, or an account switched
    /// to — runs now, once: from the picker's completion, a sign-in, an
    /// account change and a return to the foreground. Never while a reel is
    /// up; while a decision runs, it asks for one more run after it.
    private func decidePendingWhatsNew() {
        guard !showWhoIsWatching, let isFirstRun = pendingWhatsNewFirstRun else { return }
        // A reel is up: run it when that reel closes (M2).
        guard whatsNewPages.isEmpty else { whatsNewDecisionAfterReel = true; return }
        guard !whatsNewDeciding else { whatsNewDecisionRequested = true; return }
        pendingWhatsNewFirstRun = nil
        runWhatsNewDecision(isFirstRun: isFirstRun)
    }

    private func runWhatsNewDecision(isFirstRun: Bool) {
        whatsNewDeciding = true
        Task {
            await decideWhatsNew(isFirstRun: isFirstRun)
            whatsNewDeciding = false
            if whatsNewDecisionRequested {
                whatsNewDecisionRequested = false
                decidePendingWhatsNew()
            }
        }
    }

    /// Records that the reel has been seen — the install's version and the
    /// account it was decided for — and closes it. ONE writer for both exits
    /// — the reel finishing and the cover being dismissed — so the two can
    /// never disagree about the stamps.
    private func finishWhatsNew() {
        if let stamps = whatsNewOwedStamps { writeWhatsNewStamps(stamps) }
        whatsNewOwedStamps = nil
        whatsNewPages = []
        if whatsNewDecisionAfterReel {
            whatsNewDecisionAfterReel = false
            decidePendingWhatsNew()
        }
    }

    // MARK: Seerr arrival message

    /// Held from the start of the process until the launch knows who is
    /// watching (`SeerrArrivalGate`). A process singleton: released once, it
    /// stays released whatever happens to this struct.
    static let arrivalGate = SeerrArrivalGate()

    private static var isTVOS: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    /// The launch decided who is watching: the arrival check held back
    /// meanwhile runs now, once.
    private func releaseArrivals() {
        guard Self.arrivalGate.release() else { return }
        Task { [seerr, appState, toasts, loc, settingsNav] in
            await Self.checkArrivals(
                seerr: seerr, appState: appState, toasts: toasts, loc: loc, settingsNav: settingsNav)
        }
    }

    /// One arrival check, its toast shown. « Voir » closes whatever is open
    /// over the tabs first, as for a deep link: the Settings tab is underneath.
    private static func checkArrivals(
        seerr: SeerrSession, appState: AppState, toasts: ToastCenter, loc: LocalizationManager,
        settingsNav: SettingsNavCoordinator
    ) async {
        let arrival = await SeerrArrivalWatcher.check(
            session: seerr, appState: appState, defaults: .standard, loc: loc,
            openRequests: {
                PlayerPresentation.dismissPresentations {
                    SeerrArrivalWatcher.openRequests(appState: appState, settingsNav: settingsNav)
                }
            })
        if let arrival { toasts.show(arrival) }
    }

    /// The root `.task`: wiring, session restore, the launch decisions. A
    /// method rather than the closure itself — a closure body is type-checked
    /// WITH the root `body` expression, which is already at the type
    /// checker's limit (C1, PR #330; see `SeerrRootWiring`).
    private func bootstrap() async {
        // The Pro purchase: listen to `Transaction.updates` (an « Ask to
        // Buy » approval or a refund that arrived while the app was closed
        // is delivered there) and reconcile with StoreKit's current
        // entitlements — a local cache, no network, no account prompt.
        proStore.start()
        // Let the confirm-before-logout coordinator see real connectivity.
        // Captured strongly: `NetworkMonitor` and `AppState` are both process
        // singletons, so there is no lifetime to protect — and a `weak`
        // capture here was ineffective anyway, the enclosing `.task` already
        // holding `network` strongly (Swift 6.4 warns about exactly that).
        appState.isOnlineProvider = { [network] in network.isOnline }
        // Multi-account: remembering several accounts is a Pro feature
        // (open to everyone until the Pro launches — `ProFeatureGate`); a
        // protected profile, or one less restricted than the current one
        // while a parental code is set, needs a code (`AppState.switchAccount`).
        appState.multiAccountProvider = { [proAccess] in
            proAccess.allows(.memorizedAccounts)
        }
        appState.accountLockProvider = { [accountLocks] key in accountLocks.hasLock(key) }
        appState.parentalLockProvider = { [parentalLock] in parentalLock.isEnabled }
        appState.onAccountForgotten = { [accountLocks, seerr] key in
            accountLocks.remove(key: key)
            // Its Seerr session cookie goes with it.
            seerr.forgetAccount(key)
            // …and its « Quoi de neuf » offer stamp / owed « TV » offer.
            WhatsNewAccountOffers.forget(key, in: .standard)
        }
        // A removed server's Seerr API key (per device, per server) too.
        appState.onServerForgotten = { [seerr] serverId in seerr.forgetServer(serverId) }
        // Every `refreshCurrentUser` (sign-in, switch, restore, foreground,
        // `UserUpdated`) re-reads the account's Seerr configuration and
        // identity. Wired BEFORE `restoreSession`, whose background task
        // runs the cold launch's first refresh. The session and the app
        // state are process singletons, the three others this root's own
        // `@State`: captured strongly, nothing to protect.
        // Once that reload has settled, the arrival message: launch and
        // every return from the background both come through here
        // (`refreshCurrentUser`, directly or after a re-validation) —
        // unless the launch has not yet decided who is watching
        // (`arrivalGate`, released below).
        appState.onCurrentUserRefreshed = { [seerr, liveTv, menuConfig, appState, toasts, loc, settingsNav] in
            // The freshly read policy says who manages Live TV (the menu
            // editor's « TV » row), at once.
            LiveTvMenuLink.syncCanManage(menuConfig, appState: appState)
            // …and the server's cap, at once (no request): « TV » goes now for
            // a capped account, without waiting for the refresh's hop; the
            // read also updates the account's last known cap.
            liveTv.applyKnownCap(using: appState)
            // Live TV re-reads the freshly read policy (`maxParentalRating`
            // included) and the channel list — in its own task, so a slow
            // Seerr never holds the tab back.
            Task { await liveTv.refresh(using: appState) }
            Task {
                await seerr.reload(appState: appState, isRoutine: true)
                // The Réglages bubble (requests waiting + reports open):
                // re-read at launch and on every return, side by side with the
                // arrival check (independent reads).
                async let bubble: Void = seerr.refreshBadgeCounts()
                if Self.arrivalGate.admit() {
                    await Self.checkArrivals(
                        seerr: seerr, appState: appState, toasts: toasts, loc: loc, settingsNav: settingsNav)
                }
                await bubble
            }
        }
        // Lifting the active account's age cap brings Seerr back at once —
        // and Live TV (a cap hides it, R4; setting one hides it at once).
        appState.onAgeCapChanged = { [seerr, liveTv, appState] in
            Task { await seerr.reload(appState: appState) }
            // A cap set here is known at once (no request): « TV » goes now.
            liveTv.applyKnownCap(using: appState)
            Task { await liveTv.refresh(using: appState) }
        }
        // « TV » in the bar follows Live TV's status: availability (the
        // default bar of an Apple TV gains it, a custom menu offers its row)
        // and the cap (a requested « TV » is hidden from a capped profile,
        // R4) — `MenuTabPolicy`. Seeded at once: `bootstrap` can re-run with
        // the store already answered.
        LiveTvMenuLink.connect(liveTv, to: menuConfig)
        // The account the app is on RIGHT NOW: between `applyActiveServer`
        // and the reset, the session serves nothing of the previous one.
        seerr.activeAccountKeyProvider = { [appState] in appState.activeAccountKey }
        // Seerr requests are a Pro feature: no Seerr call without it. Wired
        // before `restoreSession`, whose refresh runs the first reload.
        seerr.proAllowsProvider = { [proAccess] in proAccess.allows(.requests) }
        // The language rides every request as `Accept-Language` (Jellyfin
        // 12.0 localizes the media-stream titles the track pickers print
        // from it; 10.x ignores it). Recorded BEFORE `restoreSession` builds
        // the client, so the first authenticated request already carries
        // it; `onChange(of: loc.languageCode)` below keeps it current.
        appState.apiClient.setPreferredLanguage(loc.languageCode)
        seerr.setLanguage(loc.languageCode)
        // The route owner (LAN first): wired BEFORE `restoreSession`, whose
        // background task awaits `prepareRoute` ahead of its first request
        // (scheduled synchronously: Home and the views wait for it too).
        // Process singletons on both ends: captured strongly.
        serverRoute.attach(appState: appState, reach: { [network] in network.reach })
        network.onPathChange = { [serverRoute, seerr, appState] in
            serverRoute.pathChanged()
            // A Seerr that did not answer on the last network is asked again.
            Task { await seerr.networkChanged(appState: appState) }
        }
        appState.apiClient.setOnServerOutcome { wasThere in
            Task { @MainActor in
                if wasThere {
                    ServerAbsence.shared.requestAnswered()
                } else {
                    ServerAbsence.shared.requestFailed()
                }
            }
        }
        ServerAbsence.shared.announceRefusal = { [toasts, loc] in
            toasts.error(loc.localized(ServerAbsence.refusalKey(isOffline: ServerAbsence.shared.isOffline)))
        }
        appState.prepareRoute = { [serverRoute] in serverRoute.scheduleLaunchEvaluation() }
        appState.onClientRepointed = { [serverRoute] in
            Task { await serverRoute.evaluate(.serverChange) }
        }
        appState.routeURL = { [serverRoute] entry in await serverRoute.dialURL(for: entry) }
        appState.onLocalAddressChanged = { [serverRoute] in
            Task { await serverRoute.evaluate(.addressChanged) }
        }
        await appState.restoreSession()
        // The restored account's cap is known without the network (the
        // device cap; the server's arrives with the user record): applied
        // in this slice, before the bar first renders below, so a requested
        // « TV » never shows to a capped profile (R4). Same slice: who manages.
        liveTv.applyKnownCap(using: appState)
        LiveTvMenuLink.syncCanManage(menuConfig, appState: appState)
        // An install that already knows a server is not a first run whatever
        // the flag says — it upgraded from a version without onboarding.
        // Latching here is what keeps that user out for good: without it,
        // deleting their last server from the list would empty the registry
        // and the gate above would greet them as a newcomer.
        if OnboardingPolicy.shouldStampSeen(
            hasRegisteredServer: !appState.servers.isEmpty,
            hasServer: appState.hasServer
        ) {
            onboardingSeen = true
        }
        hasCheckedSession = true
        // The living-room picker: only with several remembered accounts to
        // choose from, and only when the household asked for it (tvOS).
        // Decided from its inputs here, never from `showWhoIsWatching`'s
        // timing: Seerr's arrival message waits on the same answer — the
        // session restored is the PREVIOUS profile's, and its arrival must
        // not be toasted (nor its seen set spent) over the picker.
        let picksProfile = AccountSwitchFlow.showsLaunchPicker(
            isTVOS: Self.isTVOS, isAuthenticated: appState.isAuthenticated,
            askOnLaunch: accountsAskOnLaunch,
            memorizedAccountsAllowed: proAccess.allows(.memorizedAccounts),
            accountCount: appState.activeAccounts.count)
        if picksProfile {
            showWhoIsWatching = true
        } else {
            releaseArrivals()
        }
        // Baseline attach so the menu editor has an API client even with
        // no session. The library-mode view refresh is NOT triggered here:
        // `onChange(of: appState.currentUserId)` below owns it for every
        // session-establishing transition (restore, fresh login, user
        // switch) — `restoreSession` has already set `currentUserId` by
        // now, so the cold-restore case fires through that observer.
        menuConfig.attach(apiClient: appState.apiClient, userId: appState.currentUserId)
        // Load the restored server's menu profile in the SAME main-actor
        // slice as `hasCheckedSession = true` above — there is no `await`
        // between the two, so SwiftUI coalesces them into one render and
        // `MainTabView` never paints a menu the user hasn't configured.
        // RULE: keep it that way. Inserting an `await` between them makes
        // the tab bar visible before its profile is loaded.
        // `restoreSession` has already hydrated the registry, so both the
        // active id and the known ids are available here.
        menuConfig.activate(accountKey: appState.activeAccountKey,
                            serverId: appState.activeServerId,
                            knownProfileIds: appState.knownMenuProfileIds)
        // Search history is per-server too: the first server that activates
        // after the upgrade inherits the old global list, once.
        SearchHistoryStore.migrateLegacyIfNeeded(into: appState.activeServerId)
        // Ask the App Store whether a newer build exists. In its own Task so
        // it can never delay the launch it rides on: the lookup is a network
        // round-trip to Apple, and NOTHING downstream waits for its answer.
        // Deliberately placed AFTER `hasCheckedSession = true` — an alert
        // over the launch screen would interrupt a session still being
        // restored. `AppUpdatePolicy` owns every rule about whether it
        // speaks at all, and its answer to any uncertainty is silence.
        Task { await updateChecker.refresh() }
        // « Quoi de neuf » — `isFirstRun` is taken here, in the same
        // main-actor slice as the onboarding stamp above, because the two
        // answer ONE question between them and must never both speak; it is
        // computed from the very inputs the branch in `body` reads. Note
        // `onboardingSeen` has already been latched above for an upgraded
        // install, which is what makes that user « not a first run » and
        // therefore the audience for the reel. The reel itself is decided
        // for the account actually chosen — after « Qui regarde ? » when it
        // is up — once Live TV has answered (`decideWhatsNew`).
        let isFirstRun = OnboardingPolicy.shouldShow(
            seen: onboardingSeen,
            hasRegisteredServer: !appState.servers.isEmpty,
            hasServer: appState.hasServer,
            isAddingServer: appState.isAddingServer
        )
        // Through the same owed path as every other trigger: one decision
        // at a time, held while « Qui regarde ? » is up.
        pendingWhatsNewFirstRun = isFirstRun
        whatsNewLaunchTaken = true
        if !picksProfile { decidePendingWhatsNew() }
        #if os(iOS)
        // The rating request's launch moment, for whoever never closes a
        // player (they swipe the app away with it open) — see
        // `ReviewPromptTracker.appDidLaunch`. Signed-in only: over the
        // login form it would interrupt the one thing the user came to do.
        if appState.isAuthenticated {
            reviewPrompt.appDidLaunch()
        }
        #endif
        // A joined group learns WHAT to watch only from the socket's
        // `PlayQueue` update — `GET /SyncPlay/List` carries no item. Route
        // it through the same in-process pair an App Intent and a remote
        // « Lire sur… » use, so a session join inherits the full fidelity of
        // a tap: series → next-up, resume position, version pick, prev/next.
        //
        // RULE — this MUST stay outside `#if os(iOS)`. It sat inside that
        // block, between two genuinely iOS-only chores, and the Apple TV is
        // the device Watch Together exists for: measured on 2026-09-05, a
        // tvOS join received the `PlayQueue` frame (`CINEMAX-SYNCPLAY ▸
        // PlayQueue : item=… entrée=…`), had nowhere to hand it, and left
        // the viewer on Accueil with the card merely flipping to « Vous y
        // êtes » — a feature that looks wired and does nothing. Exactly the
        // failure `MediaDetailScreen.consumeIntentPlaybackRequest()` carries
        // its own cross-platform RULE about.
        //
        // The position is carried, NOT discarded. `{ itemId, _ in … }` was
        // the whole of defect D2: the group's `startPositionTicks` reached
        // this closure and died here, so the request fell through to the
        // fiche's own resume resolution — the JOINING account's. Measured
        // 2026-09-06: group at 3:39, joiner opened at 12:33 on the end
        // credits, gap never corrected. See `SyncPlayJoinStart`.
        SyncPlayController.shared.onQueueChanged = { itemId, startTicks in
            guard AppState.isValidItemId(itemId) else { return }
            appState.pendingIntentPlaybackItemId = itemId
            appState.pendingIntentPlaybackStartTicks = startTicks
            appState.pendingDeepLinkItemId = itemId
        }
        // Decide once, in the background, whether this server needs the
        // loopback stream proxy (dual-stack host with a black-holed IPv6
        // that libVLC would stall on). Non-blocking; cached for the session.
        // Fed the route's dial URL (the LAN address while it is chosen).
        StreamTransportPolicy.shared.configure(
            serverURL: ServerRouteController.shared.transportURL(identity: appState.serverURL))
        // The diagnostics channel's ONLY injection point. The player holds a
        // narrowed API slice and cannot reach a server-wide route — see the
        // RULE on `DiagnosticsUploader.client`. One assignment is enough:
        // `AppState.apiClient` is the same instance for the process's life,
        // `reconnect` repointing it in place rather than replacing it.
        DiagnosticsUploader.client = appState.apiClient
        // Debug-only diagnostics follow the Debug page's own decision.
        // A Debug build knows at once; a TestFlight build once the App
        // Store has answered (`network.isOnline`'s `onChange` below).
        updateVerboseDiagnostics()
        // Advertise this device as a remote-control target and start
        // listening. Idempotent — `apply` no-ops when nothing changed, so
        // the observers below can call it freely.
        remoteControl.apply(appState: appState, toasts: toasts, loc: loc, enabled: remoteControlEnabled)
    }

    /// Debug-only diagnostics (`VerboseDiagnostics`) on exactly where the
    /// Debug page shows — a Debug build, or a test environment the App Store
    /// has CONFIRMED (TestFlight answers `.sandbox`) — and nowhere else.
    private func updateVerboseDiagnostics() {
        let environment = earlyAdopter.transaction?.environment
        let isDebugBuild = SettingsCategory.isDebugBuild
        VerboseDiagnostics.setEnabled(
            SettingsCategory.showsDebug(environment: environment, isDebugBuild: isDebugBuild),
            environment: isDebugBuild ? "debug-build" : (environment?.rawValue ?? "unknown")
        )
    }

    // MARK: The root chain's pieces
    //
    // `body` is ONE expression at the type checker's limit (RULE in
    // `Shared/Navigation/CLAUDE.md`): a closure body is type-checked WITH the
    // chain, so the handlers' bodies live in methods and the long argument
    // lists in typed properties, never inline.

    /// Every app-wide object, injected at the root (one modifier, not a run of
    /// links in `body`).
    private var rootEnvironment: RootEnvironment {
        #if os(iOS)
        RootEnvironment(
            appState: appState, themeManager: themeManager, loc: loc, toasts: toasts, network: network,
            menuConfig: menuConfig, liveTv: liveTv, settingsNav: settingsNav, parentalLock: parentalLock,
            seasonal: seasonal, entitlements: entitlements, earlyAdopter: earlyAdopter, proStore: proStore,
            accountLocks: accountLocks, playlistPresenter: playlistPresenter, locale: loc.locale,
            ambianceEnabled: seasonal.ambianceEnabled, reviewPrompt: reviewPrompt
        )
        #else
        RootEnvironment(
            appState: appState, themeManager: themeManager, loc: loc, toasts: toasts, network: network,
            menuConfig: menuConfig, liveTv: liveTv, settingsNav: settingsNav, parentalLock: parentalLock,
            seasonal: seasonal, entitlements: entitlements, earlyAdopter: earlyAdopter, proStore: proStore,
            accountLocks: accountLocks, playlistPresenter: playlistPresenter, locale: loc.locale,
            ambianceEnabled: seasonal.ambianceEnabled
        )
        #endif
    }

    /// « Quoi de neuf » is up while there are pages, the user is signed in
    /// and « Qui regarde ? » is not; closing it (swipe, top button) stamps
    /// the version like the last page does.
    private var whatsNewIsPresented: Binding<Bool> {
        Binding(
            get: { !whatsNewPages.isEmpty && appState.isAuthenticated && !showWhoIsWatching },
            set: { presented in
                guard !presented else { return }
                finishWhatsNew()
            }
        )
    }

    /// The « Quoi de neuf » pager, its environment re-injected by hand (a
    /// presentation is its own context).
    private var whatsNewScreen: some View {
        WhatsNewScreen(pages: whatsNewPages, offersRating: whatsNewOffersRating) { finishWhatsNew() }
            .environment(themeManager)
            .environment(loc)
            .environment(seasonal)
            .environment(toasts)
            .environment(menuConfig)
            .environment(\.motionEffectsEnabled, MotionEffects.isEnabled(
                appToggle: motionEffects,
                systemReduceMotion: systemReduceMotion
            ))
    }

    /// The launch « Qui regarde ? » is over: a profile chosen or kept, or an
    /// inbound link that closed the picker with everything else over the tabs
    /// (`MainTabView`; UIKit's dismissal says nothing to the picker).
    private func finishLaunchPicker() {
        showWhoIsWatching = false
        // Whoever is watching now: the held arrival check runs (a
        // profile kept; a switch also runs its own, the seen set
        // keeps them from announcing twice).
        releaseArrivals()
        // …and the reel, for the account chosen (M4).
        decidePendingWhatsNew()
        appState.reraiseHeldIntentSearch()
    }

    #if os(tvOS)
    /// The launch « Qui regarde ? » cover, its environment re-injected by hand.
    private var whoIsWatchingLaunchScreen: some View {
        WhoIsWatchingScreen(mode: .launch, onFinished: finishLaunchPicker)
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toasts)
            .environment(accountLocks)
            .environment(parentalLock)
            .environment(\.motionEffectsEnabled, MotionEffects.isEnabled(
                appToggle: motionEffects,
                systemReduceMotion: systemReduceMotion
            ))
    }
    #endif

    private var rootSeasonalObservers: RootSeasonalObservers {
        RootSeasonalObservers(
            seasonal: seasonal, themeManager: themeManager,
            activeThemeId: seasonal.activeTheme?.id, allowsSeasonalAllYear: proAccess.allows(.seasonalAllYear)
        )
    }

    private var rootSessionObservers: RootSessionObservers {
        RootSessionObservers(
            activeAccountKey: appState.activeAccountKey,
            serverURL: appState.serverURL,
            currentUserId: appState.currentUserId,
            isAuthenticated: appState.isAuthenticated,
            remoteControlEnabled: remoteControlEnabled,
            accountDidChange: accountDidChange(to:),
            serverURLDidChange: serverURLDidChange(to:),
            currentUserDidChange: currentUserDidChange(from:to:),
            authenticationDidChange: authenticationDidChange,
            remoteControlSettingDidChange: applyRemoteControl(enabled:)
        )
    }

    private var rootLifecycleObservers: RootLifecycleObservers {
        #if DEBUG
        RootLifecycleObservers(
            scenePhase: scenePhase, isOnline: network.isOnline, motionEffects: motionEffects,
            systemReduceMotion: systemReduceMotion,
            scenePhaseDidChange: scenePhaseDidChange(to:), onlineDidChange: onlineDidChange(_:),
            sessionExpired: sessionExpired, sessionConfirmedInvalid: sessionConfirmedInvalid,
            motionEffectsDidChange: themeManager.motionEffectsDidChange
        )
        #else
        RootLifecycleObservers(
            scenePhase: scenePhase, isOnline: network.isOnline, motionEffects: motionEffects,
            systemReduceMotion: systemReduceMotion,
            scenePhaseDidChange: scenePhaseDidChange(to:), onlineDidChange: onlineDidChange(_:),
            earlyAdopterOnline: refreshEarlyAdopter(isOnline:),
            sessionExpired: sessionExpired, sessionConfirmedInvalid: sessionConfirmedInvalid,
            motionEffectsDidChange: themeManager.motionEffectsDidChange
        )
        #endif
    }

    // MARK: The root chain's handlers (bodies moved verbatim from `body`)

    private func accountDidChange(to newKey: String?) {
        // FIRST, before anything else, sign-out (`nil`) included: the
        // Seerr identity of the account being left is dropped
        // synchronously, so no answer of a parent's can land on a child's
        // screen. `reload` repeats it before its first `await` — this is
        // the early close, not the only one.
        seerr.accountDidChange(to: newKey)
        seerrRequests.reset()
        // A Réglages « Nouveautés » replay belonged to the account left.
        settingsNav.endWhatsNewReplay()
        // So did a pending « Configurer » and, on tvOS, the Live TV sources
        // page and its setup assistant — whose open state also holds the
        // tvOS bar (`MainTabView`).
        settingsNav.closeAccountScopedPages()
        // Live TV belongs to the account: hidden at once, the session's
        // confirmation forgotten, any answer in flight dropped — then asked
        // again for the account now on (this also repairs a reset that lands
        // after the `onCurrentUserRefreshed` refresh of the same switch).
        // The new account's cap and manager right apply in this same turn
        // (`reset(using:)`): no render sees a capped profile's « TV ».
        liveTv.reset(using: appState)
        LiveTvMenuLink.syncCanManage(menuConfig, appState: appState)
        if newKey != nil {
            Task { [liveTv, appState] in await liveTv.refresh(using: appState) }
        }
        // Signed out (`nil`): keep the loaded profile, as `activate(nil)`
        // always did — re-signing in must find it intact.
        guard let newKey else { return }
        // Menu configuration is per account (mode, kind, order, enabled
        // flags, cached views), seeded once from the server's.
        menuConfig.activate(accountKey: newKey,
                            serverId: appState.activeServerId,
                            knownProfileIds: appState.knownMenuProfileIds)
        // Each profile owes its menu offers once (owner, 02/12): the account
        // now on is decided — after « Qui regarde ? », once signed in. Not
        // before the launch has taken its own (`whatsNewLaunchTaken`): the
        // session restore moves this key too, and would decide for the
        // restored account ahead of the picker.
        if whatsNewLaunchTaken {
            if pendingWhatsNewFirstRun == nil { pendingWhatsNewFirstRun = false }
            decidePendingWhatsNew()
        }
        // No-op once the legacy search history has found its server.
        SearchHistoryStore.migrateLegacyIfNeeded(into: appState.activeServerId)
        // Accent and light/dark follow the account. `AppState` already
        // saved the account being left and swapped the age cap; the
        // appearance goes through `ThemeManager`'s setters so it
        // re-renders (a raw defaults write would not). No snapshot = the
        // account inherits the current look.
        if let look = AccountSettingsStore.load(for: newKey, defaults: .standard) {
            if themeManager.accentColorKey != look.accentColor { themeManager.accentColorKey = look.accentColor }
            if themeManager.darkModeEnabled != look.darkMode { themeManager.darkModeEnabled = look.darkMode }
        }
    }

    private func serverURLDidChange(to new: URL?) {
        // Re-decide stream transport for the new server (or clear on logout).
        // The dial URL only while it belongs to this identity.
        StreamTransportPolicy.shared.configure(
            serverURL: ServerRouteController.shared.transportURL(identity: new))
        // The "Play on…" poll result is per-server (a different server has
        // different — possibly zero — controllable sessions). A stale
        // non-zero count from the server we just left would keep the entry
        // visible against the new one's sessions, and a stale zero would
        // hide it after switching to a server that DOES have a target;
        // both read as fresh even though neither is. Back to "unknown"
        // until a real probe runs again (`MediaDetailViewModel.loadRemoteTargets`).
        cardActions.knownRemoteTargetCount = nil
        // The same user id on both servers (one server under two addresses, a
        // restored copy): `currentUserDidChange` never fires, and the group and
        // the remote-control socket stayed on the server just left. Everywhere
        // else its own calls find these two done.
        SyncPlayController.shared.sessionDidEnd()
        remoteControl.apply(appState: appState, toasts: toasts, loc: loc, enabled: remoteControlEnabled)
    }

    private func currentUserDidChange(from oldId: String?, to newId: String?) {
        menuConfig.attach(apiClient: appState.apiClient, userId: newId)
        // Live TV belongs to the USER too: `accountDidChange` above never
        // fires while `activeServerId` is nil (the account key is then nil
        // for everyone), so a switch or a logout there would keep the
        // previous user's tab and channels. Reset, then ask again for
        // whoever is signed in now; on the healthy path this repeats the
        // account handler's pair — the generation drops its answer.
        if oldId != newId {
            liveTv.reset(using: appState)
            LiveTvMenuLink.syncCanManage(menuConfig, appState: appState)
            if newId != nil {
                Task { [liveTv, appState] in await liveTv.refresh(using: appState) }
            }
        }
        // Single owner of the library-mode view refresh: fires on EVERY
        // transition that establishes or changes the signed-in user —
        // cold-launch session restore (`restoreSession` sets the id from
        // inside `.task`), fresh login (`completeSession`), and user
        // switch. The fresh-login case is load-bearing: a server the user
        // has never signed into carries no cached views, and `.task` ran
        // pre-login with a nil userId, so skipping `nil → some` here meant
        // nothing ever fetched the views — the tab bar resolved to zero
        // tabs and the app came up as a black screen until the next full
        // relaunch.
        if newId != nil, oldId != newId,
           menuConfig.mode == .custom && menuConfig.customKind == .library {
            Task { await menuConfig.refreshAvailableViews() }
        }
        // A Watch Together group belongs to the session that opened it. On
        // a logout / user switch the hub rebuilds its socket for whoever is
        // signed in now, and a still-subscribed controller would apply the
        // NEW session's transport commands to a group on the OLD one.
        SyncPlayController.shared.sessionDidEnd()
        // Capabilities are per-session, so a login / user switch has to
        // re-declare them; a logout tears the socket down (`apply` sees
        // `isAuthenticated == false`).
        remoteControl.apply(appState: appState, toasts: toasts, loc: loc, enabled: remoteControlEnabled)
        // Same rationale as the `serverURL` reset above: a different
        // signed-in user (switch, or logout → nil) may see a different
        // controllable-session landscape, so the last poll's count can't
        // be trusted for them either.
        cardActions.knownRemoteTargetCount = nil
    }

    private func authenticationDidChange() {
        // A fresh sign-in sets `currentUserId` BEFORE `isAuthenticated`
        // (`LoginViewModel.completeSession` awaits `refreshCurrentUser` and
        // the success dwell in between), so the `currentUserId` observer
        // above reaches `apply` while it still reads signed-out and stops.
        // Without this second call the device was no « Lire sur… » target
        // and heard no invitation until the next trip to the foreground.
        // Idempotent: `apply` no-ops on an unchanged state.
        remoteControl.apply(appState: appState, toasts: toasts, loc: loc, enabled: remoteControlEnabled)
        // Signed out or back in: no Réglages replay survives it.
        settingsNav.endWhatsNewReplay()
        // Nor a pending « Configurer », nor the tvOS Live TV sources page
        // (the assistant holds the tvOS bar).
        settingsNav.closeAccountScopedPages()
        // Signed in: a reel decision owed since a signed-out launch runs.
        if appState.isAuthenticated { decidePendingWhatsNew() }
    }

    private func applyRemoteControl(enabled: Bool) {
        // Withdrawing re-posts with `supportsMediaControl: false`, which is
        // what actually removes this device from other clients' pickers —
        // just closing the socket would leave the stale declaration standing.
        remoteControl.apply(appState: appState, toasts: toasts, loc: loc, enabled: enabled)
    }

    private func scenePhaseDidChange(to newPhase: ScenePhase) {
        VerboseDiagnostics.notePhase(String(describing: newPhase))
        if newPhase == .background {
            // Debug / TestFlight only: a fault this launch had already
            // reported is followed by what came after it, before the user
            // can kill the app and take those minutes with it.
            DiagnosticsUploader.noteEnteredBackground()
        }
        if newPhase == .active {
            seasonal.reevaluate()
            // A reel that found a player or a sheet in its way comes now.
            decidePendingWhatsNew()
            // Synchronize the iCloud key-value store on every return to
            // the foreground (the launch one is the store's `init`).
            entitlements.refresh()
            Task { await proStore.refresh() }
        }
        if newPhase == .background {
            lastBackgroundedAt = Date()
            // What the shelf shows (in progress, next up, recently added) has
            // likely changed in this visit.
            #if os(tvOS)
            ShelfPreparation.begin()
            #endif
            // Drop the remote-control socket: a backgrounded app can't act
            // on a play command anyway, and holding a WebSocket open is a
            // standing battery / radio-wake cost. Re-established on `.active`.
            // EXCEPT while a player is still running (Picture in Picture,
            // background audio): that session must stay drivable, or
            // another device's « Reprendre ici » neither sees it (the
            // server lists only sessions with a live socket) nor can stop
            // it — the film then played on both (user report 2026-10-25).
            if !RemotePlaystateRouter.shared.hasActivePlayer {
                remoteControl.stop()
            }
            // Close the parental gate. `.background` and NOT `.inactive`:
            // the latter also fires for an app-switcher peek, a Control
            // Center swipe or a notification banner, and re-asking for the
            // PIN after one of those reads as the lock misfiring.
            parentalLock.lockForBackground()
        } else if newPhase == .active {
            // Network conditions may have changed while backgrounded —
            // re-evaluate whether the proxy is needed for this server.
            StreamTransportPolicy.shared.refresh()
            // And the route: home ⇄ away while backgrounded (LAN first).
            ServerRouteController.shared.scheduleForegroundEvaluation()
            // A logout whose Keychain clear failed left the previous token
            // with the widget / Top Shelf; retry it (no-op otherwise).
            ExtensionSessionBridge.retryFailedClear()
            // A date set forward in the Settings app must not have closed
            // the parental PIN back-off: re-read it on the monotonic clock.
            parentalLock.refreshThrottle()
            // Part E — proactive re-validation after a MEANINGFUL background
            // gap (overnight standby is the bug; ignore quick app-switcher
            // peeks). Reuses the same coordinator: it gates on connectivity,
            // debounces against a concurrent lazy-401 cycle, refreshes the
            // user on `.valid`, and only logs out on a confirmed `.invalid`.
            // The stamp is consumed by EVERY `.active`: an `.active` with no
            // `.background` before it is a peek (Control Center, a banner,
            // the app switcher) and owes the session nothing — the launch's
            // own first `.active` included, `restoreSession` having done it.
            let backgroundedAt = lastBackgroundedAt
            lastBackgroundedAt = nil
            if appState.isAuthenticated {
                switch AppState.foregroundAction(backgroundedAt: backgroundedAt, now: Date()) {
                case .revalidateSession:
                    Task { await appState.handlePossibleSessionExpiry() }
                case .refreshUser:
                    // Shorter hop — the token is not in question, but the
                    // POLICY may be. `AppState.currentUser` is a cache taken at
                    // login that nothing else refreshes for the life of the
                    // process, so an admin granting or withdrawing a permission
                    // reached a running client only at the next launch. The
                    // socket's `UserUpdated` frame is the immediate path (see
                    // `RemoteControlListener`); this is the floor for the case
                    // where the user has turned the remote-control socket off.
                    // One small request per return from the background.
                    Task { await appState.refreshCurrentUser() }
                case .none:
                    break
                }
            }
            // Re-open the socket dropped on background and re-declare the
            // capabilities, since the session may have been reaped while away.
            remoteControl.apply(appState: appState, toasts: toasts, loc: loc, enabled: remoteControlEnabled)
            // Re-derive the update decision, and re-ask the Store if a day
            // has passed. Free on the common path: the decision comes from
            // the stored release, and the request is behind its own throttle.
            if hasCheckedSession {
                Task { await updateChecker.refresh() }
            }
        }
    }

    private func onlineDidChange(_ online: Bool) {
        // Connectivity flipped (e.g. Wi-Fi ⇄ cellular) — IPv6 reachability
        // is per-network, so re-run the transport probe.
        if online {
            StreamTransportPolicy.shared.refresh()
            // Seerr makes no call offline: back online, its identity is
            // read again (an offline cold launch would otherwise keep it
            // dark until the next foreground).
            Task { await seerr.reload(appState: appState) }
        }
    }

    #if !DEBUG
    /// Early adopter: ask the App Store once per launch, as soon as the
    /// network allows (`initial: true` = the launch itself); offline, the
    /// Keychain cache stands. Release only — in a Debug build
    /// `AppTransaction` raises a sandbox account prompt nobody asked for
    /// (`Shared/Entitlements/CLAUDE.md`). No-op once StoreKit has answered.
    private func refreshEarlyAdopter(isOnline online: Bool) {
        Task {
            await earlyAdopter.refreshIfNeeded(isOnline: online)
            // The App Store's verified answer is when a TestFlight build
            // learns it may log more (a sandbox answer is never cached,
            // so every launch waits for it).
            updateVerboseDiagnostics()
        }
    }
    #endif

    private func sessionExpired() {
        // Lazy 401 recovery — fired by any API call that surfaces an HTTP
        // 401. We do NOT log out immediately: a single ambiguous 401 (cold
        // wake, transient server hiccup) would wrongly disconnect a user
        // whose token is still valid. Instead, silently re-validate against
        // the server first; logout happens only on a confirmed `.invalid`
        // (which posts `.cinemaxSessionConfirmedInvalid` below).
        guard appState.isAuthenticated else { return }
        Task { await appState.handlePossibleSessionExpiry() }
    }

    private func sessionConfirmedInvalid() {
        // The session was authoritatively confirmed invalid — `logout()`
        // already ran inside the coordinator. Surface the toast here (only
        // on the View, which owns `toasts`/`loc`). The queue collapses
        // concurrent fires to a single visible pill.
        toasts.error(loc.localized("session.expired"))
    }

    var body: some View {
        ZStack {
            Group {
                if !hasCheckedSession {
                    launchScreen
                } else if OnboardingPolicy.shouldShow(
                    seen: onboardingSeen,
                    hasRegisteredServer: !appState.servers.isEmpty,
                    hasServer: appState.hasServer,
                    isAddingServer: appState.isAddingServer
                ) {
                    // Deliberately BELOW the session check and ABOVE the
                    // no-server branch: before `hasCheckedSession` it would
                    // flash over a session still being restored on every cold
                    // launch, and after `ServerSetupScreen` it could never show.
                    // `OnboardingPolicy` owns who qualifies — an upgrade, a
                    // logout from the only server and an add from Réglages all
                    // resolve to false there.
                    OnboardingScreen(isReplay: false) { onboardingSeen = true }
                } else if !appState.hasServer {
                    ServerSetupScreen()
                } else if !appState.isAuthenticated {
                    // Keyed on the target server so retargeting the pre-auth
                    // flow at a DIFFERENT server (Servers sheet → "add", or
                    // "Change server" from the login screen) rebuilds the view
                    // instead of reusing it. `LoginViewModel` is owned by
                    // `LoginScreen`'s own `@State`, so a new identity is what
                    // discards the previous server's typed username/password,
                    // its stale error message and its Quick Connect code — and
                    // it re-fires `.task { checkQuickConnect }`, which is the
                    // only thing that re-probes whether THIS server has Quick
                    // Connect enabled (otherwise the CTA keeps the old
                    // server's answer).
                    LoginScreen()
                        .id(appState.serverURL)
                } else {
                    MainTabView(onLaunchPickerClosed: finishLaunchPicker)
                }
            }
            // The NEAR ambiance plane (big bats, a rare lit pumpkin) over the
            // whole signed-in app — above the tabs and every pushed screen,
            // under sheets and the player; away from the calm zones. The far
            // plane is in each browsing screen's `SeasonalBackdrop`.
            // `calmZone` is read INSIDE the gate, never here: every move into or
            // out of Search / Settings flips it, and reading it in this body
            // re-evaluated the whole root on each of them (audit PU-04).
            SeasonalNearAmbianceGate(seasonal: seasonal, isAuthenticated: appState.isAuthenticated)
        }
        // Toasts live in their OWN window above this one: an overlay here drew
        // underneath every sheet, cover and the player — see `ToastWindowHost`.
        .background(ToastWindowHost(toasts: toasts, loc: loc, themeManager: themeManager, seasonal: seasonal))
        // The season rides the SCENE's traits: every window (toasts, the
        // UIKit player) and — bridged — SwiftUI's `\.seasonID` follow it.
        .background(SeasonTraitApplier(seasonID: seasonal.activeTheme?.id))
        .modifier(rootEnvironment)
        .modifier(rootSeasonalObservers)
        // "Add to a playlist" is raised from poster context menus inside lazy
        // grids, where a presentation attached to the cell dies when it scrolls
        // out. Hosting it once at the root also lets every grid, the search
        // results and the detail screen share one sheet with no plumbing.
        .modifier(AddToPlaylistPresentation(
            presenter: playlistPresenter,
            appState: appState,
            themeManager: themeManager,
            loc: loc,
            toast: toasts
        ))
        // Every Seerr link of this chain lives in ONE modifier — see
        // `SeerrRootWiring`, and keep new ones there. It also hosts the Seerr
        // request flow, raised from cards in lazy grids like the playlist sheet.
        .modifier(SeerrRootWiring(
            seerr: seerr, requests: seerrRequests, appState: appState, proAccess: proAccess,
            themeManager: themeManager, loc: loc, toasts: toasts
        ))
        .environment(cardActions)
        .environment(proAccess)
        // Same reason as the playlist sheet: playback is launched from context
        // menus inside lazy grids, where a presentation attached to the cell
        // dies with it. Nothing to host here on tvOS — the menu calls
        // `VideoPlayerCoordinator` directly.
        #if os(iOS)
        .modifier(CardPlaybackPresentation(
            presenter: cardActions,
            appState: appState,
            themeManager: themeManager,
            loc: loc,
            toast: toasts,
            reviewPrompt: reviewPrompt,
            liveTv: liveTv
        ))
        #endif
        // "Play on…" is now also raised from context menus, so the sheet is
        // hosted here rather than by the detail screen. The modifier already
        // takes a binding: this is a relocation, not a rewrite.
        .modifier(RemotePlayPresentation(
            presenter: cardActions,
            appState: appState,
            themeManager: themeManager,
            loc: loc,
            toast: toasts
        ))
        // The contextual Pro sheet of a refused gate (lot B): raised by a tap
        // on a Pro entry (« Lire sur… », the Administration row) or by a
        // Siri / Raccourcis run — hosted once here, like the two above.
        .modifier(ProUpsellPresentation(
            access: proAccess,
            entitlements: entitlements,
            earlyAdopter: earlyAdopter,
            proStore: proStore,
            loc: loc,
            themeManager: themeManager,
            toasts: toasts
        ))
        .environment(\.motionEffectsEnabled, MotionEffects.isEnabled(
            appToggle: motionEffects,
            systemReduceMotion: systemReduceMotion
        ))
        // No Dynamic Type cap here, deliberately: a ROOT cap shrank every screen
        // — the reading ones included — for the three largest accessibility
        // sizes, i.e. exactly the users who asked for bigger text. The surfaces
        // whose layout genuinely cannot follow cap THEMSELVES through
        // `.layoutBoundDynamicType()` (heroes, cards, the tab bar, the player
        // host); see `CinemaDynamicType`. The app's own `uiScale`
        // (Settings > Interface > Font Size) still multiplies on top.
        .preferredColorScheme(themeManager.colorScheme)
        // « Une nouvelle version est disponible ». Hosted at the root like every
        // other app-wide presentation, so it survives whichever branch is on
        // screen. It can only ever speak once `AppUpdateChecker.refresh()` has
        // run, which is gated on the session check below.
        .modifier(AppUpdatePresentation(checker: updateChecker, loc: loc))
        #if os(iOS)
        // The App Store rating request, raised once the player has closed or
        // a few seconds into a signed-in launch — see `ReviewPromptTracker`.
        // Withdrawn rather than stacked over the launch's own presentations.
        .modifier(ReviewPromptPresentation(tracker: reviewPrompt) {
            !whatsNewPages.isEmpty || updateChecker.decision != .none || !appState.isAuthenticated
        })
        #endif
        // « Quoi de neuf » — the first launch on a new version. A sheet on
        // iOS (closable from its top button or a swipe down, both of which
        // stamp the version like the last page does), a full-screen cover on
        // tvOS — see `whatsNewPresentation`. Gated on being signed in, so an
        // upgrade that lands on the login
        // screen shows it once the user is actually in the app rather than
        // over the sign-in form. The environment is re-injected by hand: a
        // presentation is its own context and does not carry injected
        // `@Observable` objects down with it (same reason `onboardingSheet`
        // does it).
        .whatsNewPresentation(isPresented: whatsNewIsPresented) { whatsNewScreen }
        #if os(tvOS)
        .fullScreenCover(isPresented: $showWhoIsWatching) { whoIsWatchingLaunchScreen }
        #endif
        // Inbound links (widget, Top Shelf, Universal Links, the setup code):
        // `onOpenURL` → `AppState.handleDeepLink`; `MainTabView` opens items
        // and tabs, this host answers the Live TV setup code on every screen.
        .modifier(InboundLinkHost(
            appState: appState, settingsNav: settingsNav, toasts: toasts, loc: loc,
            themeManager: themeManager, isReady: hasCheckedSession
        ))
        // A language change rebuilds the HTTP client with the new
        // `Accept-Language` and drops the response cache — its keys carry no
        // language, so a cached season list would otherwise keep serving the
        // previous locale's track titles for its TTL.
        .onChange(of: loc.languageCode) { _, code in
            appState.apiClient.setPreferredLanguage(code)
            // Seerr takes the language as `language=`, not `Accept-Language`.
            seerr.setLanguage(code)
        }
        .task { await bootstrap() }
        // RULE — DECLARATION ORDER IS LOAD-BEARING: the account before
        // `currentUserId` — see `RootSessionObservers`.
        .modifier(rootSessionObservers)
        .modifier(rootLifecycleObservers)
    }

}

extension Notification.Name {
    /// Posted by `AppState.handlePossibleSessionExpiry` ONLY when the server
    /// authoritatively confirms the token is revoked/expired. `logout()` has
    /// already run; `AppNavigation` surfaces the "session expired" toast.
    static let cinemaxSessionConfirmedInvalid = Notification.Name("cinemaxSessionConfirmedInvalid")
    /// Tier-1 refresh: catalogue *content* changed or the cache was cleared —
    /// a FULL reload is warranted. Fired by Settings → Server "Refresh
    /// Catalogue", the parental-controls rating limit, and Admin metadata /
    /// identify / delete flows. Home + every mounted Library tab full-reload,
    /// deferred until next visible for hidden screens.
    static let cinemaxShouldRefreshCatalogue = Notification.Name("cinemaxShouldRefreshCatalogue")
    /// Tier-2 refresh: ONE item's watched / resume-position userData changed via
    /// a per-item toggle (card context menu, detail / episode / season watched
    /// toggle, Continue Watching menu, "clear Continue Watching"). The lighter
    /// sibling of `cinemaxShouldRefreshCatalogue`: Home refreshes only its
    /// userData rails (resume / next-up / favorites), never the genre fan-out;
    /// Library tabs reload only while visible (so an unwatched-only filter
    /// reflects the toggle) and defer otherwise. Favorite hearts stay on the
    /// separate `.cinemaxFavoritesChanged` fast path (cards carry no heart badge).
    static let cinemaxItemUserDataChanged = Notification.Name("cinemaxItemUserDataChanged")
    /// A play session ended (`PlaybackReporter.reportStop`, BOTH reasons — an
    /// episode swap included, so the player may still be on screen), or was
    /// credited early as an engaged one when the app went to the background
    /// (`creditEngagementIfQualified` — posted once per session, its stop then
    /// stays silent). Posted at call time;
    /// `userInfo[PlaybackReporter.watchedSecondsKey]` carries the session's
    /// unpaused seconds. Consumed by `ReviewPromptPresentation`.
    static let cinemaxPlaybackSessionEnded = Notification.Name("cinemaxPlaybackSessionEnded")
    /// Posted after a favorite heart toggle succeeds. Home observes it and
    /// refreshes just its Favorites row (the full-reload notification above
    /// would re-shuffle genre rows and clear caches — overkill for a heart).
    static let cinemaxFavoritesChanged = Notification.Name("cinemaxFavoritesChanged")

    /// A playlist was created, or an item was added to one. Its own fast path,
    /// like `cinemaxFavoritesChanged`: nothing about an item's userData changed,
    /// so neither refresh tier applies — what changed is the set of playlists
    /// and their item counts. Home's Playlists rail is the consumer, and it
    /// matters that it listens: that rail is the only route to a playlist on the
    /// default menu, so without this the surface that exists to make playlists
    /// findable would be the last place to hear about a new one.
    static let cinemaxPlaylistsChanged = Notification.Name("cinemaxPlaylistsChanged")

    /// Somebody may have just opened a Watch Together session. Home's « En
    /// direct » row is the consumer, and it is the only door into a session
    /// another person opened.
    ///
    /// Also posted once the server has answered our own departure from a group
    /// (`SyncPlayController.tellServerWeLeft`).
    ///
    /// Posted when a `DisplayMessage` arrives over the realtime socket, because
    /// that is the whole of what an invitation can be here: Jellyfin has no
    /// invitation primitive, so the lobby's « Prévenir » sends a plain toast
    /// telling the recipient to look at their Accueil. Before this, the row on
    /// the other end only caught up on the next 20 s poll — and only if that
    /// person happened to be sitting on Accueil already, which is precisely
    /// what the message is asking them to go and do.
    ///
    /// Deliberately not narrowed to invitations: a `DisplayMessage` costs one
    /// small permission-gated refresh, and the socket carries no way to tell an
    /// invitation from any other message a server might send.
    static let cinemaxLiveSessionsChanged = Notification.Name("cinemaxLiveSessionsChanged")
    /// Posted by the API client when any session-scoped call returns HTTP 401.
    /// `AppNavigation` observes this on MainActor and runs the logout + toast.
    /// Cross-actor bridge: the API callback runs from a non-MainActor context
    /// and cannot capture MainActor state directly.
    static let cinemaxSessionExpired = Notification.Name("cinemaxSessionExpired")
}

private extension AppNavigation {
    var launchScreen: some View {
        ZStack {
            CinemaColor.surface.ignoresSafeArea()
            LoadingStateView()
        }
    }
}

/// Seerr's links in the root chain. `AppNavigation.body` is ONE expression,
/// and with the Seerr wiring inline its RELEASE build — which also carries the
/// `#if !DEBUG` early-adopter observer — failed with « unable to type-check
/// this expression in reasonable time » (CI, PR #330), while every Debug build
/// passed. RULE: a new Seerr link goes here, never inline in the root chain.
/// The order-sensitive lines stay in their existing handlers
/// (`seerr.accountDidChange` FIRST in `onChange(of: activeAccountKey)`, the
/// language, the network); the hooks are wired in `bootstrap()`.
private struct SeerrRootWiring: ViewModifier {
    let seerr: SeerrSession
    let requests: SeerrRequestPresenter
    let appState: AppState
    let proAccess: ProFeatureAccess
    let themeManager: ThemeManager
    let loc: LocalizationManager
    let toasts: ToastCenter
    /// « Prochainement »'s half: Home draws it, Réglages → Debug forces it.
    @State private var upcoming = UpcomingEpisodesModel()

    func body(content: Content) -> some View {
        content
            .environment(seerr)
            .environment(upcoming)
            // Seerr follows the tier too: refused ⇒ the session forgets its
            // identity and makes no call; granted again ⇒ it comes back.
            .onChange(of: proAccess.allows(.requests)) { _, _ in
                Task { await seerr.reload(appState: appState) }
            }
            // The Seerr request flow: raised from cards in lazy grids, so it
            // is hosted once here (same reason as the playlist sheet).
            .environment(requests)
            .modifier(SeerrRequestPresentation(
                presenter: requests,
                session: seerr,
                appState: appState,
                themeManager: themeManager,
                loc: loc,
                toasts: toasts
            ))
    }
}

/// Every app-wide object the root injects — one link of `body`'s chain
/// instead of a run of `.environment` (the RULE on `AppNavigation.body`).
/// Applied right where that run stood, so every view and presentation that
/// saw these objects still sees them; the playlist presenter, injected a few
/// observers further out before, joined it (those observers read no
/// environment).
private struct RootEnvironment: ViewModifier {
    let appState: AppState
    let themeManager: ThemeManager
    let loc: LocalizationManager
    let toasts: ToastCenter
    let network: NetworkMonitor
    let menuConfig: MenuConfigStore
    let liveTv: LiveTvStore
    let settingsNav: SettingsNavCoordinator
    let parentalLock: ParentalLockController
    let seasonal: SeasonalThemeController
    let entitlements: EntitlementStore
    let earlyAdopter: EarlyAdopterService
    let proStore: ProStore
    let accountLocks: AccountLockStore
    let playlistPresenter: AddToPlaylistPresenter
    /// Read by `AppNavigation.body` and passed in, so the root observes them
    /// exactly as when the run was inline.
    let locale: Locale
    let ambianceEnabled: Bool
    #if os(iOS)
    let reviewPrompt: ReviewPromptTracker
    #endif

    func body(content: Content) -> some View {
        content
            // Inside the environment it reads.
            .background(ServerAbsenceRunner())
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            // SwiftUI's own formatting (`Text(date, style:)`, number and list
            // interpolations) follows the APP's language, not the device's.
            .environment(\.locale, locale)
            .environment(toasts)
            .environment(network)
            .environment(menuConfig)
            .environment(liveTv)
            .environment(settingsNav)
            .environment(parentalLock)
            .environment(seasonal)
            .environment(entitlements)
            .environment(earlyAdopter)
            .environment(proStore)
            .environment(accountLocks)
            .environment(\.seasonalAmbianceEnabled, ambianceEnabled)
            #if os(iOS)
            .environment(reviewPrompt)
            #endif
            .environment(playlistPresenter)
    }
}

/// The season's observers of the root chain.
private struct RootSeasonalObservers: ViewModifier {
    let seasonal: SeasonalThemeController
    let themeManager: ThemeManager
    /// Read by `AppNavigation.body` and passed in, as when inline.
    let activeThemeId: String?
    let allowsSeasonalAllYear: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: activeThemeId, initial: true) { _, _ in
                themeManager.setSeasonAccent(seasonal.activeTheme?.accent)
            }
            // Midnight: a season can start or end while the app stays open.
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
                seasonal.reevaluate()
            }
            // The tier moved (a purchase, a refund, Debug « Palier simulé »): a
            // forced Halloween comes or goes with it (lot C).
            .onChange(of: allowsSeasonalAllYear) { _, _ in
                seasonal.reevaluate()
            }
    }
}

/// The session observers of the root chain; their handlers are
/// `AppNavigation`'s methods.
///
/// RULE — DECLARATION ORDER IS LOAD-BEARING: the ACCOUNT (server + user,
/// `activeAccountKey`) must be observed BEFORE `currentUserId`. A switch — of
/// server or of account — mutates them in one transaction, and SwiftUI
/// delivers same-transaction `onChange` handlers in declaration order. The
/// first swaps the menu profile; the `currentUserId` one is the single owner
/// of `refreshAvailableViews()`, which merges the fetched libraries into
/// `libraryEntries` and persists them. Refreshing before the swap would merge
/// the NEW account's libraries into the PREVIOUS one's profile and save them
/// there. Do not reorder these, and do not add a second refresh owner. Keyed
/// on the account, not the server, since multi-account: a same-server switch
/// never moves `activeServerId`.
private struct RootSessionObservers: ViewModifier {
    /// Read by `AppNavigation.body` and passed in, as when inline.
    let activeAccountKey: String?
    let serverURL: URL?
    let currentUserId: String?
    let isAuthenticated: Bool
    let remoteControlEnabled: Bool
    let accountDidChange: @MainActor (String?) -> Void
    let serverURLDidChange: @MainActor (URL?) -> Void
    let currentUserDidChange: @MainActor (String?, String?) -> Void
    let authenticationDidChange: @MainActor () -> Void
    let remoteControlSettingDidChange: @MainActor (Bool) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: activeAccountKey) { _, newKey in accountDidChange(newKey) }
            .onChange(of: serverURL) { _, new in serverURLDidChange(new) }
            .onChange(of: currentUserId) { oldId, newId in currentUserDidChange(oldId, newId) }
            .onChange(of: isAuthenticated) { _, _ in authenticationDidChange() }
            .onChange(of: remoteControlEnabled) { _, enabled in remoteControlSettingDidChange(enabled) }
    }
}

/// The lifecycle observers of the root chain (scene phase, network, session
/// notifications, motion), in their former order; handlers are
/// `AppNavigation`'s methods.
private struct RootLifecycleObservers: ViewModifier {
    /// Read by `AppNavigation.body` and passed in, as when inline.
    let scenePhase: ScenePhase
    let isOnline: Bool
    let motionEffects: Bool
    let systemReduceMotion: Bool
    let scenePhaseDidChange: @MainActor (ScenePhase) -> Void
    let onlineDidChange: @MainActor (Bool) -> Void
    #if !DEBUG
    let earlyAdopterOnline: @MainActor (Bool) -> Void
    #endif
    let sessionExpired: @MainActor () -> Void
    let sessionConfirmedInvalid: @MainActor () -> Void
    let motionEffectsDidChange: @MainActor () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, newPhase in scenePhaseDidChange(newPhase) }
            .onChange(of: isOnline) { _, online in onlineDidChange(online) }
            #if !DEBUG
            // Early adopter: ask the App Store once per launch, as soon as the
            // network allows (`initial: true` = the launch itself) — Release
            // only, see `AppNavigation.refreshEarlyAdopter(isOnline:)`.
            .onChange(of: isOnline, initial: true) { _, online in earlyAdopterOnline(online) }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: .cinemaxSessionExpired)) { _ in sessionExpired() }
            .onReceive(NotificationCenter.default.publisher(for: .cinemaxSessionConfirmedInvalid)) { _ in
                sessionConfirmedInvalid()
            }
            // Restart/stop the rainbow accent animation task when the user
            // toggles Motion Effects — the task otherwise only re-checks the
            // flag on each tick. Same nudge for the system switch.
            .onChange(of: motionEffects) { _, _ in motionEffectsDidChange() }
            .onChange(of: systemReduceMotion) { _, _ in motionEffectsDidChange() }
    }
}

/// Shows the NEAR ambiance plane over the signed-in app, away from the calm
/// zones. A view of its own so that `calmZone` — flipped by `MainTabView` on
/// every move into or out of Search / Settings — invalidates THIS body and not
/// `AppNavigation.body`. It takes the controller as a plain value: the overlay
/// itself keeps reading only `\.seasonID` (see the seasons RULE).
private struct SeasonalNearAmbianceGate: View {
    let seasonal: SeasonalThemeController
    let isAuthenticated: Bool

    var body: some View {
        if isAuthenticated, !seasonal.calmZone {
            SeasonalAmbianceOverlay()
                .ignoresSafeArea()
        }
    }
}
