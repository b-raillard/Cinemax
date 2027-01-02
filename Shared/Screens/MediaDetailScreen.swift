import SwiftUI
import CinemaxKit
import JellyfinAPI

/// The resolved play target a Watch Together group is opened for — the movie,
/// or a series' next-up episode. Drives both the group sheet and the playback
/// push once a group is created/joined. `Hashable` because it also feeds
/// `navigationDestination(item:)` on iOS (same contract as `AdminMenuPushIntent`).
struct WatchTogetherIntent: Identifiable, Hashable {
    let id = UUID()
    let itemId: String
    let title: String
    let startTime: Double?
    /// The same position in Jellyfin ticks — what the group's queue is seeded
    /// with, so every participant lands where the creator actually is. Carried
    /// rather than converted from `startTime` so the queue and the creator's own
    /// player cannot round differently.
    let startTicks: Int?
    /// See `VideoPlayerView.syncPlayTitleCount`.
    var syncPlayTitleCount: Int?
}

/// Playback started programmatically rather than by a tap — an App Intent
/// (iOS) or an inbound remote-control `Play` from another Jellyfin session
/// (both platforms). Same shape as `WatchTogetherIntent` because it drives the
/// same route to the player — see
/// `MediaDetailScreen.consumeIntentPlaybackRequest`.
struct SiriPlaybackRoute: Identifiable, Hashable {
    let id = UUID()
    let itemId: String
    let title: String
    let startTime: Double?
    /// The group this device has joined asked for it.
    var forSession = false
    /// See `VideoPlayerView.syncPlayTitleCount`.
    var syncPlayTitleCount: Int?
}

/// What an inbound playback of a live TV CHANNEL needs on top of its route:
/// the zapping neighbours and the list provider, fetched before the player
/// opens (both entry points take them up front). Kept apart from
/// `SiriPlaybackRoute`, which must stay `Hashable` for `navigationDestination`.
private struct ChannelIntentPlayback {
    let channelId: String
    let navigation: LiveChannelNavigationResult
    /// `nil` when the channel list could not be fetched: the channel plays,
    /// without zapping.
    let provider: LiveChannelProvider?
}

struct MediaDetailScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    #if os(tvOS)
    @Environment(VideoPlayerCoordinator.self) private var coordinator
    #else
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State var viewModel: MediaDetailViewModel
    @State private var episodeOverview: EpisodeOverviewItem?
    @State private var subtitleSearch: SubtitleSearchTarget?
    @State private var episodeReport: SeerrEpisodeReportDraft?
    /// The question before a mark on several episodes (`EpisodeMarkQuestion`).
    @State private var markQuestion: EpisodeMarkQuestion?
    @State private var asksMarkQuestion = false
    /// The episodes whose hidden synopsis the user asked for, while this page lives.
    @State private var revealedSynopses: Set<String> = []
    @AppStorage(SettingsKey.detailHideSpoilers) private var hidesSpoilers: Bool = SettingsKey.Default.detailHideSpoilers
    @Environment(NetworkMonitor.self) private var network
    @Environment(ToastCenter.self) private var toast
    /// Raises the root-hosted "add to a playlist" sheet. Optional because
    /// `@Environment(Type.self)` for an `@Observable` traps when absent, and this
    /// screen is also presented modally (`MainTabView`'s deep-link fallback) —
    /// a host that forgets the injection must lose the button, not crash.
    @Environment(AddToPlaylistPresenter.self) private var playlists: AddToPlaylistPresenter?
    /// Watch Together (SyncPlay): the item to present the group sheet for, and
    /// (iOS) the item to push into playback once a group is created/joined.
    @State private var watchTogetherSheet: WatchTogetherIntent?
    /// The staging screen between opening a session and playing it. Creating a
    /// session used to drop straight into the player, where the group waits for
    /// participants to report ready — a black screen with no way back.
    @State private var watchTogetherLobby: WatchTogetherIntent?
    /// Held between « Lancer la lecture » and the lobby cover actually going
    /// away — see the `onDisappear` that consumes it.
    @State private var pendingWatchTogetherStart: WatchTogetherIntent?
    /// Raises the root-hosted "Play on…" sheet. A context menu can raise it too
    /// (`MediaCardContextMenu`), so the presentation itself now lives on
    /// `AppNavigation` — same optionality rationale as `playlists` above.
    @Environment(CardActionPresenter.self) private var cardActions: CardActionPresenter?
    /// The Pro gate of the admin menu (lot B): a free admin's per-item admin
    /// shortcuts are hidden, the Settings row being the one door.
    @Environment(ProFeatureAccess.self) private var proAccess: ProFeatureAccess?
    /// Seerr's missing seasons (series). Optional for the same reason as
    /// `playlists`: a host without them loses the row, never crashes.
    @Environment(SeerrSession.self) private var seerr: SeerrSession?
    @Environment(SeerrRequestPresenter.self) private var seerrRequests: SeerrRequestPresenter?
    /// Opens the Watch Together sheet.
    private func presentWatchTogether(for item: BaseItemDto, nextEp: BaseItemDto?) {
        watchTogetherSheet = watchTogetherIntent(for: item, nextEp: nextEp)
    }

    /// Whether this fiche offers to START a session: the server's own
    /// `UserPolicy.syncPlayAccess` — `canCreate` is the stricter of the two
    /// rights: an account that may only *join* still sees sessions in the Home
    /// row, it just cannot open one here. This replaced a compile-time
    /// kill-switch that had been `false` since 2026-07-15.
    private var watchTogetherEnabled: Bool {
        LiveSessionsRow.canCreate(appState.currentUser?.policy?.syncPlayAccess)
    }
    #if os(iOS)
    @State private var watchTogetherPlay: WatchTogetherIntent?
    /// Set once, on arrival, when an App Intent asked to play this item.
    @State private var siriPlayback: SiriPlaybackRoute?
    #endif
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    /// Lifted from `AdminItemMenu` so SwiftUI honors the destination —
    /// `adminMenuPill` is rendered inside `detailContent`'s `LazyVStack`,
    /// and `navigationDestination` placed inside lazy containers is
    /// silently dropped by the runtime.
    @State private var adminPushIntent: AdminMenuPushIntent?
    /// Height the hero's title logo gets, or `nil` while the hero is too narrow
    /// to carry one — measured off the hero itself by `backdropSection`, see
    /// `AdaptiveLayout.detailLogoHeight(forHero:)`.
    @State private var heroLogoHeight: CGFloat?
    #endif
    /// tvOS picks versions through a `confirmationDialog` (the app's existing
    /// picker idiom — see the library sort menu); iOS uses a native `Menu`, so
    /// this flag is tvOS-only.
    #if os(tvOS)
    @State private var showVersionPicker = false
    /// The first cast card: entering the section under the action row lands
    /// on it (`defaultFocus`), not on whichever card tvOS finds nearest.
    @FocusState private var belowActionsFocused: Bool
    /// « Lecture »: where the fiche opens (`defaultFocus` on the whole column).
    @FocusState private var lectureFocused: Bool
    private var lectureFocusBinding: FocusState<Bool>.Binding? { $lectureFocused }
    /// The focus is anywhere in the action row.
    @FocusState private var actionsFocused: Bool
    /// The remote has moved the focus since the fiche opened.
    @State private var viewerMovedFocus = false
    /// « Masquer » of the missing episodes: « Afficher » hands it the focus
    /// once the block is back (`refocusHideOnShow`), else the vanished line
    /// left the fiche jumping up to « Lecture » (recette 2026-11-12).
    @FocusState private var missingHideFocused: Bool
    @State private var refocusHideOnShow = false
    private var missingHideFocusBinding: FocusState<Bool>.Binding? { $missingHideFocused }
    /// The reverse: « Masquer » hands the focus to « Afficher » — left alone,
    /// the vanished block left NO focus and a black page (recette 2026-11-12).
    @FocusState private var missingShowFocused: Bool
    private var missingShowFocusBinding: FocusState<Bool>.Binding? { $missingShowFocused }
    #else
    private var lectureFocusBinding: FocusState<Bool>.Binding? { nil }
    private var missingHideFocusBinding: FocusState<Bool>.Binding? { nil }
    private var missingShowFocusBinding: FocusState<Bool>.Binding? { nil }
    #endif

    /// Mirrors the ceiling the players hand `getPlaybackInfo`, so the version
    /// row ranks sources exactly the way playback will.
    @AppStorage(SettingsKey.render4K) private var render4K: Bool = SettingsKey.Default.render4K

    @AppStorage(SettingsKey.detailShowQualityBadges) private var showQualityBadges: Bool = SettingsKey.Default.detailShowQualityBadges
    // Both platforms now: iOS opens a `remoteTrailers` link in Safari, tvOS
    // plays a trailer the server itself holds. One setting, two mechanisms —
    // the user's intent ("show me trailers") is the same.
    @AppStorage(SettingsKey.detailShowTrailerButton) private var showTrailerButton: Bool = SettingsKey.Default.detailShowTrailerButton
    #if os(iOS)
    @Environment(\.openURL) private var openURL
    #endif

    /// Called when a playback this screen started *on someone else's behalf* —
    /// an App Intent, an inbound « Lire sur… », a Watch Together join — has been
    /// dismissed.
    ///
    /// Only `MainTabView`'s modal fallback passes it, and only because that
    /// modal exists purely to carry such a playback: the user never asked for
    /// the fiche, so leaving them parked on it behind a « Terminé » button, with
    /// the tab bar unreachable, is the presentation outliving its reason. A
    /// screen the user actually navigated to passes nothing and keeps standing.
    private let onIntentPlaybackFinished: (() -> Void)?
    /// Called each time a load that had failed starts over: « Réessayer », or
    /// the server back by itself.
    private let onReloadAfterFailure: (() -> Void)?
    /// True between an intent-driven playback starting and its player going
    /// away — so an ordinary Play press, which shares the same players, never
    /// fires the callback above.
    @State private var intentPlaybackInFlight = false
    /// Set by an inbound playback of a channel, read by the player entry point
    /// it starts — see `startChannelIntentPlayback`.
    @State private var channelPlayback: ChannelIntentPlayback?
    /// True from the moment an inbound « Lire sur… » of a CHANNEL is taken
    /// until its player has come and gone (or never came): the fiche shows its
    /// loading state meanwhile rather than a work-shaped fiche. Cleared on
    /// every exit — no user, the fiche closed during the list fetch, the player
    /// closing, a failed negotiation. A channel fiche opened WITHOUT such a
    /// request (Home « En direct ») never sets it and renders as it always did.
    @State private var channelPlaybackPending = false
    /// Card → fiche zoom (iOS) for the carousels below, one surface per
    /// section since a title can sit in two of them — see `CardZoom`.
    @Namespace private var zoomNamespace
    /// Height of the status + navigation bars over the fiche, measured on the
    /// screen (the hero, inside the scroll view, reports none): the backdrop
    /// runs up under them instead of leaving a dark band above the image.
    @State private var topBarInset: CGFloat = 0
    /// iOS: the hero's height — once it has scrolled away, the item's name
    /// takes over in the navigation bar (`HeroBarTitle`).
    @State private var heroHeight: CGFloat = 0
    @Environment(\.motionEffectsEnabled) private var motionEnabled
    /// The window, bars included, for `usesPadStage` — zero until measured.
    @State private var viewport: CGSize = .zero

    init(
        itemId: String,
        itemType: BaseItemKind = .movie,
        onIntentPlaybackFinished: (() -> Void)? = nil,
        onReloadAfterFailure: (() -> Void)? = nil
    ) {
        _viewModel = State(initialValue: MediaDetailViewModel(itemId: itemId, itemType: itemType))
        self.onIntentPlaybackFinished = onIntentPlaybackFinished
        self.onReloadAfterFailure = onReloadAfterFailure
    }

    var body: some View {
        ZStack {
            SeasonalBackdrop(cornerDecor: !drawsDecorOverPicture).ignoresSafeArea()

            if viewModel.isLoading {
                loadingView
            } else if let failure = viewModel.loadFailure {
                errorView(failure)
            } else if viewModel.isAgeRestricted {
                ageRestrictedView
            } else if channelPlaybackPending {
                // An inbound « Lire sur… » of a channel is on its way to the
                // player: the fiche only carries it (and dismisses itself when
                // that player closes), so it stays on its loading state while
                // the channel list is fetched and the stream negotiated —
                // never a hero, actions and rows built for a work.
                loadingView
            } else if let item = viewModel.item {
                detailContent(item)
            }

            if drawsDecorOverPicture {
                SeasonalTopDecor().ignoresSafeArea()
            }
        }
        .serverAbsenceSign(
            hasContent: !viewModel.isLoading && viewModel.loadFailure == nil && viewModel.item != nil, overPicture: true)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topBarInset = $0 }
        .onChange(of: viewModel.loadFailure == nil) { _, isCleared in
            if isCleared { onReloadAfterFailure?() }
        }
        #if os(iOS)
        .onGeometryChange(for: CGSize.self) {
            CGSize(width: $0.size.width, height: $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom)
        } action: { viewport = $0 }
        .navigationBarTitleDisplayMode(.inline)
        // Hosted on the body's outer ZStack — eager — so the destination
        // doesn't get swallowed by the `LazyVStack` inside `detailContent`.
        .navigationDestination(item: $adminPushIntent) { intent in
            adminMenuPushDestination(for: intent)
        }
        #endif
        .task {
            // Before the load, whose side task reads them (same wiring as the
            // search): wired after, the first load would run with Seerr off.
            viewModel.seerr = seerr
            viewModel.allowsSeerr = { [seerr, proAccess, network] in
                seerr?.isVisible(proAllows: proAccess?.allows(.requests) ?? false, isOnline: network.isOnline) ?? false
            }
            await viewModel.loadInitial(using: appState, loc: loc, cardActions: cardActions)
            // After the load, so the series → next-up resolution and the resume
            // position the request needs are already in place. Runs on BOTH
            // platforms: App Intents are iOS-only, but an inbound remote-control
            // `Play` raises the same request, and the Apple TV is that feature's
            // primary target.
            await consumeIntentPlaybackRequest()
        }
        // One signal, both platforms. Playback announces its own userData change
        // (`PlaybackReporter.reportStop`), so this screen no longer needs a
        // platform-specific hook — it used to observe `lastDismissedAt` on tvOS
        // and rely on `.task` re-running on pop for iOS, which is exactly the
        // asymmetry that left `HomeScreen` with no hook at all.
        //
        // Targeted refresh (userData / episodes / next-up) — no full reload, no
        // spinner flash. See `MediaDetailViewModel.refreshAfterPlayback`.
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxItemUserDataChanged)) { note in
            // Skip our own toggles: they already refreshed what they changed.
            guard (note.object as AnyObject?) !== viewModel else { return }
            Task { await viewModel.refreshAfterPlayback(using: appState) }
        }
        // Tier-1: the catalogue's CONTENT changed (admin metadata / identify /
        // delete, "Rafraîchir le catalogue", rating cap) — not just one item's
        // userData, so the targeted refresh above can't serve it: title,
        // overview, cast and artwork tags all move. A full `load()` is the
        // documented tier-1 answer and is what Home, la bibliothèque, Favoris
        // et l'historique already do.
        //
        // This screen is the one the admin flows are LAUNCHED FROM, and it was
        // the only one of the five not listening: `IdentifyFlowModel.apply`
        // posts tier-1 and then pops straight back here, onto a screen still
        // rendering the DTO it loaded before the change. Nothing re-fetched it —
        // `.task` goes through `loadInitial`, latched by `hasLoaded` — so an
        // applied change stayed invisible until the app was relaunched. Before
        // `5306dcf` that `.task` re-ran a full `load()` on every reappearance,
        // which masked the gap; removing it (rightly, for the player pop) left
        // this hole behind.
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxShouldRefreshCatalogue)) { note in
            // The server is back: the title itself has not changed, what was
            // watched may have. No spinner over a fiche being read.
            if ServerAbsence.isReturn(note), viewModel.item != nil, viewModel.loadFailure == nil {
                Task { await viewModel.refreshAfterPlayback(using: appState) }
                return
            }
            if ServerAbsence.visiblePageIsFresh(note) { return }
            Task { await reload() }
        }
        // tvOS `.sheet` renders a cramped narrow modal — same split as every
        // other modal on this screen (`WatchTogetherPresentation`, the version
        // dialog): a full-screen cover there, a sheet on iOS.
        #if os(iOS)
        .sheet(item: $episodeOverview) { ep in
            EpisodeOverviewSheet(item: ep)
                .environment(themeManager)
        }
        #else
        .fullScreenCover(item: $episodeOverview) { ep in
            EpisodeOverviewSheet(item: ep)
                .environment(themeManager)
                .environment(loc)
        }
        #endif
        .modifier(SubtitleSearchPresentation(
            target: $subtitleSearch, appState: appState, themeManager: themeManager, loc: loc, toast: toast))
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxSubtitlesAdded)) { note in
            guard let id = note.object as? String else { return }
            Task { await viewModel.refreshTracks(of: id, using: appState) }
        }
        .modifier(WatchTogetherPresentation(
            sheet: $watchTogetherSheet,
            appState: appState,
            themeManager: themeManager,
            loc: loc,
            toast: toast,
            network: network,
            // Hand off to the lobby rather than to playback. Deferred by one
            // main-actor slice because the sheet calls `dismiss()` immediately
            // before this, and raising a second presentation inside the first
            // one's dismissal is how SwiftUI drops it silently.
            onStart: { intent in
                Task { @MainActor in
                    guard SyncPlayController.shared.openingItemId == nil else { return }
                    watchTogetherLobby = intent
                }
            }
        ))
        // The group's film opens from the root, which closes what is up here
        // through UIKit (`dismissPresentations`). These two are told first:
        // still set when the film's fiche went up, SwiftUI drew the lobby again
        // in its place, and nothing could be presented from this tab afterwards.
        .onChange(of: SyncPlayController.shared.openingItemId) { _, opening in
            guard opening != nil else { return }
            watchTogetherSheet = nil
            watchTogetherLobby = nil
        }
        .fullScreenCover(item: $watchTogetherLobby) { intent in
            WatchTogetherLobby(
                itemId: intent.itemId,
                title: intent.title,
                // `backdropPixelWidth`, the same width this screen's own
                // backdrop asks for — `screenPixelWidth` is uncapped, so on an
                // iPad Pro the lobby requested a width nothing else did and
                // re-downloaded the image the fiche behind it had just cached
                // (Nuke keys on the URL).
                backdropURL: viewModel.item?.backdropItemID.map {
                    appState.imageBuilder.imageURL(
                        itemId: $0, imageType: .backdrop,
                        maxWidth: ImageURLBuilder.backdropPixelWidth,
                        tag: viewModel.item?.backdropImageTagValue
                    )
                },
                onStart: {
                    // Remember the intent, then close — and start playback
                    // only once the cover is GONE (see the `onDisappear`
                    // below), never from inside its dismissal. Raising a
                    // presentation while another is dismissing is the hazard
                    // the sheet → lobby hop above already documents; here it
                    // would be a `navigationDestination` push on iOS and the
                    // coordinator's own cover on tvOS, i.e. the same shape.
                    // Sequencing it after the dismissal costs nothing and
                    // removes the question.
                    pendingWatchTogetherStart = intent
                    watchTogetherLobby = nil
                }
            )
            .environment(appState)
            .environment(themeManager)
            .environment(loc)
            .environment(toast)
            .environment(network)
            // Fires once the cover is actually gone, which is the earliest
            // moment a push (or the tvOS coordinator's own cover) can land.
            .onDisappear {
                guard let pending = pendingWatchTogetherStart else { return }
                pendingWatchTogetherStart = nil
                Task { @MainActor in
                    let session = SyncPlayController.shared
                    // A group joined idle has no film yet: this one. Without
                    // it the server never left Idle, and nothing told the
                    // player to start (black screen, endless spinner).
                    if session.currentItemId == nil {
                        await session.setQueue(
                            itemId: pending.itemId,
                            startPositionTicks: SyncPlayJoinStart.queueStartTicks(resumeTicks: pending.startTicks))
                    }
                    guard session.openingItemId == nil else { return }
                    startWatchTogether(pending)
                }
            }
        }
        #if os(iOS)
        .navigationDestination(item: $watchTogetherPlay) { intent in
            VideoPlayerView(
                itemId: intent.itemId, title: intent.title, startTime: intent.startTime, forSession: true,
                syncPlayTitleCount: intent.syncPlayTitleCount
            )
        }
        .navigationDestination(item: $siriPlayback) { route in
            siriPlaybackDestination(route)
        }
        #endif
        // The player raised on someone else's behalf has gone away — tell the
        // host that only existed to carry it. Two platforms, two signals for
        // the same fact: iOS pops a `navigationDestination` (the binding goes
        // back to nil), tvOS dismisses a UIKit modal the coordinator owns.
        #if os(tvOS)
        .onChange(of: coordinator.playerDismissals) { _, _ in
            channelPlaybackPending = false
            guard intentPlaybackInFlight else { return }
            intentPlaybackInFlight = false
            onIntentPlaybackFinished?()
        }
        // Given up, or its negotiation failed (the coordinator raised its
        // alert): no player will ever close. The fiche stops spinning and
        // shows what it shows for that item, and the next playback, started
        // from it by hand, is nobody else's. The host is not told: closing it
        // would take the alert down, and Menu already goes back from it.
        .onChange(of: coordinator.playbackFailures) { _, _ in
            channelPlaybackPending = false
            intentPlaybackInFlight = false
        }
        #else
        .onChange(of: siriPlayback) { _, new in
            if new == nil { channelPlaybackPending = false }
            guard new == nil, intentPlaybackInFlight else { return }
            intentPlaybackInFlight = false
            onIntentPlaybackFinished?()
        }
        #endif
        // tvOS: this screen is only ever pushed, so the Menu button must pop it.
        .tvPushedScreen()
        #if os(tvOS)
        // The page opens at its top, where tvOS shows the tab bar: it stood
        // over the picture and took 157 pt from the text.
        .toolbar(.hidden, for: .tabBar)
        #endif
    }

    #if os(iOS)
    /// The player an inbound request pushes. Episode navigation is resolved
    /// here rather than being carried in the route: `EpisodeNavigator` isn't
    /// `Hashable`, and by this point the view model holds the maps anyway. A
    /// channel takes the zapping fetched for it instead, and no version.
    @ViewBuilder
    private func siriPlaybackDestination(_ route: SiriPlaybackRoute) -> some View {
        if let live = channelPlayback, live.channelId == route.itemId {
            VideoPlayerView(
                itemId: route.itemId,
                title: route.title,
                startTime: route.startTime,
                previousEpisode: live.navigation.previous,
                nextEpisode: live.navigation.next,
                episodeNavigator: live.navigation.navigator,
                liveChannels: live.provider
            )
        } else {
            let nav = episodeNavigation(for: route.itemId)
            VideoPlayerView(
                itemId: route.itemId,
                title: route.title,
                startTime: route.startTime,
                previousEpisode: nav.previous,
                nextEpisode: nav.next,
                episodeNavigator: nav.navigator,
                mediaSourceId: viewModel.item.flatMap { selectedSourceId(forPlaying: route.itemId, in: $0) },
                forSession: route.forSession,
                syncPlayTitleCount: route.syncPlayTitleCount
            )
        }
    }
    #endif

    /// tvOS: the fiche's picture fills the screen, so the season's frost goes in
    /// FRONT of it, as on Home — behind, the picture would hide it.
    private var drawsDecorOverPicture: Bool {
        #if os(tvOS)
        !viewModel.isLoading && viewModel.errorMessage == nil && !viewModel.isAgeRestricted
            && !channelPlaybackPending && viewModel.item != nil
        #else
        false
        #endif
    }

    /// The fiche's loading state.
    private var loadingView: some View {
        LoadingStateView()
            #if os(tvOS)
            // Something must hold focus while the fiche loads: pushed
            // inside a cover whose root owns Menu (Réglages → Compte →
            // Favoris), a fiche with nothing focusable left focus on
            // the covered root, and Menu closed the whole cover instead
            // of popping (the cover RULE: ≥ 1 focusable in EVERY state).
            .focusable()
            .focusEffectDisabled()
            #endif
    }

    /// Kicks off playback once a Watch Together group is created/joined. tvOS
    /// drives the coordinator (its normal play path); iOS pushes `VideoPlayerView`.
    private func startWatchTogether(_ intent: WatchTogetherIntent) {
        #if os(tvOS)
        coordinator.play(
            itemId: intent.itemId, title: intent.title, startTime: intent.startTime,
            forSession: true, using: appState
        )
        #else
        watchTogetherPlay = intent
        watchTogetherPlay?.syncPlayTitleCount = SyncPlayController.shared.titleCount
        #endif
    }

    /// Builds the play target for Watch Together: the resolved next-up episode
    /// for a series, else the item itself.
    ///
    /// `startTime` used to be a hardcoded `nil`, so opening a session on a
    /// half-watched film restarted it from zero — and, two minutes later,
    /// overwrote the host's resume point server-side. It now reads the same
    /// resolution the Play button one row above uses, i.e. the one resume rule
    /// (`CardPlayTargetResolver.isResumable`).
    private func watchTogetherIntent(for item: BaseItemDto, nextEp: BaseItemDto?) -> WatchTogetherIntent {
        let target = nextEp ?? item
        let resolved = resolvedPlayTarget(for: item)
        return WatchTogetherIntent(
            itemId: target.id ?? item.id ?? viewModel.itemId,
            title: target.name ?? item.name ?? "",
            startTime: resolved.startSeconds,
            startTicks: resolved.startTicks
        )
    }

    // MARK: - Detail Content

    #if os(tvOS)
    /// The stage (picture, text, actions) and the first row share the first
    /// screen — see `MediaDetailTVStage`. A plain `VStack`: the episodes row is
    /// lazy, and a lazy stack never holds another (`docs/rules/media-library.md`).
    private func detailContent(_ item: BaseItemDto) -> some View {
        let backdrop = tvBackdropURL(item)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    tvStage(item, backdrop: backdrop)
                        .id(Self.tvStageID)
                    tvRows(item)
                }
                // Entering the fiche lands on « Lecture ». Opened right after a
                // press (Réglages → Seerr → Signalements → « Voir la fiche »), the
                // engine treats the first pick as user-initiated, and the rows' own
                // default won it (recette 2026-11-11). This outer one answers first.
                .defaultFocus($lectureFocused, true, priority: .userInitiated)
                .background(alignment: .top) {
                    MediaDetailTVBackdrop(url: backdrop, topInset: topBarInset)
                }
            }
            .scrollClipDisabled()
            // Its tab selected again in the bar, the fiche hides that bar with
            // the focus in it: nothing on screen had it any more. A return
            // from a pushed page finds the focus in no bar, and keeps it.
            .onAppear {
                guard TVTopBarFocus.barHoldsFocus else { return }
                Task { @MainActor in
                    proxy.scrollTo(Self.tvStageID, anchor: .top)
                    lectureFocused = true
                }
            }
            // A collection's « Tout lire » waits for its films, and the focus
            // had landed on the next button. It takes it back, unless the
            // viewer has moved meanwhile.
            .onChange(of: isPlayableType) { _, playable in
                guard playable, actionsFocused, !viewerMovedFocus else { return }
                Task { @MainActor in lectureFocused = true }
            }
            // Back up from a lower row, the engine scrolls just enough to show
            // the button: the title stayed off screen. The whole row counts: an
            // empty collection has no « Lecture ». Only for an Up: a focus
            // that merely passes by « Lecture » (« Masquer » removing itself
            // before « Afficher » takes over) must not take the page away.
            .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { note in
                let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
                if let heading = context?.focusHeading, !heading.isEmpty { viewerMovedFocus = true }
                guard context?.focusHeading == .up else { return }
                // Next turn: `actionsFocused` has not settled for this update yet.
                Task { @MainActor in
                    guard actionsFocused else { return }
                    withAnimation(CinemaMotion.gated(.smooth(duration: 0.35), enabled: motionEnabled)) {
                        proxy.scrollTo(Self.tvStageID, anchor: .top)
                    }
                }
            }
        }
        // « Afficher » pressed: the line goes once the block is drawn, and
        // its « Masquer » takes the focus — next turn, once it exists.
        .onChange(of: viewModel.missingEpisodesHidden) { _, hidden in
            guard !hidden, refocusHideOnShow else { return }
            refocusHideOnShow = false
            Task { @MainActor in missingHideFocused = true }
        }
    }

    private static let tvStageID = "detail.stage"

    private func tvBackdropURL(_ item: BaseItemDto) -> URL? {
        guard item.hasBackdropImage, let id = item.backdropItemID else { return nil }
        return appState.imageBuilder.imageURL(
            itemId: id, imageType: .backdrop, maxWidth: ImageURLBuilder.backdropPixelWidth,
            tag: item.backdropImageTagValue)
    }

    /// Everything on the picture. What « Lecture » opens (episode, progress,
    /// version, quality) stands right above it; the actions are one full-width
    /// focus section landing on it, so Up from ANY card of the first row does.
    private func tvStage(_ item: BaseItemDto, backdrop: URL?) -> some View {
        // An episode's or a season's fiche is titled by its own name.
        let logo = item.type == .episode ? nil : item.titleLogo?.url(appState.imageBuilder)
        return MediaDetailTVStage(topInset: topBarInset, backdropURL: backdrop, logoURL: logo) { fit, logoPhase in
            VStack(alignment: .leading, spacing: 0) {
                tvMetaLine(item)
                MediaDetailTVTitle(title: item.name ?? "", logo: logoPhase, fit: fit)
                    .frame(maxWidth: CinemaTVLayout.homeHeroTextMaxWidth, alignment: .leading)
                    .padding(.top, CinemaSpacing.spacing2)
                if hidesSynopsis(of: item) {
                    HiddenSynopsis { revealSynopsis(of: item) }
                        .padding(.top, CinemaSpacing.spacing3)
                } else if let overview = item.overview, !overview.isEmpty {
                    MediaDetailTVSynopsis(overview: overview, lines: fit.overviewLines) {
                        episodeOverview = EpisodeOverviewItem(
                            id: item.id ?? viewModel.itemId, title: item.name ?? "", overview: overview)
                    }
                    .padding(.top, CinemaSpacing.spacing3)
                }
            }
        } tags: {
            tvPlayLine(item)
            tvTagLine(item)
        } actions: {
            actionButtons(item)
                .focused($actionsFocused)
                .frame(maxWidth: .infinity, alignment: .leading)
                .defaultFocus($lectureFocused, true, priority: .userInitiated)
                .focusSection()
                .padding(.top, CinemaSpacing.spacing5)
        }
    }

    /// Year, duration or seasons, genres, ratings and network on ONE line; the
    /// genres give way first.
    private func tvMetaLine(_ item: BaseItemDto) -> some View {
        let genres = item.genres ?? []
        return ViewThatFits(in: .horizontal) {
            ForEach(Array(stride(from: min(3, genres.count), through: 0, by: -1)), id: \.self) { count in
                HStack(spacing: CinemaSpacing.spacing4) {
                    HStack(spacing: CinemaSpacing.spacing2) {
                        if let rating = item.officialRating {
                            RatingBadge(rating: rating, heroFontSize: metadataFontSize * 0.85)
                        }
                        Text((metadataParts(item) + genres.prefix(count)).joined(separator: " · "))
                            .font(.system(size: metadataFontSize, weight: .medium))
                            .lineLimit(1)
                    }
                    ratingsRow(item)
                }
            }
        }
        .heroMetaStyle()
        .homeHeroTextShadow()
    }

    @ViewBuilder
    private func tvPlayLine(_ item: BaseItemDto) -> some View {
        let target = resolvedPlayTarget(for: item)
        let label = nextEpisodeLabel(target.nextEpisode)
        if isPlayableType, label != nil || target.showResume {
            MediaDetailTVPlayLine(
                episodeLabel: label,
                progress: target.showResume ? target.progress : nil,
                remainingText: target.showResume ? loc.remainingTime(minutes: target.remainingMinutes) : nil
            )
            .padding(.top, CinemaSpacing.spacing4)
        }
    }

    /// The version choice — before pressing play — then the quality of the one
    /// that will play.
    @ViewBuilder
    private func tvTagLine(_ item: BaseItemDto) -> some View {
        let sources = versionSources(item)
        let labels = showQualityBadges
            ? MediaQualityBadges.badgeLabels(for: versionTarget(item), source: selectedSource(item)) : []
        let searchSubtitles = subtitleSearchAction(for: versionTarget(item))
        if !labels.isEmpty || !sources.isEmpty || searchSubtitles != nil {
            HStack(spacing: CinemaSpacing.spacing2) {
                if let selected = selectedSource(item) {
                    tvVersionChip(item, sources: sources, selected: selected)
                }
                if let searchSubtitles {
                    MediaDetailTVVersionChip(
                        value: loc.localized("subtitles.search.action"), icon: "captions.bubble", action: searchSubtitles)
                        .accessibilityLabel(subtitleSearchLabel(item))
                }
                ForEach(labels, id: \.self) { MediaDetailTVTag(label: $0) }
            }
            .padding(.top, CinemaSpacing.spacing3)
        }
    }

    private func tvVersionChip(_ item: BaseItemDto, sources: [MediaSourceInfo], selected: MediaSourceInfo) -> some View {
        let index = sources.firstIndex { $0.id == selected.id } ?? 0
        return MediaDetailTVVersionChip(value: versionLabel(selected, index: index)) {
            showVersionPicker = true
        }
        .accessibilityLabel(loc.localized("detail.version"))
        .accessibilityValue(versionRowValue(selected, index: index))
        .accessibilityHint(loc.localized("detail.version.hint"))
        .confirmationDialog(
            versionRowTitle(item), isPresented: $showVersionPicker, titleVisibility: .visible
        ) {
            ForEach(Array(sources.enumerated()), id: \.offset) { index, source in
                Button(versionPickerLabel(source, index: index)) {
                    if let id = source.id { viewModel.selectMediaSource(id, for: versionTarget(item).id ?? "") }
                }
            }
            Button(loc.localized("action.cancel"), role: .cancel) {}
        }
    }

    /// Under the picture: the episodes (their own focus section, entered on the
    /// episode to watch), then one section entered on the first cast card — so
    /// Down from the actions always finds the first row, whichever it is.
    private func tvRows(_ item: BaseItemDto) -> some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing6) {
            if viewModel.resolvedType == .series, !viewModel.seasons.isEmpty {
                seasonsSection(item)
            }
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing6) {
                castSection(item)
                studioLine(item)
                    .padding(.horizontal, contentPadding)
                relatedSections
                Spacer(minLength: 80)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .defaultFocus($belowActionsFocused, true, priority: .userInitiated)
            .focusSection()
        }
        .padding(.top, MediaDetailStageGeometry.firstRowGap)
    }
    #else
    private func detailContent(_ item: BaseItemDto) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if usesPadStage {
                    padStage(item)
                    padRows(item)
                } else {
                    // Backdrop hero
                    backdropSection(item)

                    stackedBelowHeroContent(item)
                }
            }
        }
        .modifier(HeroBarTitle(
            title: item.name ?? "", heroHeight: heroHeight, font: CinemaFont.label(.large), isNavigationTitle: false))
    }

    // MARK: iPad, full screen

    /// The full-screen fiche: a wide enough window of an iPad — see
    /// `MediaDetailPadLayout`. Everything else keeps the stacked fiche.
    private var usesPadStage: Bool {
        MediaDetailPadLayout.usesStage(isRegularWidth: sizeClass == .regular, viewport: viewport)
    }

    /// Everything on the picture: title, one line of facts, synopsis, what
    /// « Lecture » opens, then the actions on one line.
    private func padStage(_ item: BaseItemDto) -> some View {
        let backdrop: URL? = item.hasBackdropImage ? item.backdropItemID.flatMap {
            appState.imageBuilder.imageURL(
                itemId: $0, imageType: .backdrop, maxWidth: ImageURLBuilder.backdropPixelWidth,
                tag: item.backdropImageTagValue)
        } : nil
        // An episode's or a season's fiche is titled by its own name.
        let logo = item.type == .episode ? nil : item.titleLogo?.url(appState.imageBuilder)
        let textWidth = MediaDetailPadLayout.textMaxWidth(viewport: viewport)
        return MediaDetailPadStage(
            backdropURL: backdrop, logoURL: logo, isSeries: viewModel.resolvedType == .series,
            topInset: topBarInset, viewport: viewport
        ) { logoPhase in
            MediaDetailPadTitle(title: item.name ?? "", logo: logoPhase)
                .frame(maxWidth: textWidth, alignment: .leading)
            padMetaLine(item)
                .padding(.top, 14)
            if hidesSynopsis(of: item) {
                HiddenSynopsis(font: CinemaFont.dynamicBody) { revealSynopsis(of: item) }
                    .padding(.top, 12)
            } else if let overview = item.overview, !overview.isEmpty {
                MediaDetailPadSynopsis(
                    overview: overview, width: min(textWidth, max(0, viewport.width - contentPadding * 2))
                ) {
                    episodeOverview = EpisodeOverviewItem(
                        id: item.id ?? viewModel.itemId, title: item.name ?? "", overview: overview)
                }
                .padding(.top, 12)
            }
            padPlayLine(item)
            if !versionSources(item).isEmpty || subtitleSearchAction(for: versionTarget(item)) != nil {
                chipLine {
                    versionMenu(item) { selected, index in padVersionChip(item, selected: selected, index: index) }
                    subtitleSearchChip(item, minHeight: 36)
                }
                .padding(.top, 14)
            }
            padActionRow(item)
                .padding(.top, 18)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heroHeight = $0 }
    }

    /// Rating, year, length or seasons, genres, scores, channel, then the
    /// quality of what « Lecture » opens — on one line where it holds.
    private func padMetaLine(_ item: BaseItemDto) -> some View {
        let quality = showQualityBadges
            ? MediaQualityBadges.badgeLabels(for: versionTarget(item), source: selectedSource(item)) : []
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: CinemaSpacing.spacing3) {
                padFacts(item).lineLimit(1)
                ratingsRow(item)
                padQuality(quality, item).lineLimit(1)
            }
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                HStack(spacing: CinemaSpacing.spacing3) {
                    padFacts(item).lineLimit(1)
                    ratingsRow(item)
                }
                padQuality(quality, item)
            }
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                padFacts(item)
                ratingsRow(item)
                padQuality(quality, item)
            }
        }
        .font(CinemaFont.dynamicLabel(.small))
        .heroMetaStyle()
    }

    @ViewBuilder
    private func padFacts(_ item: BaseItemDto) -> some View {
        let facts = metadataParts(item) + (item.genres ?? []).prefix(3)
        if item.officialRating != nil || !facts.isEmpty {
            HStack(spacing: CinemaSpacing.spacing2) {
                if let rating = item.officialRating { RatingBadge(rating: rating) }
                if !facts.isEmpty { Text(facts.joined(separator: " · ")) }
            }
        }
    }

    /// The button names the episode this describes; VoiceOver hears it here.
    @ViewBuilder
    private func padQuality(_ labels: [String], _ item: BaseItemDto) -> some View {
        if !labels.isEmpty {
            Text(labels.joined(separator: " · "))
                .accessibilityLabel(([episodeCode(item)].compactMap { $0 } + labels).joined(separator: ", "))
        }
    }

    @ViewBuilder
    private func padPlayLine(_ item: BaseItemDto) -> some View {
        let target = resolvedPlayTarget(for: item)
        let name = target.nextEpisode?.name
        if isPlayableType, name != nil || target.showResume {
            MediaDetailPadPlayLine(
                name: name,
                progress: target.showResume ? target.progress : nil,
                remainingText: target.showResume ? loc.remainingTime(minutes: target.remainingMinutes) : nil
            )
            .padding(.top, 14)
        }
    }

    private func padVersionChip(_ item: BaseItemDto, selected: MediaSourceInfo, index: Int) -> some View {
        HStack(spacing: CinemaSpacing.spacing2) {
            Text("\(versionRowTitle(item)) · \(versionRowValue(selected, index: index))")
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(CinemaColor.onSurface)
            Image(systemName: "chevron.up.chevron.down")
                .foregroundStyle(themeManager.accent)
        }
        .font(CinemaFont.dynamicLabel(.small))
        .padding(.horizontal, CinemaSpacing.spacing3)
        .frame(minHeight: 36)
        .background(.ultraThinMaterial, in: Capsule())
        .versionAccessibility(value: versionRowValue(selected, index: index), loc: loc)
    }

    /// One line: « Admin », then « Depuis le début », lose their words before
    /// the row wraps (large text).
    private func padActionRow(_ item: BaseItemDto) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { padActions(item, beginningLabel: true, adminLabel: true) }
            HStack(spacing: 10) { padActions(item, beginningLabel: true, adminLabel: false) }
            HStack(spacing: 10) { padActions(item, beginningLabel: false, adminLabel: false) }
            FlowLayout(spacing: 10) { padActions(item, beginningLabel: false, adminLabel: false) }
        }
    }

    @ViewBuilder
    private func padActions(_ item: BaseItemDto, beginningLabel: Bool, adminLabel: Bool) -> some View {
        let target = resolvedPlayTarget(for: item)
        if isPlayableType {
            playSection(item, target: target, inline: beginningLabel ? .label : .icon)
        }
        secondaryActionCells(for: item, nextEp: target.nextEpisode)
        if showsAdminMenu {
            if adminLabel {
                adminMenuPill(for: item, verticalPadding: 4)
            } else {
                adminMenu(for: item)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
        }
    }

    /// Under the picture: the episodes first, then the cast and the similar
    /// titles, then the rest in the stacked fiche's order.
    private func padRows(_ item: BaseItemDto) -> some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing6) {
            if viewModel.resolvedType == .series, !viewModel.seasons.isEmpty {
                seasonsSection(item)
            }
            castSection(item)
            studioLine(item)
                .padding(.horizontal, contentPadding)
            // A collection's fiche exists for what it contains.
            if viewModel.resolvedType == .boxSet {
                collectionSections
                similarSection
            } else {
                similarSection
                collectionSections
            }
            endSagaSection
            Spacer(minLength: 80)
        }
        .padding(.top, CinemaSpacing.spacing5)
    }

    // MARK: Stacked (iPhone, narrow windows)

    @ViewBuilder
    private func stackedBelowHeroContent(_ item: BaseItemDto) -> some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing6) {
            actionSections(item)
            readingSections(item)

            castSection(item)
            if viewModel.resolvedType == .series, !viewModel.seasons.isEmpty {
                seasonsSection(item)
            }
            relatedSections

            Spacer(minLength: 80)
        }
        .padding(.top, CinemaSpacing.spacing4)
    }

    /// Actions, admin menu, versions.
    @ViewBuilder
    private func actionSections(_ item: BaseItemDto) -> some View {
        // Action buttons
        actionButtons(item)

        if showsAdminMenu || subtitleSearchAction(for: versionTarget(item)) != nil {
            chipLine {
                if showsAdminMenu { adminMenuPill(for: item, verticalPadding: 2) }
                subtitleSearchChip(item, minHeight: 44)
            }
            .padding(.horizontal, contentPadding)
        }

        // Version picker — only for multi-source items (see `versionSources`).
        versionMenu(item) { selected, index in
            versionRowLabel(selected, index: index, title: versionRowTitle(item))
        }
        .padding(.horizontal, contentPadding)
    }

    /// The reading part: badges, synopsis, studio.
    @ViewBuilder
    private func readingSections(_ item: BaseItemDto) -> some View {
        // Quality badges — described for the version that will actually play,
        // not `mediaSources.first`, so the row and the picker never disagree.
        if showQualityBadges {
            MediaQualityBadges(item: versionTarget(item), source: selectedSource(item), prefix: episodeCode(item))
                .padding(.horizontal, contentPadding)
        }

        // Overview — Dynamic Type-aware since users read this prose.
        if hidesSynopsis(of: item) {
            HiddenSynopsis(font: CinemaFont.dynamicBody) { revealSynopsis(of: item) }
                .padding(.horizontal, contentPadding)
        } else if let overview = item.overview {
            Text(overview)
                .font(CinemaFont.dynamicBody)
                .frame(maxWidth: readingMaxWidth, alignment: .leading)
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .padding(.horizontal, contentPadding)
        }

        // Studio / Network
        studioLine(item)
            .frame(maxWidth: readingMaxWidth, alignment: .leading)
            .padding(.horizontal, contentPadding)
    }

    #endif

    @ViewBuilder
    private func castSection(_ item: BaseItemDto) -> some View {
        if let people = item.people, !people.isEmpty {
            #if os(tvOS)
            MediaDetailCastSection(people: people, firstCardFocus: $belowActionsFocused).equatable()
            #else
            MediaDetailCastSection(people: people).equatable()
            #endif
        }
    }

    /// The collection, its missing films and the similar titles.
    @ViewBuilder
    private var relatedSections: some View {
        collectionSections
        similarSection
        endSagaSection
    }

    @ViewBuilder
    private var collectionSections: some View {
        // Collection ("Part of: …") — movies that share a BoxSet. The saga's
        // missing films go at its END: no owned card moves when Seerr answers.
        if !viewModel.collectionItems.isEmpty {
            MediaDetailSimilarSection(
                items: viewModel.collectionItems,
                cardWidth: similarCardWidth,
                titleOverride: String(
                    format: loc.localized("detail.partOf"),
                    viewModel.collectionName ?? ""
                ),
                trailing: viewModel.sagaPlacement == .appendedToPartOfRow ? missingSaga : .hidden,
                onRequestMissing: requestSagaFilm,
                onRequestAllMissing: requestAllSagaFilms
            ).equatable()
            .cardZoomScope(zoomNamespace, surface: "detail.partOf")
        }

        // What a collection CONTAINS — the section a BoxSet's fiche exists for,
        // standing where "Similar titles" does on a work. Reuses the same
        // carousel deliberately: it already carries card context menus and the
        // push to each member's own fiche.
        if !viewModel.collectionChildren.isEmpty {
            MediaDetailSimilarSection(
                items: viewModel.collectionChildren,
                cardWidth: similarCardWidth,
                titleOverride: loc.localized("detail.collection.contents")
            ).equatable()
            .cardZoomScope(zoomNamespace, surface: "detail.contents")
        }

        // The films of the saga the collection lacks: right after what it
        // contains, never above it.
        if viewModel.sagaPlacement == .afterCollectionContents {
            missingSagaRow(title: loc.localized("seerr.saga.title"))
        }
    }

    @ViewBuilder
    private var similarSection: some View {
        if !viewModel.similarItems.isEmpty {
            MediaDetailSimilarSection(items: viewModel.similarItems, cardWidth: similarCardWidth).equatable()
                .cardZoomScope(zoomNamespace, surface: "detail.similar")
        }
    }

    @ViewBuilder
    private var endSagaSection: some View {
        // A film with no « Fait partie de » row but a TMDb collection: its
        // saga's films at the very END of the fiche, so nothing above moves.
        if viewModel.sagaPlacement == .endOfFiche {
            missingSagaRow(title: viewModel.sagaName.map { loc.localized("seerr.saga.titleNamed", $0) }
                ?? loc.localized("seerr.saga.title"))
        }
    }

    // MARK: - Backdrop

    #if os(iOS)
    /// The hero's title: the provider's logo artwork where it exists AND the
    /// hero has room for it, the item name otherwise.
    ///
    /// Only from `AdaptiveLayout.detailLogoMinHeroWidth` (iPad, iPhone in
    /// landscape): narrower, the logo would shrink to a width where its own
    /// typography stops being legible, and the text title already reads well at
    /// arm's length. The Apple TV has its own (`MediaDetailTVTitle`).
    @ViewBuilder
    private func titleBlock(_ item: BaseItemDto) -> some View {
        if item.hasLogoImage, let id = item.id, let box = logoBox {
            CinemaLazyImage(
                url: appState.imageBuilder.imageURL(
                    itemId: id, imageType: .logo,
                    maxWidth: 700, tag: item.logoImageTagValue
                ),
                fallbackIcon: nil,
                // Transparent: the logo sits over the backdrop, so an opaque
                // fallback would paint a grey slab while it loads.
                fallbackBackground: .clear,
                contentMode: .fit
            )
            // Height-led: a logo's width varies enormously between titles, so
            // pinning the width would make one mark tower over the next. The
            // height is a FIXED proposal rather than a ceiling, so a `.fit`
            // image can never fall back to its natural pixel size. Known limit,
            // not fixable here: a logo asset whose mark fills a corner of a
            // mostly-transparent canvas (measured 2026-09-09 on the demo
            // library: 94 × 32 px of ink on a 700 × 238 canvas) still renders
            // as a sliver — that is the artwork, and the fix is a better logo.
            .frame(height: box.height)
            .frame(maxWidth: box.maxWidth, alignment: .leading)
            // A logo carries no text VoiceOver can read: one element, named
            // after the work, exactly what the text title would have said.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.name ?? "")
        } else {
            titleText(item)
        }
    }

    /// The logo's height-led box, or `nil` where the hero can't carry a logo.
    private var logoBox: (height: CGFloat, maxWidth: CGFloat)? {
        heroLogoHeight.map { ($0, AdaptiveLayout.detailLogoMaxWidth) }
    }

    private func titleText(_ item: BaseItemDto) -> some View {
        Text(item.name ?? "")
            .heroTitleStyle(size: detailTitleSize, uppercase: false)
            .foregroundStyle(CinemaColor.onSurface)
            .lineLimit(2)
    }

    /// Layout-bound: a hero clamped to a viewport fraction cannot follow Dynamic
    /// Type past `CinemaDynamicType.layoutCap` without pushing its own badges
    /// and title out of the frame. The synopsis lives OUTSIDE it and scales fully.
    private func backdropSection(_ item: BaseItemDto) -> some View {
        backdropSectionContent(item).layoutBoundDynamicType()
    }

    @ViewBuilder
    private func backdropSectionContent(_ item: BaseItemDto) -> some View {
        // `Color.clear` sizing driver with the backdrop, gradient and title
        // layered as overlays — the pattern of `HomeScreen.heroSection` and
        // `LibraryHeroSection`. Overlays cannot grow the parent. The previous
        // ZStack took the `.fill` backdrop's natural height (width × 9/16, so
        // ≈ 774 pt on a landscape 13" iPad) against a 460 pt frame, was centred
        // in it and clipped: the title logo was cut in half and the genres
        // pushed out of the bottom of the hero.
        Color.clear
            .frame(maxWidth: .infinity)
            // iPad hardening: clamp the backdrop to ~55% of the scroll viewport
            // so action buttons / overview stay reachable in short Stage Manager
            // or Split View windows. Full-screen sizes resolve to `backdropHeight`.
            .containerRelativeFrame(.vertical) { length, _ in
                min(backdropHeight, length * 0.55)
            }
            // Measured AFTER the clamp, so the logo is sized against the hero the
            // user actually sees — wide enough to carry one at all, and short
            // enough that it must shrink (iPhone in landscape).
            .onGeometryChange(for: CGFloat?.self) { proxy in
                AdaptiveLayout.detailLogoHeight(forHero: proxy.size)
            } action: { height in
                heroLogoHeight = height
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heroHeight = $0 }
            .overlay {
                Group {
                    if item.hasBackdropImage, let backdropId = item.backdropItemID {
                        CinemaLazyImage(
                            url: appState.imageBuilder.imageURL(itemId: backdropId, imageType: .backdrop, maxWidth: ImageURLBuilder.backdropPixelWidth, tag: item.backdropImageTagValue),
                            fallbackIcon: nil,
                            fallbackBackground: CinemaColor.surfaceContainerLow,
                            // The card → fiche zoom owns this moment.
                            fadesIn: false
                        )
                        .accessibilityHidden(true)
                    } else {
                        BackdropFallbackView()
                    }
                }
                // Parallax (iOS): the IMAGE scrolls slower than the page, inside
                // the clipped box — the gradient and the box's bottom edge stay put.
                .heroBackdropBleed(topExtension: topBarInset, parallax: motionEnabled)
                .heroShadeEnd(topInset: topBarInset, foot: heroTextFoot)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: detailHeroSpacing) {
                    // Badges
                    HStack(spacing: 8) {
                        if let rating = item.officialRating {
                            RatingBadge(rating: rating)
                        }

                        metadataLine(item)
                    }
                    .foregroundStyle(CinemaColor.onSurfaceVariant)

                    // Title — the work's own logo when the server holds one, since
                    // that is the mark a viewer recognises from the couch, and text
                    // otherwise. Most libraries have no logo, so the fallback is the
                    // ordinary case, not an error path.
                    titleBlock(item)

                    // Genres
                    if let genres = item.genres, !genres.isEmpty {
                        Text(genres.prefix(3).joined(separator: " · "))
                            .font(.system(size: genreFontSize, weight: .medium))
                            .foregroundStyle(themeManager.accent)
                    }

                    // Community + critic ratings (audience on left, critics on right)
                    ratingsRow(item)
                }
                .padding(.horizontal, contentPadding)
                .padding(.top, contentPadding)
                .padding(.bottom, heroTextFoot)
                // Filled and clipped to the hero itself: in a short hero (iPhone
                // landscape) the title block can outgrow it, and the driver no
                // longer clips — the backdrop clips itself, wider than the
                // driver (`heroBackdropBleed`).
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .clipped()
                // The hero text fades out as it leaves; the bar title takes over.
                .visualEffect { [motionEnabled] content, proxy in
                    content.opacity(motionEnabled
                        ? ScrollMotion.heroTitleOpacity(scrolled: -proxy.frame(in: .scrollView).minY,
                                                        heroHeight: proxy.size.height) : 1)
                }
            }
    }
    #endif

    // MARK: - Ratings Row (backdrop)

    @ViewBuilder
    private func ratingsRow(_ item: BaseItemDto) -> some View {
        let hasCommunity = item.communityRating != nil
        let hasCritic = item.criticRating != nil
        let network = networkLogo(item)

        if hasCommunity || hasCritic || network != nil {
            HStack(spacing: CinemaSpacing.spacing4) {
                if let rating = item.communityRating {
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .foregroundStyle(.yellow)
                        Text(loc.decimal(rating))
                            .fontWeight(.bold)
                    }
                    .font(.system(size: ratingFontSize))
                    .foregroundStyle(CinemaColor.onSurface)
                    .accessibilityLabel("\(loc.localized("detail.audienceRating")) \(loc.decimal(rating))")
                }

                if let critic = item.criticRating {
                    let isFresh = critic >= 60
                    HStack(spacing: 4) {
                        // Rotten Tomatoes-style — green when ≥ 60, red otherwise.
                        Image(systemName: isFresh ? "applescript.fill" : "takeoutbag.and.cup.and.straw.fill")
                            .foregroundStyle(isFresh ? .green : .red)
                        Text("\(Int(critic.rounded()))%")
                            .fontWeight(.bold)
                    }
                    .font(.system(size: ratingFontSize))
                    .foregroundStyle(CinemaColor.onSurface)
                    .accessibilityLabel(loc.localized("accessibility.criticRating", Int(critic.rounded())))
                }

                if let network {
                    networkPill(network)
                }
            }
        }
    }

    /// The channel / studio logo of the item, when the app carries one
    /// (`NetworkLogoCatalogue`). It replaces the « Chaîne » / « Studio » line.
    private func networkLogo(_ item: BaseItemDto) -> (name: String, asset: String)? {
        NetworkLogoCatalogue.logo(forStudios: (item.studios ?? []).compactMap(\.name))
    }

    /// A monochrome template logo in a discreet pill — ink of the theme, so it
    /// reads on the dark and on the light appearance alike (user, 2026-10-25).
    private func networkPill(_ network: (name: String, asset: String)) -> some View {
        // Sized from the image's own proportions: a flexible frame would
        // stretch the pill to its width cap around a narrow logo.
        let height = ratingFontSize * 1.1
        let aspect = UIImage(named: network.asset).map { $0.size.width / max($0.size.height, 1) } ?? 2
        return Image(network.asset)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: min(height * aspect, ratingFontSize * 6), height: height)
            .foregroundStyle(CinemaColor.onSurface)
            .padding(.horizontal, ratingFontSize * 0.5)
            .padding(.vertical, ratingFontSize * 0.3)
            .background(CinemaColor.onSurface.opacity(0.08), in: RoundedRectangle(cornerRadius: ratingFontSize * 0.35))
            .accessibilityElement()
            .accessibilityLabel("\(loc.localized(viewModel.resolvedType == .series ? "detail.network" : "detail.studio")) \(network.name)")
    }

    // MARK: - Studio / Network

    /// Comma-separated list of up to 2 studios (or network label for series).
    /// Rendered below the overview text. Returns `EmptyView` when no studios are present.
    @ViewBuilder
    private func studioLine(_ item: BaseItemDto) -> some View {
        let names = (item.studios ?? []).compactMap { $0.name }.filter { !$0.isEmpty }
        // A logo in the hero says it already.
        if !names.isEmpty, networkLogo(item) == nil {
            let isSeries = viewModel.resolvedType == .series
            let labelKey = isSeries ? "detail.network" : "detail.studio"
            HStack(alignment: .firstTextBaseline, spacing: CinemaSpacing.spacing2) {
                Text(loc.localized(labelKey))
                    .font(CinemaFont.label(.large))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .textCase(.uppercase)
                    .tracking(0.8)
                Text(names.prefix(2).joined(separator: ", "))
                    .font(CinemaFont.body)
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Metadata

    #if os(iOS)
    private func metadataLine(_ item: BaseItemDto) -> some View {
        Text(metadataParts(item).joined(separator: " · "))
            .font(.system(size: metadataFontSize, weight: .medium))
    }
    #endif

    private func metadataParts(_ item: BaseItemDto) -> [String] {
        viewModel.resolvedType == .boxSet ? collectionMetadataParts(item) : workMetadataParts(item)
    }

    /// A collection carries no year, runtime or genre, so the shared line came
    /// out EMPTY on its fiche. What it does have is a size and a span — the two
    /// facts that tell you whether you are looking at a duology or a franchise.
    /// The span is derived from the members, so it fills in when they land.
    private func collectionMetadataParts(_ item: BaseItemDto) -> [String] {
        var parts = [loc.localized("detail.collection")]
        let children = viewModel.collectionChildren
        let count = children.isEmpty ? (item.childCount ?? 0) : children.count
        if count > 0 { parts.append(loc.collectionCount(count)) }
        let years = children.compactMap(\.productionYear).sorted()
        if let first = years.first, let last = years.last {
            parts.append(first == last ? "\(first)" : "\(first)–\(last)")
        }
        return parts
    }

    private func workMetadataParts(_ item: BaseItemDto) -> [String] {
        [
            item.productionYear.map(String.init),
            item.runTimeTicks.map { loc.runtime(minutes: $0.jellyfinMinutes) },
            viewModel.resolvedType == .series ? item.childCount.map { loc.seasonCount($0) } : nil
        ].compactMap { $0 }
    }

    // MARK: - Episode Navigation

    /// Looks up precomputed prev/next episode refs from the ViewModel's navigation maps.
    // MARK: - Version picker (multi-source items)

    /// The item whose versions the row ranks: the RESOLVED play target, i.e.
    /// what the Play button will actually open. For a movie that is the item
    /// itself; for a series it is the next-up episode — Jellyfin 12.0 lets
    /// episodes carry alternate versions, and `getNextUp` / `getEpisodes` now
    /// request `.mediaSources` so the episode arrives with them. A series' own
    /// `mediaSources` are never consulted: they belong to the parent, not to
    /// what is about to play. On a 10.x server an episode carries a single
    /// source, so the row simply never shows for a series there.
    private func versionTarget(_ item: BaseItemDto) -> BaseItemDto {
        resolvedPlayTarget(for: item).nextEpisode ?? item
    }

    /// The play target's media sources, best first, or empty when there's
    /// nothing to choose between.
    private func versionSources(_ item: BaseItemDto) -> [MediaSourceInfo] {
        let sources = versionTarget(item).mediaSources ?? []
        guard sources.count > 1 else { return [] }
        return MediaSourceQuality.ranked(sources, maxBitrate: playbackBitrateCeiling)
    }

    /// The source the Play button will open: the user's pick for THIS target
    /// when they've made one, else the ranked default. `nil` for single-source
    /// targets (the badge view then falls back to its own ranking, which
    /// agrees). The pick is keyed by the target's id, so advancing next-up
    /// drops a pick made for the previous episode instead of carrying it over.
    private func selectedSource(_ item: BaseItemDto) -> MediaSourceInfo? {
        let sources = versionSources(item)
        guard !sources.isEmpty else { return nil }
        return MediaSourceQuality.resolve(
            sources,
            preferredID: versionTarget(item).id.flatMap(viewModel.selectedMediaSourceId(for:)),
            maxBitrate: playbackBitrateCeiling
        )
    }

    /// The version pick to hand a player about to open `itemId`, or `nil`
    /// when the pick belongs to a different item (a Siri / remote request can
    /// name an episode other than the one the row ranked) — the player then
    /// takes the ranked default rather than a source id that isn't its own.
    private func selectedSourceId(forPlaying itemId: String, in item: BaseItemDto) -> String? {
        guard versionTarget(item).id == itemId else { return nil }
        return selectedSource(item)?.id
    }

    /// Row title: « Version », suffixed with the episode CODE (« S01:E01 »)
    /// when the target is one — the pick applies to that episode, and the row
    /// sits under a Play button that names only the series. The code alone,
    /// not the full `episodeLabel`: the title is drawn uppercase in a small
    /// label and an episode name wraps it onto two lines.
    private func versionRowTitle(_ item: BaseItemDto) -> String {
        guard let code = episodeCode(item) else { return loc.localized("detail.version") }
        return "\(loc.localized("detail.version")) · " + code
    }

    /// « S01:E01 » when what will play is an episode other than the fiche's
    /// own item — a series' version row and quality badges both describe that
    /// episode, and say so. `nil` on a film, or on an episode's own fiche.
    private func episodeCode(_ item: BaseItemDto) -> String? {
        let target = versionTarget(item)
        guard target.id != item.id, target.type == .episode,
              let season = target.parentIndexNumber, let episode = target.indexNumber else { return nil }
        return String(format: "S%02d:E%02d", season, episode)
    }

    /// Mirrors the ceiling the players pass to `getPlaybackInfo`, so the row
    /// ranks sources the same way playback will.
    private var playbackBitrateCeiling: Int { render4K ? 120_000_000 : 20_000_000 }

    /// Human label for one version: the server's version name when it has one,
    /// else its spec summary, else a numbered fallback.
    private func versionLabel(_ source: MediaSourceInfo, index: Int) -> String {
        if let name = MediaSourceQuality.versionName(for: source) { return name }
        let summary = MediaSourceQuality.summary(for: source)
        return summary.isEmpty ? loc.localized("detail.version.fallback", index + 1) : summary
    }

    /// Trailing detail for a version: spec summary plus size when known.
    private func versionDetail(_ source: MediaSourceInfo) -> String {
        // `sizeLabel` is optional and `summary` can be empty — compact both away
        // so a source missing either doesn't leave a dangling separator.
        // An unnamed source is already LABELLED by its summary, so the detail
        // carries only what the label does not: the size.
        let name = MediaSourceQuality.versionName(for: source)
        let summary = name.map { MediaSourceQuality.summary(for: source, besideName: $0) } ?? ""
        return [summary, MediaSourceQuality.sizeLabel(for: source) ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    #if os(iOS)
    /// The version choice, shown only when the item has more than one: a row
    /// under the action buttons, a chip above them on the iPad's stage (tvOS:
    /// `tvVersionChip`).
    @ViewBuilder
    private func versionMenu(
        _ item: BaseItemDto, @ViewBuilder label: (MediaSourceInfo, Int) -> some View
    ) -> some View {
        let sources = versionSources(item)
        if !sources.isEmpty, let selected = selectedSource(item) {
            // Real position of the selection, so the numbered fallback in
            // `versionLabel` names the right one for a source the server left
            // unnamed and unclassifiable.
            let selectedIndex = sources.firstIndex { $0.id == selected.id } ?? 0
            Menu {
                ForEach(Array(sources.enumerated()), id: \.offset) { index, source in
                    Button {
                        if let id = source.id { viewModel.selectMediaSource(id, for: versionTarget(item).id ?? "") }
                    } label: {
                        // A checkmark can't be drawn directly in a Menu label, so
                        // the selected row is marked with the system's own
                        // selection affordance via Label + image.
                        if source.id == selected.id {
                            Label(versionPickerLabel(source, index: index), systemImage: "checkmark")
                        } else {
                            Text(versionPickerLabel(source, index: index))
                        }
                    }
                }
            } label: {
                label(selected, selectedIndex)
            }
            .buttonStyle(.plain)
        }
    }
    #endif

    // MARK: - Subtitle search

    /// Opens the subtitle search on a film or an episode — on the version
    /// picked for it, else the one that plays by default. `nil` where it is not
    /// offered: an account without the right, offline, a series, a title with
    /// no file of its own. An episode's menu can take it as it is.
    func subtitleSearchAction(for item: BaseItemDto) -> (() -> Void)? {
        let sources = MediaSourceQuality.ranked(item.mediaSources ?? [], maxBitrate: playbackBitrateCeiling)
        guard network.isOnline,
              SubtitleSearchPolicy.isAllowed(
                isAdministrator: appState.isAdministrator, policy: appState.currentUser?.policy),
              let source = MediaSourceQuality.resolve(
                sources, preferredID: item.id.flatMap(viewModel.selectedMediaSourceId(for:)),
                maxBitrate: playbackBitrateCeiling),
              let target = SubtitleSearchTarget(
                item: item, source: source,
                versionName: sources.count > 1
                    ? versionLabel(source, index: sources.firstIndex { $0.id == source.id } ?? 0) : nil)
        else { return nil }
        return { subtitleSearch = target }
    }

    /// « Chercher des sous-titres · S01:E01 » on a series' page.
    private func subtitleSearchLabel(_ item: BaseItemDto) -> String {
        [loc.localized("subtitles.search.action"), episodeCode(item)].compactMap { $0 }.joined(separator: " · ")
    }

    #if os(iOS)
    /// Side by side, or one under the other where they do not fit (large text).
    private func chipLine(@ViewBuilder _ chips: () -> some View) -> some View {
        let chips = chips()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { chips }
            VStack(alignment: .leading, spacing: 10) { chips }
        }
    }

    /// Beside « Admin » on the stacked page, beside the version on the iPad's
    /// picture: both describe the file « Lecture » opens, and the iPhone's icon
    /// row has no room for a seventh chip.
    @ViewBuilder
    private func subtitleSearchChip(_ item: BaseItemDto, minHeight: CGFloat) -> some View {
        if let search = subtitleSearchAction(for: versionTarget(item)) {
            Button(action: search) {
                HStack(spacing: CinemaSpacing.spacing2) {
                    Image(systemName: "captions.bubble")
                        .foregroundStyle(themeManager.accent)
                        .accessibilityHidden(true)
                    Text(subtitleSearchLabel(item))
                        .foregroundStyle(CinemaColor.onSurface)
                }
                .font(CinemaFont.dynamicLabel(.small))
                .padding(.horizontal, CinemaSpacing.spacing3)
                .frame(minHeight: minHeight)
                .background(.ultraThinMaterial, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }
    #endif

    /// One menu entry: name on the first line, specs on the second.
    private func versionPickerLabel(_ source: MediaSourceInfo, index: Int) -> String {
        let name = versionLabel(source, index: index)
        let detail = versionDetail(source)
        return detail.isEmpty ? name : "\(name) — \(detail)"
    }

    #if os(iOS)
    private func versionRowLabel(_ selected: MediaSourceInfo, index: Int, title: String) -> some View {
        HStack(spacing: CinemaSpacing.spacing3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(CinemaFont.label(.small))
                    .textCase(.uppercase)
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                Text(versionRowValue(selected, index: index))
                    .font(CinemaFont.label(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: CinemaScale.pt(12), weight: .semibold))
                .foregroundStyle(themeManager.accent)
        }
        .padding(.horizontal, CinemaSpacing.spacing3)
        .padding(.vertical, CinemaSpacing.spacing2)
        .background(CinemaColor.surfaceContainer)
        .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
        .frame(maxWidth: readingMaxWidth, alignment: .leading)
        .versionAccessibility(value: versionRowValue(selected, index: index), loc: loc)
    }
    #endif

    /// Row value: version name plus the spec summary when they differ (a source
    /// named only by its specs shouldn't repeat itself).
    private func versionRowValue(_ source: MediaSourceInfo, index: Int) -> String {
        // An unnamed source is labelled by its summary: nothing to add.
        guard let name = MediaSourceQuality.versionName(for: source) else {
            return versionLabel(source, index: index)
        }
        // Parts repeating the name are dropped (« 4K · 4K · Dolby Digital »).
        let summary = MediaSourceQuality.summary(for: source, besideName: name)
        return summary.isEmpty ? name : "\(name) · \(summary)"
    }

    private func episodeNavigation(for episodeId: String) -> (previous: EpisodeRef?, next: EpisodeRef?, navigator: EpisodeNavigator?) {
        if let nav = viewModel.episodeNavigationMap[episodeId] {
            return nav
        }
        if let nav = viewModel.nextUpNavigationMap[episodeId] {
            return nav
        }
        return (nil, nil, nil)
    }

    // MARK: - Action Buttons

    /// What the Play button will actually open, and the resume chrome derived
    /// from the same ticks.
    ///
    /// Single-sourced on purpose: a Siri-initiated playback goes through this
    /// too, so "what gets played" has exactly one definition. A series resolves
    /// to its next-up episode and a partly-watched item resumes, whether the
    /// user tapped Play or spoke to their phone.
    private struct ResolvedPlayTarget {
        let itemId: String
        let title: String
        let startSeconds: Double?
        /// The same resume point in Jellyfin ticks — what a remote `PlayNow`
        /// command takes. Carried rather than derived from `startSeconds` so a
        /// send doesn't round-trip through a `Double`.
        let startTicks: Int?
        let showResume: Bool
        let progress: Double
        let remainingMinutes: Int
        let nextEpisode: BaseItemDto?
        /// The id prev/next is built for: the next-up episode, a collection's
        /// member, or the opening episode of a series with nothing next up.
        let navigationItemId: String?
    }

    private func resolvedPlayTarget(for item: BaseItemDto) -> ResolvedPlayTarget {
        let isSeries = viewModel.resolvedType == .series
        // Both a series and a collection resolve to something OTHER than the
        // item under the fiche, and every caller already reads `nextEpisode` to
        // learn that — so a collection's member travels through the same field
        // rather than through a parallel one the callers would have to learn.
        let nextEp: BaseItemDto? = isSeries
            ? viewModel.nextUpEpisode
            : (viewModel.resolvedType == .boxSet ? collectionPlayTarget() : nil)

        // Read the RESOLVED target's progress, whatever resolved it: keying on
        // `isSeries` would have made a collection describe the BoxSet's own
        // (always absent) userData instead of the film about to play.
        let source = nextEp ?? item
        let posTicks = source.userData?.playbackPositionTicks ?? 0
        let totalTicks = source.runTimeTicks ?? 0
        // `isResumable`, the one rule: a position on a played item is a
        // rewatch stopped part-way, and resumes (see its doc).
        let showResume = CardPlayTargetResolver.isResumable(positionTicks: posTicks) && totalTicks > 0

        // A series with nothing « next up » (watched to the end) opens on its
        // first episode — as the EPISODE, so it carries its navigation and the
        // rewatch chains (`seriesOpeningEpisode`). Until the series-wide list
        // lands, or when the next-up request FAILED, this is nil and the series
        // id plays: `getPlaybackInfo` asks for next-up again.
        let opening = isSeries && nextEp == nil && !viewModel.nextUpLoadFailed
            ? seriesOpeningEpisode(in: viewModel.seriesEpisodeRefs)
            : nil

        return ResolvedPlayTarget(
            itemId: nextEp?.id ?? opening?.id ?? item.id ?? "",
            title: nextEp?.name ?? opening?.name ?? item.name ?? "",
            startSeconds: showResume ? posTicks.jellyfinSeconds : nil,
            startTicks: showResume ? posTicks : nil,
            showResume: showResume,
            progress: showResume ? min(1.0, Double(posTicks) / Double(totalTicks)) : 0,
            remainingMinutes: max(0, totalTicks - posTicks).jellyfinMinutes,
            nextEpisode: nextEp,
            navigationItemId: nextEp?.id ?? opening?.id
        )
    }

    /// What "Play on…" sends: the same target the local Play button would open,
    /// through the same single-sourced resolution — so a series sends its
    /// next-up episode and a half-watched film resumes where it stopped.
    private func remotePlayIntent(for item: BaseItemDto) -> RemotePlayIntent {
        let target = resolvedPlayTarget(for: item)
        return RemotePlayIntent(
            itemId: target.itemId.isEmpty ? viewModel.itemId : target.itemId,
            title: target.title,
            startPositionTicks: target.startTicks,
            // The row ranks the RESOLVED target's sources (`versionTarget`),
            // so the pick applies to exactly what travels here — an episode's
            // own versions for a series, the film's for a movie.
            mediaSourceId: selectedSource(item)?.id
        )
    }

    /// Starts playback when an App Intent — or an inbound remote-control `Play`
    /// from another Jellyfin session — named this item, exactly once.
    ///
    /// **Cross-platform on purpose.** This was iOS-only while App Intents were
    /// its only producer; `RemoteControlListener` now raises the same request on
    /// tvOS, and leaving the consumer gated meant the Apple TV navigated to the
    /// detail screen and then just sat there — "Lire sur…" appeared to do
    /// nothing. Any new producer of `pendingIntentPlaybackItemId` inherits this
    /// consumer; do not re-gate it.
    ///
    /// Guarded on the screen's own item id because the pending request is
    /// visible to every detail screen still on the stack; only the one the
    /// intent actually named may act on it. Cleared before any early return, so
    /// a request that can't be honoured here doesn't fire on a later screen.
    private func consumeIntentPlaybackRequest() async {
        // A fiche on its way out (its `.task` cancelled — re-run when a
        // full-screen player left it, then removed for a newer request of the
        // same item) must not take the request re-armed for the NEW fiche
        // (review round 2, R2-m2).
        guard !Task.isCancelled else { return }
        guard appState.pendingIntentPlaybackItemId == viewModel.itemId else { return }
        // An episode's next one may be in the next season. Before the request
        // is taken: a fiche closed meanwhile leaves it, as during the load; a
        // player opened by hand meanwhile drops it (`dropPlaybackRequest`).
        await viewModel.waitForSeriesNavigation()
        guard !Task.isCancelled, appState.pendingIntentPlaybackItemId == viewModel.itemId else { return }
        // A session's request outlives a failed load: the next one takes it
        // (`reload`), and closing the fiche gives the place back
        // (`AppState.dropSessionRequest`).
        if viewModel.item == nil, appState.pendingIntentPlaybackStartTicks != nil { return }
        appState.pendingIntentPlaybackItemId = nil
        // Taken with the item id and cleared on EVERY path below, including the
        // early returns: a group position left behind would silently seek the
        // next unrelated request to the wrong place.
        let groupTicks = appState.pendingIntentPlaybackStartTicks
        appState.pendingIntentPlaybackStartTicks = nil
        guard let item = viewModel.item else { return }
        // Every producer of this request reaches the fiche BY ID, past the
        // lists that filter on the age cap — refuse rather than play (the
        // screen itself shows the restricted state). An episode is checked on
        // its own rating too: the series' may be absent or milder.
        // The episode as fetched when the fiche was opened for it — not looked
        // up in `episodes`, which holds only the season ON SCREEN (the user
        // may have switched) and the next-up one.
        let requestedEpisode = viewModel.requestedEpisode
            ?? viewModel.episodes.first(where: { $0.id == viewModel.itemId })
        guard !viewModel.isAgeRestricted,
              viewModel.passesAgeCap(requestedEpisode?.officialRating) else {
            if groupTicks != nil {
                // A Watch Together join: the session is already a member, and
                // the group waits for its `Ready`, which will never come — every
                // other participant would sit on « En attente d'un participant »
                // until this device found « Quitter ». Leave instead.
                SyncPlayController.shared.leaveGroup()
                toast.info(loc.localized("detail.restricted.title"),
                           message: loc.localized("syncplay.restricted.left"))
            } else {
                toast.info(loc.localized("detail.restricted.title"))
            }
            return
        }

        // A live TV channel: straight to the player, with its zapping. Awaited
        // inside the screen's `.task`, so closing the fiche during the fetch
        // cancels it before anything is presented.
        if viewModel.resolvedType == .tvChannel {
            channelPlaybackPending = true
            await startChannelIntentPlayback(item)
            return
        }

        if groupTicks != nil, SyncPlayController.shared.movedToAnotherTitle {
            let moved = requestedEpisode ?? item
            toast.info(loc.localized("syncplay.movedTo", moved.heroTitle), message: moved.heroEpisodeLine)
        }

        // A request naming an episode plays THAT episode — the view model has
        // resolved the screen up to the parent series, so the Play button's
        // next-up target would be the wrong one here.
        if let episode = requestedEpisode {
            let localResume = CardPlayTargetResolver.resumeSeconds(
                positionTicks: episode.userData?.playbackPositionTicks ?? 0)
            startIntentPlayback(SiriPlaybackRoute(
                itemId: viewModel.itemId,
                title: episode.name ?? item.name ?? "",
                startTime: SyncPlayJoinStart.startSeconds(
                    groupStartTicks: groupTicks, localResumeSeconds: localResume),
                forSession: groupTicks != nil
            ))
            return
        }

        // Everything else goes through the Play button's own resolution — series
        // → next-up, version pick and prev/next are inherited exactly as before.
        // Only the START POSITION defers to the group when there is one.
        let target = resolvedPlayTarget(for: item)
        guard !target.itemId.isEmpty else { return }
        startIntentPlayback(SiriPlaybackRoute(
            itemId: target.itemId,
            title: target.title,
            startTime: SyncPlayJoinStart.startSeconds(
                groupStartTicks: groupTicks, localResumeSeconds: target.startSeconds),
            forSession: groupTicks != nil
        ))
    }

    /// Routes a resolved request to whichever player entry point the platform
    /// uses — the same split as `startWatchTogether` and `PlayLink`: tvOS drives
    /// `VideoPlayerCoordinator`, iOS pushes `VideoPlayerView` through
    /// `navigationDestination`. Episode navigation and the version override are
    /// resolved here for tvOS because the coordinator takes them up front,
    /// whereas the iOS destination closure resolves them at push time.
    private func startIntentPlayback(_ route: SiriPlaybackRoute) {
        intentPlaybackInFlight = true
        #if os(tvOS)
        if let live = channelPlayback, live.channelId == route.itemId {
            coordinator.play(
                itemId: route.itemId,
                title: route.title,
                previousEpisode: live.navigation.previous,
                nextEpisode: live.navigation.next,
                episodeNavigator: live.navigation.navigator,
                liveChannels: live.provider,
                using: appState
            )
            return
        }
        let nav = episodeNavigation(for: route.itemId)
        coordinator.play(
            itemId: route.itemId,
            title: route.title,
            startTime: route.startTime,
            previousEpisode: nav.previous,
            nextEpisode: nav.next,
            episodeNavigator: nav.navigator,
            mediaSourceId: viewModel.item.flatMap { selectedSourceId(forPlaying: route.itemId, in: $0) },
            forSession: route.forSession,
            using: appState
        )
        #else
        siriPlayback = route
        siriPlayback?.syncPlayTitleCount = SyncPlayController.shared.titleCount
        #endif
    }

    /// An inbound « Lire sur… » naming a live TV channel. The navigator is
    /// synchronous and both player entry points take previous / next up front,
    /// so the channel list is fetched FIRST; if that fetch fails the channel
    /// still plays, without zapping (no neighbours, no provider). A channel
    /// opens at the live edge (`startTime` nil) on its own source (no version).
    private func startChannelIntentPlayback(_ item: BaseItemDto) async {
        guard let userId = appState.currentUserId else {
            channelPlaybackPending = false
            return
        }
        let channelId = viewModel.itemId
        let api = appState.apiClient
        let channels = try? await api.getLiveTvChannels(userId: userId)
        // The fiche was closed while the list was fetched: present nothing.
        guard !Task.isCancelled else {
            channelPlaybackPending = false
            return
        }
        var provider: LiveChannelProvider?
        if channels != nil {
            provider = { (try? await api.getLiveTvChannels(userId: userId)) ?? [] }
        }
        channelPlayback = ChannelIntentPlayback(
            channelId: channelId,
            navigation: channels.map { LiveChannelNavigation.build(for: channelId, in: $0) } ?? .empty,
            provider: provider
        )
        let title = channels?.first(where: { $0.id == channelId }).map(LiveChannelNavigation.title(for:))
            ?? item.name ?? ""
        startIntentPlayback(SiriPlaybackRoute(itemId: channelId, title: title, startTime: nil))
    }

    /// Resolves the data `PlayActionButtonsSection` needs. Kept out of the
    /// sub-view so the sub-view's dependencies stay narrow (and its
    /// `Equatable` short-circuit can skip unrelated view-model updates).
    /// Whether the item on screen actually resolves to a media stream.
    ///
    /// A BoxSet has none — nor does a folder or a person — yet this screen draws
    /// it with the full chrome of a work: title, Lecture, favorite / watched /
    /// playlist, "Similar titles". Pressing Lecture opened the player and then
    /// blamed the SERVER ("check your Jellyfin server") for a stream that was
    /// never supposed to exist. Observed 2026-08-24 on a collection-of-
    /// collections, whose hero is the BoxSet "Wonder Woman - Saga".
    ///
    /// Season is included: `getPlaybackInfo` resolves Series/Season → Episode
    /// server-side, so both are legitimate play targets.
    private var isPlayableType: Bool {
        switch viewModel.resolvedType {
        case .movie, .series, .season, .episode: return true
        // A collection has no stream of its own, but "Play all" resolves it to
        // one of its members — so it is playable exactly when there is a member
        // to play, and not one instant before.
        case .boxSet: return !viewModel.collectionChildren.isEmpty
        default: return false
        }
    }

    /// What "Play all" starts: the first member the user hasn't finished, else
    /// the first member.
    ///
    /// The same reading the server gives a series in `resolvePlayableEpisode`
    /// — next-up first, else the opening item — and the one the library hero
    /// already follows. A saga watched end to end therefore replays from the
    /// beginning instead of refusing to play.
    private func collectionPlayTarget() -> BaseItemDto? {
        let members = viewModel.collectionChildren
        let flags = members.map { $0.userData?.isPlayed == true }
        guard let index = CollectionPlayTarget.startIndex(playedFlags: flags) else { return nil }
        return members[index]
    }

    /// « S02:E01 - Titre »: the episode (or the collection's film) « Lecture » opens.
    private func nextEpisodeLabel(_ episode: BaseItemDto?) -> String? {
        guard let episode else { return nil }
        let prefix: String?
        if let season = episode.parentIndexNumber, let number = episode.indexNumber {
            prefix = String(format: "S%02d:E%02d", season, number)
        } else {
            prefix = episode.indexNumber.map { loc.localized("detail.episode", $0) }
        }
        let parts = [prefix, episode.name].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " - ")
    }

    /// « Lecture » (and « Depuis le début »). `inline`: on the iPad's stage,
    /// where the button itself says what it opens (« Reprendre S1:E2 »).
    private func playSection(
        _ item: BaseItemDto, target: ResolvedPlayTarget, inline: PlayActionButtonsSection.Inline? = nil
    ) -> some View {
        let nextEp = target.nextEpisode

        let showResume = target.showResume
        let progress = target.progress
        let remainingMinutes = target.remainingMinutes
        let startSeconds = target.startSeconds

        let playItemId = target.itemId
        let playTitle = target.title

        let remainingText: String? = showResume ? loc.remainingTime(minutes: remainingMinutes) : nil

        // `EpisodeNavigator` is a pure index lookup over any list of playable
        // items — nothing about it is episode-specific but the name. Handing it
        // the collection's members is what gives "Play all" its ⏮/⏭, its
        // autoplay-next and its end-of-set card, with NO second queue authority
        // beside it.
        let epNav = target.navigationItemId.map { id in
            viewModel.resolvedType == .boxSet
                ? buildEpisodeNavigation(for: id, in: viewModel.collectionChildren)
                : episodeNavigation(for: id)
        }

        return PlayActionButtonsSection(
            playItemId: playItemId,
            playTitle: playTitle,
            nextEpisodeLabel: nextEpisodeLabel(nextEp),
            startSeconds: startSeconds,
            showResume: showResume,
            progress: progress,
            remainingText: remainingText,
            epPrev: epNav?.previous,
            epNext: epNav?.next,
            epNavigator: epNav?.navigator,
            navigationRevision: viewModel.navigationRevision,
            // Only meaningful for multi-source items; `selectedSource` returns
            // nil otherwise and playback falls back to the ranked pick.
            mediaSourceId: selectedSource(item)?.id,
            playLabel: playLabel(target, inline: inline != nil),
            spokenPlayLabel: inline == nil ? nil : spokenPlayLabel(target),
            playFromBeginningLabel: loc.localized(playFromBeginningKey),
            playFromBeginningAccessibilityLabel: loc.localized("detail.playFromBeginning"),
            buttonFontSize: inline == nil ? buttonFontSize : inlineButtonFontSize,
            buttonVerticalPadding: inline == nil ? buttonVerticalPadding : 12,
            playButtonWidth: playButtonWidth,
            inline: inline,
            lectureFocus: lectureFocusBinding
        )
        .equatable()
    }

    /// « Reprendre S2:E2 » in words; `nil` when the button carries no code.
    private func spokenPlayLabel(_ target: ResolvedPlayTarget) -> String? {
        guard viewModel.resolvedType != .boxSet,
              let season = target.nextEpisode?.parentIndexNumber,
              let episode = target.nextEpisode?.indexNumber else { return nil }
        return loc.localized("detail.play.a11y.episode",
                             loc.localized(target.showResume ? "card.resume" : "detail.play"), season, episode)
    }

    private func playLabel(_ target: ResolvedPlayTarget, inline: Bool) -> String {
        if viewModel.resolvedType == .boxSet { return loc.localized("detail.collection.playAll") }
        guard inline else { return loc.localized("detail.play") }
        #if os(iOS)
        let code = MediaDetailPadLayout.episodeCode(
            season: target.nextEpisode?.parentIndexNumber, episode: target.nextEpisode?.indexNumber)
        #else
        let code: String? = nil
        #endif
        return [loc.localized(target.showResume ? "card.resume" : "detail.play"), code]
            .compactMap { $0 }.joined(separator: " ")
    }

    private func actionButtons(_ item: BaseItemDto) -> some View {
        let target = resolvedPlayTarget(for: item)
        let nextEp = target.nextEpisode

        #if os(tvOS)
        // One inline row; what « Lecture » opens is said above it (`tvPlayLine`).
        return HStack(spacing: CinemaSpacing.spacing3) {
            if isPlayableType { playSection(item, target: target) }
            favoriteButton
            watchedButton
            // Like "Play on…", it arrives after the first render (its own side
            // probe), so it goes after the two buttons that are always there
            // and cannot pull focus off Play.
            if showTrailerButton, network.isOnline, let trailer = viewModel.localTrailers.first {
                trailerButton(for: trailer)
            }
            // "Play on…" — appended last, so this late-arriving button (the
            // session probe lands after the first render) can't steal focus from
            // Play, which holds it by default.
            if network.isOnline, isPlayableType, !viewModel.remoteTargets.isEmpty {
                remotePlayButton(for: item)
            }
            // Writing to a playlist needs the server — hidden offline, like the
            // two buttons above.
            if network.isOnline, playlists != nil {
                addToPlaylistButton(for: item)
            }
            // Last, for the same reason as "Play on…": `watchTogetherEnabled`
            // reads `currentUser?.policy`, which `refreshCurrentUser()`
            // populates asynchronously — so on a cold launch that reaches a
            // fiche fast (Top Shelf, deep link, inbound remote play) it
            // materialises after the first render. Mid-row, that slid its
            // neighbours sideways under the remote.
            if watchTogetherEnabled && network.isOnline {
                watchTogetherButton(for: item, nextEp: nextEp)
            }
        }
        #else
        // iOS: Play stays the primary CTA; the secondary actions drop to a
        // labeled icon row beneath it. The old single line crammed Play plus
        // four icon accessories together and cropped the last one off narrow
        // phones once the watched toggle was added. The icon row tightens its
        // spacing rather than overflow (`secondaryActionsRow`).
        return VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            if isPlayableType { playSection(item, target: target) }
            secondaryActionsRow(for: item, nextEp: nextEp)
        }
        .padding(.horizontal, contentPadding)
        #endif
    }

    #if os(tvOS)
    /// The five accessories beside Play. Each is an icon over a short label —
    /// see `TVAccessoryActionButton` for why the label is always visible.

    private var favoriteButton: some View {
        TVAccessoryActionButton(
            systemImage: viewModel.isFavorite ? "heart.fill" : "heart",
            label: loc.localized("detail.action.favorite"),
            accessibilityLabel: loc.localized(viewModel.isFavorite ? "detail.favorite.remove" : "detail.favorite.add"),
            isActive: viewModel.isFavorite,
            pops: true
        ) {
            Task { await viewModel.toggleFavorite(using: appState) }
        }
    }

    /// Marks the movie / whole series played; optimistic flip on the view model.
    private var watchedButton: some View {
        TVAccessoryActionButton(
            systemImage: viewModel.isPlayed ? "checkmark.circle.fill" : "checkmark.circle",
            label: loc.localized("detail.action.watched"),
            accessibilityLabel: loc.localized(viewModel.isPlayed ? "detail.watched.remove" : "detail.watched.add"),
            isActive: viewModel.isPlayed,
            pops: true
        ) {
            Task { await viewModel.togglePlayed(using: appState) }
        }
    }

    /// Raises the root-hosted sheet. Adds the item the fiche is showing (a
    /// series or a movie), NOT the resolved play target: a playlist holds what
    /// the user is looking at, where Play resolves down to a next-up episode.
    private func addToPlaylistButton(for item: BaseItemDto) -> some View {
        TVAccessoryActionButton(
            systemImage: "text.badge.plus",
            label: loc.localized("detail.action.playlist"),
            accessibilityLabel: loc.localized("playlist.add.action")
        ) {
            playlists?.present(itemId: item.id, title: item.name)
        }
    }

    /// "Watch Together" (SyncPlay) — opens the group sheet. Accent while already
    /// in a group.
    private func watchTogetherButton(for item: BaseItemDto, nextEp: BaseItemDto?) -> some View {
        TVAccessoryActionButton(
            systemImage: "person.2.fill",
            label: loc.localized("detail.action.watchTogether"),
            accessibilityLabel: loc.localized("syncplay.title"),
            isActive: SyncPlayController.shared.isInGroup
        ) {
            presentWatchTogether(for: item, nextEp: nextEp)
        }
    }

    /// Plays a trailer the SERVER holds, through the normal player path.
    ///
    /// iOS's trailer button opens a `remoteTrailers` link in Safari, which tvOS
    /// cannot do — it has no browser, which is why the button and its setting
    /// were `#if os(iOS)`. A LOCAL trailer is a different thing entirely: an
    /// ordinary Jellyfin item with its own media sources, so it plays here like
    /// any other. Rendered only when the server holds one, which is what
    /// teaches the user the precondition.
    private func trailerButton(for trailer: BaseItemDto) -> some View {
        TVAccessoryActionButton(
            systemImage: "movieclapper",
            label: loc.localized("detail.action.trailer"),
            accessibilityLabel: loc.localized("detail.trailer")
        ) {
            guard let id = trailer.id else { return }
            // No episode navigation and no version override: a trailer is a
            // standalone clip, not part of a season and not a version of the
            // film it advertises.
            coordinator.play(
                itemId: id,
                title: trailer.name ?? loc.localized("detail.action.trailer"),
                startTime: nil,
                previousEpisode: nil,
                nextEpisode: nil,
                episodeNavigator: nil,
                mediaSourceId: nil,
                using: appState
            )
        }
    }

    /// "Play on…" — the affordance for moving a film to another room. Rendered
    /// only when a controllable session exists, so a single-Apple-TV setup never
    /// sees it and the focus row stays as it was.
    private func remotePlayButton(for item: BaseItemDto) -> some View {
        TVAccessoryActionButton(
            systemImage: "tv.badge.wifi",
            label: loc.localized("detail.action.remotePlay"),
            accessibilityLabel: loc.localized("remote.title")
        ) {
            cardActions?.present(remotePlay: remotePlayIntent(for: item))
        }
    }
    #endif

    // MARK: - Secondary actions row (iOS)

    #if os(iOS)
    /// Icon actions beneath the Play CTA: favorite, watched, trailer, Watch
    /// Together, « Lire sur… », add to playlist — each when available. Each
    /// is a circular glass chip (44pt), left-aligned, without captions.
    ///
    /// Six chips at `spacing4` need 374 pt, wider than the page column of
    /// every iPhone (SE 343, 17 370, Duo closed 350): the last chip ran past
    /// the right margin. The tighter `spacing2` row (319 pt) is the fallback;
    /// the usual two or three chips keep the airier spacing.
    private func secondaryActionsRow(for item: BaseItemDto, nextEp: BaseItemDto?) -> some View {
        ViewThatFits(in: .horizontal) {
            secondaryActionsHStack(for: item, nextEp: nextEp, spacing: CinemaSpacing.spacing4)
            secondaryActionsHStack(for: item, nextEp: nextEp, spacing: CinemaSpacing.spacing2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func secondaryActionsHStack(for item: BaseItemDto, nextEp: BaseItemDto?, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) { secondaryActionCells(for: item, nextEp: nextEp) }
    }

    @ViewBuilder
    private func secondaryActionCells(for item: BaseItemDto, nextEp: BaseItemDto?) -> some View {
        secondaryActionCell(
            systemImage: viewModel.isFavorite ? "heart.fill" : "heart",
            active: viewModel.isFavorite,
            accessibility: loc.localized(viewModel.isFavorite ? "detail.favorite.remove" : "detail.favorite.add"),
            trigger: viewModel.isFavorite,
            pops: true
        ) {
            Task { await viewModel.toggleFavorite(using: appState) }
        }

        secondaryActionCell(
            systemImage: viewModel.isPlayed ? "checkmark.circle.fill" : "checkmark.circle",
            active: viewModel.isPlayed,
            accessibility: loc.localized(viewModel.isPlayed ? "detail.watched.remove" : "detail.watched.add"),
            trigger: viewModel.isPlayed,
            pops: true
        ) {
            Task { await viewModel.togglePlayed(using: appState) }
        }

        if showTrailerButton, let trailerURL = Self.firstTrailerURL(of: item) {
            secondaryActionCell(
                systemImage: "movieclapper",
                active: false,
                accessibility: loc.localized("detail.trailer"),
                trigger: false
            ) {
                openURL(trailerURL)
            }
        }

        // Watch Together (SyncPlay) — online only. Accent while in a group.
        if watchTogetherEnabled && network.isOnline {
            secondaryActionCell(
                systemImage: "person.2.fill",
                active: SyncPlayController.shared.isInGroup,
                accessibility: loc.localized("syncplay.title"),
                trigger: false
            ) {
                presentWatchTogether(for: item, nextEp: nextEp)
            }
        }

        // "Play on…" — only when a controllable session actually exists (a
        // Jellyfin session lives only while the app runs on the other
        // device, so most of the time there is none and this stays hidden).
        // Deliberately NOT the AirPlay glyph: this is not AirPlay, and the
        // phone keeps no controls once the command is sent.
        if network.isOnline, isPlayableType, !viewModel.remoteTargets.isEmpty {
            secondaryActionCell(
                systemImage: "tv.badge.wifi",
                active: false,
                accessibility: loc.localized("remote.title"),
                trigger: false
            ) {
                cardActions?.present(remotePlay: remotePlayIntent(for: item))
            }
        }

        // "Add to a playlist" — the item on screen, not the resolved play
        // target (a playlist holds the series, not its next-up episode).
        if network.isOnline, let playlists {
            secondaryActionCell(
                systemImage: "text.badge.plus",
                active: false,
                accessibility: loc.localized("playlist.add.action"),
                trigger: false
            ) {
                playlists.present(itemId: item.id, title: item.name)
            }
        }
    }

    private func actionGlyph(_ systemImage: String, active: Bool) -> some View {
        // 24 at most: past it the widest glyph, `tv.badge.wifi` (41 × 31 pt
        // there), sticks out of the 44 pt disc.
        Image(systemName: systemImage)
            .font(.system(size: min(CinemaScale.pt(22), 24), weight: .semibold))
            .foregroundStyle(active ? themeManager.accent : CinemaColor.onSurface)
            // `checkmark.circle` gives its button the « Selected » trait.
            .accessibilityHidden(true)
    }

    /// One secondary action: a tappable 44pt glass icon chip. `active` paints
    /// the icon in the accent (toggled-on state); `trigger` drives the haptic.
    private func secondaryActionCell(
        systemImage: String,
        active: Bool,
        accessibility: String,
        trigger: Bool,
        pops: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 44, height: 44)
                if pops {
                    actionGlyph(systemImage, active: active)
                        .symbolPop(on: trigger)
                } else {
                    actionGlyph(systemImage, active: active)
                }
            }
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: trigger)
        .accessibilityLabel(accessibility)
    }
    #endif

    // MARK: - Trailer URL (iOS)

    #if os(iOS)
    /// First http(s) trailer URL of the item. Defensive on scheme — Jellyfin
    /// metadata can carry plugin-specific URIs the system can't open.
    private static func firstTrailerURL(of item: BaseItemDto) -> URL? {
        for trailer in item.remoteTrailers ?? [] {
            guard let raw = trailer.url, let url = URL(string: raw),
                  url.scheme == "https" || url.scheme == "http" else { continue }
            return url
        }
        return nil
    }
    #endif

    // MARK: - Admin menu pill (iOS)

    #if os(iOS)
    /// Admin-gated menu (Identifier / Edit metadata / Refresh / Delete). The
    /// server enforces authorization on every endpoint; client gating is UX
    /// only. The admin tools are Pro (lot B): a free admin sees a lock, whose
    /// tap raises the Pro sheet (`AdminShortcutPresence`, inside
    /// `AdminItemMenu`).
    private var showsAdminMenu: Bool {
        AdminShortcutPresence.resolve(isAdmin: appState.isAdministrator, access: proAccess) != .hidden
    }

    /// Dismisses on delete so the user isn't left looking at a freshly-deleted
    /// item.
    private func adminMenu(for item: BaseItemDto) -> some View {
        AdminItemMenu(
            item: item,
            onItemDeleted: { dismiss() },
            onSelectDestination: { dest in
                adminPushIntent = AdminMenuPushIntent(item: item, destination: dest)
            }
        )
    }

    /// The menu in a glass capsule captioned « Admin ».
    private func adminMenuPill(for item: BaseItemDto, verticalPadding: CGFloat) -> some View {
        HStack(spacing: CinemaSpacing.spacing2) {
            Text(loc.localized("admin.item.menu"))
                .font(.system(size: CinemaScale.pt(14), weight: .semibold))
                .foregroundStyle(themeManager.accent)
            adminMenu(for: item)
        }
        .padding(.leading, CinemaSpacing.spacing3)
        .padding(.trailing, CinemaSpacing.spacing1)
        .padding(.vertical, verticalPadding)
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(
                    Capsule()
                        .fill(themeManager.accent.opacity(0.1))
                )
        )
    }
    #endif

    // MARK: - Seasons

    private func seasonsSection(_ item: BaseItemDto) -> some View {
        let seriesId = item.id ?? viewModel.itemId
        #if os(iOS)
        let currentSeasonName = viewModel.seasons.first { $0.id == viewModel.selectedSeasonId }?.name
            ?? loc.localized("detail.season")
        #endif
        let showSeasonPicker = viewModel.seasons.count > 1
        let slots = episodeSlots
        let openingEpisodeId = MediaDetailOpeningEpisode.id(
            in: viewModel.episodes.compactMap(\.id),
            requested: viewModel.requestedEpisode?.id, nextUp: viewModel.nextUpEpisode?.id)

        return VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            #if os(tvOS)
            MediaDetailTVEpisodes(
                seasons: viewModel.seasons,
                selectedSeasonId: viewModel.selectedSeasonId,
                missingSeasons: missingSeasons,
                slots: slots,
                openingEpisodeId: openingEpisodeId,
                seasonSwapCount: viewModel.seasonSwapCount,
                onSelectSeason: { id in
                    Task { await viewModel.selectSeason(id, seriesId: seriesId, using: appState) }
                },
                onRequestMissingSeason: requestMissingSeason,
                onSelectOverview: { episodeOverview = $0 },
                onRevealSynopsis: { revealedSynopses.insert($0) },
                spoilers: spoilers(of:), marks: marks(of:),
                stillURL: { seerr?.posterURL($0.stillPath) },
                onReport: canReportEpisodes ? { openEpisodeReport() } : nil,
                navigation: { id in
                    let nav = episodeNavigation(for: id)
                    return .init(previous: nav.previous, next: nav.next, navigator: nav.navigator)
                },
                navigationRevision: viewModel.navigationRevision,
                askedEpisodeId: askedEpisodeId
            )
            // Season bulk mark (F10) — cascades to every episode server-side.
            // Confirmed via the question attached below.
            markSeasonButton
                .padding(.horizontal, contentPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
            missingEpisodesBlock
            // One owned season: no pill row to append to, so the missing
            // seasons take the iPhone's row, after the episodes.
            if !showSeasonPicker {
                missingSeasonsRow
            }
            #else
            // iOS: dropdown Menu for season selection (hidden when only one
            // season), paired with the season bulk "mark watched" button (F10).
            HStack(spacing: CinemaSpacing.spacing3) {
                if usesPadStage {
                    Text(loc.localized("detail.episodes"))
                        .font(AdaptiveLayout.sectionTitleFont(for: .regular))
                        .foregroundStyle(CinemaColor.onSurface)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0).layoutPriority(-1) // the pill's label chooses its length first
                    markSeasonButton
                }

                if showSeasonPicker {
                    Menu {
                        ForEach(viewModel.seasons, id: \.id) { season in
                            Button {
                                if let id = season.id {
                                    Task { await viewModel.selectSeason(id, seriesId: seriesId, using: appState) }
                                }
                            } label: {
                                Text(season.name ?? loc.localized("detail.season"))
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(currentSeasonName)
                                .font(.system(size: seasonTabFontSize, weight: .bold))
                                .foregroundStyle(themeManager.accent)
                            Image(systemName: "chevron.down")
                                .font(.system(size: CinemaScale.pt(11), weight: .semibold))
                                .foregroundStyle(themeManager.accent)
                        }
                        .padding(.horizontal, CinemaSpacing.spacing3)
                        .padding(.vertical, 10)
                        .background(CinemaColor.surfaceContainerHigh)
                        .clipShape(Capsule())
                    }
                }

                if !usesPadStage {
                    Spacer(minLength: 0).layoutPriority(-1)
                    markSeasonButton
                }
            }
            .padding(.horizontal, contentPadding)
            // iOS: horizontal scroll of episode cards
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(slots) { slot in
                        Group {
                            switch slot {
                            case .owned(let episode):
                                let nav = episodeNavigation(for: episode.id ?? "")
                                MediaDetailEpisodeCard(
                                    episode: episode,
                                    epPrev: nav.previous,
                                    epNext: nav.next,
                                    epNavigator: nav.navigator,
                                    navigationRevision: viewModel.navigationRevision,
                                    episodeTitleFontSize: episodeTitleFontSize,
                                    spoilers: spoilers(of: episode),
                                    marks: marks(of: episode),
                                    onSelectOverview: { episodeOverview = $0 },
                                    onRevealSynopsis: { revealedSynopses.insert($0) },
                                    onToggleWatched: { ep in
                                        Task { await viewModel.toggleEpisodeWatched(ep, using: appState) }
                                    }
                                )
                                .equatable()
                            case .missing(let episode):
                                MediaDetailMissingEpisodeCard(
                                    episode: episode,
                                    stillURL: seerr?.posterURL(episode.stillPath),
                                    episodeTitleFontSize: episodeTitleFontSize,
                                    onReport: canReportEpisodes && !episode.isReported ? { openEpisodeReport() } : nil
                                )
                            }
                        }
                        .containerRelativeFrame(.horizontal) { w, _ in
                            usesPadStage
                                ? MediaDetailPadLayout.episodeCardWidth(viewport: viewport)
                                : w - contentPadding * 2 - 32
                        }
                    }
                }
                .scrollTargetLayout()
                .listSwapSlide(trigger: viewModel.seasonSwapCount)
                .padding(.horizontal, contentPadding)
            }
            .scrollTargetBehavior(.viewAligned)
            .modifier(MediaDetailEpisodeRowOpening(
                slotId: slots.first { $0.episodeId == openingEpisodeId }?.id,
                seasonSwapCount: viewModel.seasonSwapCount
            ))
            // AFTER the episodes, never above: the season Menu lists the owned
            // seasons only, and nothing on screen moves when Seerr answers.
            missingEpisodesBlock
            missingSeasonsRow
            #endif
        }
        .modifier(EpisodeMarkQuestionHost(question: markQuestion, isPresented: $asksMarkQuestion) { answer in
            Task {
                switch answer {
                case .season(let id, let played):
                    await viewModel.markSeason(seasonId: id, played: played, using: appState, toast: toast, loc: loc)
                case .upTo(let plan):
                    await viewModel.markWatched(plan, using: appState, toast: toast, loc: loc)
                }
            }
        })
    }

    // MARK: - Episode marks and spoilers

    private func marks(of episode: BaseItemDto) -> CardEpisodeMarks {
        // Not on a special: « up to here » says nothing about the seasons.
        var markUpToHere: (@MainActor () -> Void)?
        if (episode.parentIndexNumber ?? 0) != 0 {
            markUpToHere = { askMarkUpTo(episode) }
        }
        return CardEpisodeMarks(
            setWatched: { played in
                try await viewModel.setEpisodeWatched(episode, played: played, using: appState)
            },
            markUpToHere: markUpToHere,
            searchSubtitles: {
                // The page's copy, not the card's: its tracks may have grown.
                subtitleSearchAction(for: viewModel.episodes.first { $0.id == episode.id } ?? episode)
            }
        )
    }

    #if os(tvOS)
    private var askedEpisodeId: String? {
        guard asksMarkQuestion, case .upTo(let plan) = markQuestion else { return nil }
        return plan.steps.last?.episodeIds.last
    }
    #endif

    private func ask(_ question: EpisodeMarkQuestion) {
        markQuestion = question
        asksMarkQuestion = true
    }

    /// « J'ai tout vu jusqu'ici »: one episode is marked at once, more are asked.
    private func askMarkUpTo(_ episode: BaseItemDto) {
        guard let id = episode.id else { return }
        Task {
            do {
                guard let plan = try await viewModel.watchedUpToPlan(for: id, using: appState) else {
                    toast.error(loc.localized("error.generic"))
                    return
                }
                if plan.needsConfirmation {
                    ask(.upTo(plan))
                } else {
                    await viewModel.markWatched(plan, using: appState, toast: toast, loc: loc)
                }
            } catch {
                toast.error(loc.userFacingMessage(for: error))
            }
        }
    }

    private func spoilers(of item: BaseItemDto) -> EpisodeSpoilers {
        .make(for: item, enabled: hidesSpoilers, isRevealed: item.id.map(revealedSynopses.contains) ?? false)
    }

    /// The fiche's own synopsis: only ever an episode's when its series could
    /// not be resolved.
    private func hidesSynopsis(of item: BaseItemDto) -> Bool {
        item.overview?.isEmpty == false && spoilers(of: item).hidesSynopsis
    }

    private func revealSynopsis(of item: BaseItemDto) {
        if let id = item.id { revealedSynopses.insert(id) }
    }

    // MARK: - Missing episodes of the season on screen (Seerr)

    /// The aired episodes the selected season lacks, re-read at render like
    /// `missingSeasons` (Pro, age cap, network, the Seerr account).
    private var missingEpisodes: [SeerrMissingEpisode] {
        guard let seerr else { return viewModel.seerrEpisodes(for: nil) }
        let visible = seerr.isVisible(proAllows: proAccess?.allows(.requests) ?? false, isOnline: network.isOnline)
        return viewModel.seerrEpisodes(for: visible ? seerr.snapshot() : nil)
    }

    /// Only an account that may report a problem gets the button
    /// (CREATE_ISSUES / MANAGE_ISSUES); the others see the lines alone.
    private var canReportEpisodes: Bool {
        guard let seerr, case .connected(let user) = seerr.connection else { return false }
        return user.permissions.canReportIssues
    }

    /// Whether the missing episodes could show at all for this account right
    /// now — Seerr visible and a request-capable account — so the « masqués »
    /// line never appears where the block itself never would.
    private var missingEpisodesApply: Bool {
        guard let seerr, seerrRequests != nil else { return false }
        return seerr.isVisible(proAllows: proAccess?.allows(.requests) ?? false, isOnline: network.isOnline)
    }

    /// The season's episodes with its missing ones in place (mockup A).
    private var episodeSlots: [MediaDetailEpisodeSlot] {
        MediaDetailEpisodeSlot.interleave(owned: viewModel.episodes, missing: missingEpisodes)
    }

    /// « Masquer pour cette série ». No « Annuler » in the toast: the block
    /// is replaced in place by « Épisodes manquants masqués · Afficher »,
    /// which undoes it at any time (owner 2026-11-11 — the toast with an
    /// action wrapped onto three loose rows).
    private func hideMissingEpisodes() {
        viewModel.hideMissingEpisodes()
        toast.info(loc.localized("seerr.episodes.hiddenLine"))
        #if os(tvOS)
        Task { @MainActor in missingShowFocused = true }
        #endif
    }

    /// The report offers only what no open report names yet; nothing left ⇒
    /// nothing opens (a second report of the same episodes, recette 2026-11-11).
    private func openEpisodeReport() {
        let unreported = missingEpisodes.filter { !$0.isReported }
        guard !unreported.isEmpty else { return }
        episodeReport = SeerrEpisodeReportDraft(episodes: unreported)
    }

    @ViewBuilder
    private var missingEpisodesBlock: some View {
        let missing = missingEpisodes
        if viewModel.missingEpisodesHidden, missingEpisodesApply {
            MediaDetailHiddenMissingEpisodesLine(onShow: {
                #if os(tvOS)
                refocusHideOnShow = true
                #endif
                viewModel.unhideMissingEpisodes(using: appState)
            }, showFocus: missingShowFocusBinding)
            .padding(.horizontal, contentPadding)
            .padding(.top, CinemaSpacing.spacing2)
        } else if !missing.isEmpty {
            MediaDetailMissingEpisodesBlock(
                episodes: missing,
                canReport: canReportEpisodes,
                onReport: { openEpisodeReport() },
                onHide: { hideMissingEpisodes() },
                hideFocus: missingHideFocusBinding
            )
            .equatable()
            .padding(.horizontal, contentPadding)
            .padding(.top, CinemaSpacing.spacing2)
            .modifier(episodeReportPresentation)
        }
    }

    /// iOS: the sheet (tick, a word, send). tvOS: a confirmation — nothing to
    /// tick or type with a remote, the whole list is reported.
    private var episodeReportPresentation: some ViewModifier {
        SeerrEpisodeReportPresentation(draft: $episodeReport, loc: loc) { episodes, note in
            await sendEpisodeReport(episodes, note: note)
        }
    }

    private func sendEpisodeReport(_ episodes: [SeerrMissingEpisode], note: String) async {
        let message = SeerrEpisodeReportDraft.message(numbers: episodes.map(\.episodeNumber), note: note, loc: loc)
        if await viewModel.reportMissingEpisodes(episodes, message: message) {
            toast.success(loc.localized("seerr.episodes.report.sent"))
        } else {
            toast.error(loc.localized("seerr.episodes.report.failed"))
        }
    }

    // MARK: - Missing seasons (Seerr)

    /// The missing seasons as this account may see them right now — Pro, age
    /// cap, network and the Seerr account re-read at render, so a late answer
    /// never paints where Seerr no longer applies.
    private var missingSeasons: MissingSection<SeerrMissingSeason> {
        guard let seerr, seerrRequests != nil, viewModel.seerrSeriesTitle != nil else {
            return viewModel.seerrSeasons(for: nil)
        }
        let visible = seerr.isVisible(proAllows: proAccess?.allows(.requests) ?? false, isOnline: network.isOnline)
        return viewModel.seerrSeasons(for: visible ? seerr.snapshot() : nil)
    }

    @ViewBuilder
    private var missingSeasonsRow: some View {
        let section = missingSeasons
        if !section.drawsNothing {
            MediaDetailMissingSeasonsRow(
                section: section,
                cardWidth: similarCardWidth,
                onRequest: requestMissingSeason,
                onRequestAll: requestAllMissingSeasons
            )
            .equatable()
            .padding(.top, CinemaSpacing.spacing2)
        }
    }

    /// A missing season's card or pill: the picker with that season ticked
    /// (iOS) / the confirmation (tvOS) — or « Déjà demandé ».
    private func requestMissingSeason(_ season: SeerrMissingSeason) {
        guard let seerrRequests, let series = viewModel.seerrSeriesTitle,
              case .loaded(let missing) = viewModel.seerrSeasons else { return }
        seerrRequests.request(season: season, among: missing, of: series, loc: loc, toasts: toast)
    }

    /// « Demander les N »: every requestable season ticked.
    private func requestAllMissingSeasons() {
        guard let seerrRequests, let series = viewModel.seerrSeriesTitle,
              case .loaded(let missing) = viewModel.seerrSeasons else { return }
        seerrRequests.requestAll(missing, of: series, loc: loc, toasts: toast)
    }

    // MARK: - Missing films of the saga (Seerr)

    /// The saga's missing films as this account may see them right now — the
    /// same render-time re-read as `missingSeasons`.
    private var missingSaga: MissingSection<SeerrMissingTitle> {
        guard let seerr, seerrRequests != nil else { return viewModel.seerrSaga(for: nil) }
        let visible = seerr.isVisible(proAllows: proAccess?.allows(.requests) ?? false, isOnline: network.isOnline)
        return viewModel.seerrSaga(for: visible ? seerr.snapshot() : nil)
    }

    /// The BoxSet's section / the film's end row — a header of their own.
    @ViewBuilder
    private func missingSagaRow(title: String) -> some View {
        let section = missingSaga
        if !section.drawsNothing {
            MediaDetailSagaRow(
                title: title,
                section: section,
                cardWidth: similarCardWidth,
                onRequest: requestSagaFilm,
                onRequestAll: requestAllSagaFilms
            )
            .equatable()
        }
    }

    /// A missing film's card: the request (« Demander ce film ») — or
    /// « Déjà demandé ».
    private func requestSagaFilm(_ film: SeerrMissingTitle) {
        guard let seerr, let seerrRequests else { return }
        Task { await seerrRequests.request(film, session: seerr, loc: loc, toasts: toast) }
    }

    /// « Demander les N »: every requestable film, all ticked.
    private func requestAllSagaFilms() {
        guard let seerrRequests, case .loaded(let missing) = viewModel.seerrSaga else { return }
        seerrRequests.requestAll(films: missing, loc: loc, toasts: toast)
    }

    /// Season bulk mark (F10): its label is what the episodes on screen allow
    /// (`SeasonMarkChoices`). Opens the question; on confirm the whole season is
    /// marked (cascades to every episode server-side).
    private var markSeasonButton: some View {
        let choices = SeasonMarkChoices.make(viewModel.episodes.map {
            ($0.userData?.isPlayed ?? false, $0.userData?.playbackPositionTicks ?? 0)
        })
        let title = loc.localized(EpisodeMarkQuestion.titleKey(choices))
        return Button {
            if let id = viewModel.selectedSeasonId { ask(.season(id: id, choices: choices)) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: CinemaScale.pt(13), weight: .semibold))
                    .accessibilityHidden(true)
                // « Marquer la saison » where the whole label would wrap (German
                // on an iPhone): the question that follows says which mark.
                ViewThatFits(in: .horizontal) {
                    Text(title)
                    Text(loc.localized(EpisodeMarkQuestion.titleKey(.both)))
                }
                .font(.system(size: seasonTabFontSize, weight: .semibold))
                .lineLimit(1)
            }
            .foregroundStyle(themeManager.accent)
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.vertical, 10)
            .background(CinemaColor.surfaceContainerHigh)
            .clipShape(Capsule())
        }
        #if os(tvOS)
        .buttonStyle(SeasonTabButtonStyle(isSelected: false, accent: themeManager.accent))
        .focusEffectDisabled()
        .hoverEffectDisabled()
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(title)
    }

    // MARK: - Error

    /// The whole fiche again. A Watch Together session's request the first load
    /// could not serve is still armed: it plays now.
    @discardableResult
    private func reload() async -> Bool {
        await viewModel.load(using: appState, loc: loc, cardActions: cardActions)
        guard viewModel.loadFailure == nil else { return false }
        if viewModel.item != nil { Task { await consumeIntentPlaybackRequest() } }
        return true
    }

    private func errorView(_ failure: any Error) -> some View {
        // Scrolls when the text is too large for the page; centred otherwise.
        ScrollView {
            ServerErrorView(failure: failure) { await reload() }
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
    }

    /// Shown instead of the fiche when the work is rated above the Privacy &
    /// Security cap (see `MediaDetailViewModel.isAgeRestricted`). Focusable on
    /// tvOS: this fiche is also the deep-link cover's content, and a cover
    /// with no focusable view lets Menu tear down the screen under it.
    private var ageRestrictedView: some View {
        EmptyStateView(
            systemImage: "lock.fill",
            title: loc.localized("detail.restricted.title"),
            subtitle: loc.localized("detail.restricted.subtitle")
        )
        .accessibilityElement(children: .combine)
        #if os(tvOS)
        .focusable()
        .focusEffectDisabled()
        #endif
    }

    // MARK: - Adaptive Sizing

    #if os(iOS)
    private var backdropHeight: CGFloat {
        AdaptiveLayout.detailBackdropHeight(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
    }
    #endif

    #if os(iOS)
    private var detailTitleSize: CGFloat { CinemaScale.pt(26) }
    #endif

    #if os(iOS)
    private var detailHeroSpacing: CGFloat { 8 }

    /// The free room under the hero's text, where its picture ends.
    private var heroTextFoot: CGFloat { contentPadding + CinemaSpacing.spacing4 }
    #endif

    private var contentPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    #if os(iOS)
    /// Max width for prose blocks (overview, studio line) on wide screens so lines stay readable.
    /// Horizontal carousels (cast, similar, episodes) intentionally ignore this and use full width.
    private var readingMaxWidth: CGFloat {
        AdaptiveLayout.readingMaxWidth(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass)) ?? .infinity
    }
    #endif

    private var metadataFontSize: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(20)
        #else
        13
        #endif
    }

    #if os(iOS)
    private var genreFontSize: CGFloat { 13 }
    #endif

    private var ratingFontSize: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(20)
        #else
        15
        #endif
    }

    /// « Depuis le début » on BOTH platforms: beside Play the full « Lire
    /// depuis le début » only fit by truncating — on tvOS in its row, and on an
    /// iPhone too, where half a line came out as « Lire depuis le… » (recette
    /// 2026-09-23). The icon carries the "play" half; VoiceOver keeps the full
    /// phrase through `playFromBeginningAccessibilityLabel`.
    private var playFromBeginningKey: String {
        "detail.playFromBeginning.short"
    }

    private var buttonFontSize: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.ctaLabelFontSize // documented Play-label exception — fixed on tvOS
        #else
        CinemaScale.pt(18)
        #endif
    }

    /// On the iPad's stage: the row wraps at large text, so its labels follow it.
    private var inlineButtonFontSize: CGFloat {
        UIFontMetrics(forTextStyle: .body).scaledValue(for: CinemaScale.pt(16)).rounded()
    }

    private var buttonVerticalPadding: CGFloat {
        #if os(tvOS)
        CinemaSpacing.spacing4
        #else
        CinemaSpacing.spacing2
        #endif
    }

    private var playButtonWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.ctaWidth
        #else
        160
        #endif
    }

    private var similarCardWidth: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.posterCardWidth
        #else
        usesPadStage ? MediaDetailPadLayout.posterCardWidth : 140
        #endif
    }

    #if os(iOS)
    private var episodeTitleFontSize: CGFloat { CinemaScale.pt(15) }
    #endif

    private var seasonTabFontSize: CGFloat {
        #if os(tvOS)
        CinemaScale.pt(18)
        #else
        14
        #endif
    }
}

// MARK: - Play Action Buttons

/// Progress bar + "Play" / "Play from beginning" buttons for the detail screen.
/// Extracted as an Equatable sub-view so `SeasonId`/`episodes` changes on the
/// parent view model don't re-evaluate the play-button tree (the only inputs
/// that actually change what this renders are the resume state and the next
/// episode identity).
private struct PlayActionButtonsSection: View, Equatable {
    let playItemId: String
    let playTitle: String
    let nextEpisodeLabel: String?
    let startSeconds: Double?
    let showResume: Bool
    let progress: Double
    let remainingText: String?
    let epPrev: EpisodeRef?
    let epNext: EpisodeRef?
    let epNavigator: EpisodeNavigator?
    /// `MediaDetailViewModel.navigationRevision` — stands in for the navigator
    /// in `==` (see there).
    let navigationRevision: Int
    /// User's version pick for multi-source items; `nil` ⇒ ranked default.
    let mediaSourceId: String?

    let playLabel: String
    /// What VoiceOver says instead, where the label carries an episode code.
    let spokenPlayLabel: String?
    let playFromBeginningLabel: String
    let playFromBeginningAccessibilityLabel: String

    let buttonFontSize: CGFloat
    let buttonVerticalPadding: CGFloat
    let playButtonWidth: CGFloat
    /// iPad's stage: the buttons alone, at their own width, in the action row.
    enum Inline { case label, icon }
    /// Whether « Depuis le début » is written there; `nil` = the block.
    var inline: Inline?
    /// tvOS: the screen's « Lecture » focus, where the fiche opens. Not
    /// compared — the binding is the same for the life of the screen.
    var lectureFocus: FocusState<Bool>.Binding?

    @Environment(ThemeManager.self) private var themeManager

    // The navigator closure cannot be compared; `navigationRevision` stands in
    // for it, so a rebuilt chain (season → whole series) replaces the one this
    // view was built with, while an unrelated parent re-render still skips it.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.playItemId == rhs.playItemId
            && lhs.playTitle == rhs.playTitle
            && lhs.nextEpisodeLabel == rhs.nextEpisodeLabel
            && lhs.startSeconds == rhs.startSeconds
            && lhs.showResume == rhs.showResume
            && lhs.progress == rhs.progress
            && lhs.remainingText == rhs.remainingText
            && lhs.epPrev?.id == rhs.epPrev?.id
            && lhs.epNext?.id == rhs.epNext?.id
            && lhs.navigationRevision == rhs.navigationRevision
            && lhs.mediaSourceId == rhs.mediaSourceId
            && lhs.playLabel == rhs.playLabel
            && lhs.spokenPlayLabel == rhs.spokenPlayLabel
            && lhs.playFromBeginningLabel == rhs.playFromBeginningLabel
            && lhs.playFromBeginningAccessibilityLabel == rhs.playFromBeginningAccessibilityLabel
            && lhs.buttonFontSize == rhs.buttonFontSize
            && lhs.buttonVerticalPadding == rhs.buttonVerticalPadding
            && lhs.playButtonWidth == rhs.playButtonWidth
            && lhs.inline == rhs.inline
    }

    var body: some View {
        #if os(iOS)
        if inline != nil {
            inlineButtons
        } else {
            block
        }
        #else
        block
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private var inlineButtons: some View {
        if !playItemId.isEmpty {
            HStack(spacing: 10) {
                lectureButton.fixedSize()
                if showResume { playFromBeginningButton.fixedSize() }
            }
        }
    }
    #endif

    private var block: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            // tvOS says it on the line above the tags (`MediaDetailTVPlayLine`).
            #if os(iOS)
            if let label = nextEpisodeLabel {
                Text(label)
                    .font(CinemaFont.label(.medium))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .lineLimit(1)
            }

            if showResume {
                ProgressBarView(progress: progress)
                    .frame(maxWidth: .infinity)

                if let remainingText {
                    Text(remainingText)
                        .font(CinemaFont.label(.medium))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .rollingNumber(remainingText)
                }
            }
            #endif

            if !playItemId.isEmpty {
                #if os(iOS)
                // iOS: Play and "from beginning" share one line and split the
                // width evenly, so the resume case is a single row and the
                // secondary label gets more room than a fixed 160pt pill.
                // Without resume there's only Play — keep it pill-sized.
                if showResume {
                    // Side by side when both labels fit, stacked otherwise —
                    // a narrow column truncated « From the start » to « From t… ».
                    ViewThatFits(in: .horizontal) {
                        // Equal halves only when the LONGER label fits in one:
                        // an `HStack` was judged on the SUM of its labels, then
                        // split evenly, and « Von Anfang an » shrank to ≈ 0.86
                        // beside a full-size « Abspielen » (recette 2026-10-08,
                        // M3-03). Otherwise the stack below takes over.
                        EqualWidthRow(spacing: CinemaSpacing.spacing3) {
                            lectureButton.frame(maxWidth: .infinity)
                            playFromBeginningButton.frame(maxWidth: .infinity)
                        }
                        VStack(spacing: CinemaSpacing.spacing3) {
                            lectureButton.frame(maxWidth: .infinity)
                            playFromBeginningButton.frame(maxWidth: .infinity)
                        }
                    }
                } else {
                    lectureButton.frame(width: playButtonWidth)
                }
                #else
                // tvOS: Play and « Depuis le début » share ONE row, at the row's
                // height. Natural width for the secondary: a fixed one is what
                // truncated « Lire depuis le… ».
                HStack(spacing: CinemaSpacing.spacing3) {
                    lectureButton
                        .modifier(FirstCardFocus(binding: lectureFocus))
                        .frame(width: playButtonWidth, height: CinemaTVLayout.actionRowHeight)

                    if showResume {
                        playFromBeginningButton
                            .frame(height: CinemaTVLayout.actionRowHeight)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                #endif
            }
        }
    }

    /// Primary "Lecture" CTA — resumes from `startSeconds` when present.
    private var lectureButton: some View {
        PlayLink(
            itemId: playItemId, title: playTitle, startTime: startSeconds,
            previousEpisode: epPrev, nextEpisode: epNext,
            episodeNavigator: epNavigator, mediaSourceId: mediaSourceId
        ) {
            HStack(spacing: CinemaSpacing.spacing2) {
                Text(playLabel)
                    .font(.system(size: buttonFontSize, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Image(systemName: "play.fill")
                    .font(.system(size: buttonFontSize - 2, weight: .bold))
            }
            #if os(iOS)
            .foregroundStyle(themeManager.onAccentContainer)
            #else
            .homeHeroMainButtonLabel()
            #endif
            .frame(maxWidth: .infinity)
            #if os(tvOS)
            // Fills the row height so the style's fill and ring cover the whole
            // 80 pt control, not just the label's own extent.
            .frame(maxHeight: .infinity)
            #endif
            .padding(.vertical, buttonVerticalPadding)
            .padding(.horizontal, CinemaSpacing.spacing4)
            #if os(iOS)
            .background(themeManager.accentContainer)
            .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
            #endif
        }
        #if os(tvOS)
        .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .accent))
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(Text(spokenPlayLabel ?? ""), isEnabled: spokenPlayLabel != nil)
    }

    /// Secondary "Lire depuis le début" button — shown only in the resume case.
    private var playFromBeginningButton: some View {
        PlayLink(
            itemId: playItemId, title: playTitle, startTime: nil,
            previousEpisode: epPrev, nextEpisode: epNext,
            episodeNavigator: epNavigator, mediaSourceId: mediaSourceId
        ) {
            HStack(spacing: CinemaSpacing.spacing2) {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: inline == .icon ? 16 : buttonFontSize - 2, weight: .bold))
                if inline != .icon {
                    Text(playFromBeginningLabel)
                        .font(.system(size: buttonFontSize, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .foregroundStyle(CinemaColor.onSurface)
            .frame(maxWidth: .infinity)
            #if os(tvOS)
            .frame(maxHeight: .infinity)
            #endif
            .padding(.vertical, inline == .icon ? 0 : buttonVerticalPadding)
            .padding(.horizontal, inline == .icon ? 0 : CinemaSpacing.spacing4)
            #if os(iOS)
            // Alone, the icon is round like its neighbours.
            .frame(minWidth: inline == .icon ? 44 : nil, minHeight: inline == .icon ? 44 : nil)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: inline == .icon ? 22 : CinemaRadius.large))
            #else
            .heroSecondaryButtonEdge()
            #endif
        }
        #if os(tvOS)
        .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .ghost))
        #else
        .buttonStyle(.plain)
        #endif
        // The visible label is the short form on tvOS; VoiceOver keeps the
        // full action.
        .accessibilityLabel(playFromBeginningAccessibilityLabel)
    }
}

// MARK: - Watch Together presentation

/// Presents the SyncPlay group sheet — a bottom sheet on iOS, a full-screen
/// cover on tvOS (`.sheet` renders as a broken narrow modal on tvOS 26). The
/// key environment objects are re-injected so the sheet's own `@Environment`
/// reads resolve regardless of automatic propagation.
private struct WatchTogetherPresentation: ViewModifier {
    @Binding var sheet: WatchTogetherIntent?
    let appState: AppState
    let themeManager: ThemeManager
    let loc: LocalizationManager
    let toast: ToastCenter
    let network: NetworkMonitor
    let onStart: (WatchTogetherIntent) -> Void

    func body(content: Content) -> some View {
        #if os(tvOS)
        content.fullScreenCover(item: $sheet) { intent in sheetView(intent) }
        #else
        content.sheet(item: $sheet) { intent in sheetView(intent) }
        #endif
    }

    private func sheetView(_ intent: WatchTogetherIntent) -> some View {
        WatchTogetherSheet(
            itemId: intent.itemId,
            itemTitle: intent.title,
            startPositionTicks: SyncPlayJoinStart.queueStartTicks(resumeTicks: intent.startTicks),
            onStart: { onStart(intent) }
        )
        .environment(appState)
        .environment(themeManager)
        .environment(loc)
        .environment(toast)
        .environment(network)
    }
}

/// Builds its content only when it is itself rendered (audit P3).
///
/// `NavigationLink { destination } label: { … }` evaluates its destination
/// closure every time the LINK's body runs — i.e. on every redraw of every
/// card in a grid — and `MediaDetailScreen.init` allocates its view model
/// there (`State(initialValue:)`). So each card redraw built, then dropped, a
/// fiche and a view model nobody would ever see. Wrapped in this view, the
/// destination is a closure until the link is actually pushed. Keep
/// `.cardZoomDestination(_:)` OUTSIDE the wrapper, on the pushed view itself.
struct DeferredView<Content: View>: View {
    private let make: () -> Content

    init(@ViewBuilder _ make: @escaping () -> Content) {
        self.make = make
    }

    var body: some View { make() }
}

#if os(iOS)
private extension View {
    /// The version choice as ONE element, whichever label draws it.
    func versionAccessibility(value: String, loc: LocalizationManager) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(loc.localized("detail.version"))
            .accessibilityValue(value)
            .accessibilityHint(loc.localized("detail.version.hint"))
    }
}

/// Lays its children out side by side at EQUAL widths, and reports as its
/// ideal width the widest child's times their number — so a `ViewThatFits`
/// around it falls back to its next option as soon as one child would have to
/// shrink, instead of judging the sum of the children's ideal widths.
private struct EqualWidthRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
        let gaps = spacing * CGFloat(subviews.count - 1)
        let idealWidth = (ideals.map(\.width).max() ?? 0) * CGFloat(subviews.count) + gaps
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth
        let cell = max(0, (width - gaps) / CGFloat(subviews.count))
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: cell, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let cell = max(0, (bounds.width - spacing * CGFloat(subviews.count - 1)) / CGFloat(subviews.count))
        for (index, subview) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index) * (cell + spacing)
            subview.place(at: CGPoint(x: x, y: bounds.minY),
                          proposal: ProposedViewSize(width: cell, height: bounds.height))
        }
    }
}
#endif
