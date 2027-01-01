import UIKit
import SwiftUI
import QuartzCore
import AVFAudio
import SwiftVLC
import OSLog
import CinemaxKit
import JellyfinAPI

private let logger = Logger(subsystem: "com.cinemax", category: "VLCPlayback")

/// VLC player (iOS + tvOS) for online streaming. VLC DirectPlays the raw
/// Jellyfin file (MKV / HEVC 10-bit / Dolby Vision) so the server performs **no
/// transcode** — eliminating the slow-transcode segment thrash that froze
/// `AVPlayer`.
///
/// Feature parity: playback + resume, Jellyfin progress reporting, episode
/// prev/next + auto-play-next, audio/subtitle selection, skip intro/outro,
/// sleep timer + still-watching, end-of-series overlay, chapter navigation,
/// single error retry.
@MainActor
final class VLCStreamPresenter: NSObject {
    private let title: String
    private let startTime: Double?
    private let loc: LocalizationManager
    private let apiClient: any PlaybackAPI & LibraryAPI & ServerAPI & UserPreferencesAPI
    private let userId: String
    private let autoPlayNext: Bool
    private let previousEpisode: EpisodeRef?
    private let nextEpisode: EpisodeRef?
    private let episodeNavigator: EpisodeNavigator?
    private let imageBuilder: ImageURLBuilder
    private let onDismiss: (() -> Void)?
    private let accountPreferences: UserPlaybackPreferences?
    /// The channel list a live player zaps through, re-fetched on demand —
    /// `nil` for anything that is not a channel. Handed to the view controller.
    private let liveChannels: LiveChannelProvider?
    /// A channel's star in the player: the ONE owner of the favourite state
    /// (`LiveTvStore.favourites`) — `nil` hides the star. Handed to the view
    /// controller.
    private let liveFavourites: LivePlayerFavourites?
    private let _initialItemId: String
    /// The `render4K`-derived ceiling the INITIAL play negotiated with. Carried
    /// so the wake re-resolve re-uses the SAME ceiling — otherwise it falls back
    /// to the API's 40 Mbps default and a >40 Mbps 4K remux that DirectPlayed on
    /// launch would get force-transcoded on resume.
    private let maxBitrate: Int
    /// Runs ONCE, when the first media actually opens here (the first
    /// `noteMediaOpened()`) — « Reprendre ici » stops the other device then,
    /// never before: a failed negotiation, a refused open or a close during the
    /// spinner must leave the other device playing. Set before `present`.
    var onPlaybackStarted: (@MainActor () -> Void)?
    /// The caller's « is this playback still wanted? » — checked again
    /// when `PlayerPresentation` presents after a wait (another player's
    /// present still pending, a transition): a superseded tvOS `play()` or a
    /// closed iOS shell is refused there, its session released. Set before
    /// `present`.
    var isStillWanted: (@MainActor () -> Bool)?
    /// Whether the screen the player goes over is up (the iOS shell); `nil` =
    /// nothing to wait for. Set before `present`.
    var isHostReady: (@MainActor () -> Bool)?
    /// Nothing could be presented and the session was released — `onDismiss`
    /// when not set. Set before `present`.
    var onRefused: (@MainActor () -> Void)?

    /// Stream init — online playback negotiated through Jellyfin's PlaybackInfo
    /// flow with VLC's broad DirectPlay profile.
    init(
        itemId: String,
        title: String,
        startTime: Double?,
        previousEpisode: EpisodeRef?,
        nextEpisode: EpisodeRef?,
        episodeNavigator: EpisodeNavigator?,
        apiClient: any PlaybackAPI & LibraryAPI & ServerAPI & UserPreferencesAPI,
        userId: String,
        autoPlayNext: Bool,
        maxBitrate: Int,
        imageBuilder: ImageURLBuilder,
        loc: LocalizationManager,
        accountPreferences: UserPlaybackPreferences?,
        liveChannels: LiveChannelProvider? = nil,
        liveFavourites: LivePlayerFavourites? = nil,
        onDismiss: (() -> Void)?
    ) {
        self.title = title
        self.liveFavourites = liveFavourites
        self.accountPreferences = accountPreferences
        self.liveChannels = liveChannels
        self.startTime = startTime
        self.previousEpisode = previousEpisode
        self.nextEpisode = nextEpisode
        self.episodeNavigator = episodeNavigator
        self.apiClient = apiClient
        self.userId = userId
        self.autoPlayNext = autoPlayNext
        self.maxBitrate = maxBitrate
        self.imageBuilder = imageBuilder
        self.loc = loc
        self.onDismiss = onDismiss
        self._initialItemId = itemId
    }

    /// Presents modally on top of the active scene and starts streaming.
    func present(info: PlaybackInfo) {
        // UIKit refuses to present from a controller whose view has left the
        // window (a popover on its way out) — but only AFTER loading the
        // player's view, i.e. after `startPlayback` told the server
        // « playing », with nothing left to ever stop it: the other device
        // kept offering « Reprendre ici » towards a player nobody saw
        // (recette 2026-10-27, NEW-1). Checked BEFORE presenting, so nothing
        // starts (`PlayerPresentation.presentPlayer`, which also releases the
        // info when there is no window at all, and REPLACES a player already
        // presented instead of stacking on it). Never judged after `present`:
        // during another transition UIKit DEFERS the presentation, and an
        // after-check read that as a refusal and killed every normal « Lire
        // sur… » (measured).
        let onDismiss = onDismiss
        PlayerPresentation.presentPlayer(
            "VLC stream present", info: info, client: apiClient,
            isWanted: isStillWanted,
            isHostReady: isHostReady,
            onRefused: { [onRefused] in (onRefused ?? onDismiss)?() },
            // Strong: a replacement builds in a dismissal's completion, and
            // its negotiated info must reach a player (or the refusal's
            // release) even if the owner dropped this presenter meanwhile.
            build: { self.makeController(info: info) }
        )
    }

    private func makeController(info: PlaybackInfo) -> UIViewController {
        let vc = VLCStreamViewController(
            itemId: _initialItemId, info: info, title: title, startTime: startTime,
            previousEpisode: previousEpisode, nextEpisode: nextEpisode,
            episodeNavigator: episodeNavigator, apiClient: apiClient, userId: userId,
            autoPlayNext: autoPlayNext, maxBitrate: maxBitrate,
            imageBuilder: imageBuilder, loc: loc, accountPreferences: accountPreferences,
            liveChannels: liveChannels, liveFavourites: liveFavourites, onDismiss: onDismiss
        )
        vc.onPlaybackStarted = onPlaybackStarted
        vc.modalPresentationStyle = .overFullScreen
        #if os(iOS)
        // UIKit asks an `.overFullScreen` controller nothing about the status
        // bar without this: the clock stayed over the film (A32).
        vc.modalPresentationCapturesStatusBarAppearance = true
        #endif
        vc.modalTransitionStyle = .crossDissolve
        PlayerPresentation.registerPlayer(vc) { [weak vc] in vc?.finishReplacement() ?? false }
        return vc
    }
}

/// One row of a player picker. `badge` is an SF Symbol the tvOS
/// `TVOptionPanel` draws at the row's trailing edge; the iOS action sheet has
/// no public image slot on `UIAlertAction`, so there the title text alone
/// carries the tag.
private struct PickerOption {
    let title: String
    let selected: Bool
    var badge: String? = nil
    let action: () -> Void
}

// MARK: - View controller

private final class VLCStreamViewController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    /// Safety net only — `teardown` is what stops playback. If a dismissal
    /// path ever skips it, the controller can still be released (the event
    /// loop no longer pins it, see `startEventLoop`), and this stops what it
    /// would otherwise leave running. The debug line is how a leak check reads
    /// that a player was released at all.
    isolated deinit {
        eventsTask?.cancel()
        progressTimer?.invalidate()
        logger.info("VLC player controller released")
    }

    // Mutable across episode navigation.
    private var itemId: String
    private var info: PlaybackInfo
    private var previousEpisode: EpisodeRef?
    private var nextEpisode: EpisodeRef?
    private var startTime: Double?

    private let titleText: String
    /// A `var` for one writer only: a channel's favourite star rebuilds the
    /// zapping from the fresh list (`reorderAfterFavourite`). Every other path
    /// reads it.
    private var episodeNavigator: EpisodeNavigator?
    private let apiClient: any PlaybackAPI & LibraryAPI & ServerAPI & UserPreferencesAPI
    private let userId: String
    private let autoPlayNext: Bool
    /// The `render4K`-derived bitrate ceiling the negotiation uses — reused on
    /// wake re-resolve so resume keeps the same DirectPlay/transcode verdict.
    private let maxBitrate: Int
    private let imageBuilder: ImageURLBuilder
    private let loc: LocalizationManager
    private let onDismiss: (() -> Void)?
    /// See `VLCStreamPresenter.onPlaybackStarted`. One-shot: cleared when it
    /// fires, because `noteMediaOpened()` runs again on every retry, rebuild
    /// and episode swap.
    var onPlaybackStarted: (@MainActor () -> Void)?

    // SwiftVLC engine (libVLC 4.0). `videoView` stays a plain UIView so the
    // existing gesture / HUD layout is untouched; the SwiftVLC rendering
    // surface is embedded into it via a child UIHostingController.
    private let player = Player()
    #if os(iOS)
    /// A `CAReplicatorLayer`-backed view: in table mode it mirrors the picture
    /// below the fold (the halo). One instance otherwise — no cost.
    private let videoView = MirroringVideoView()
    #else
    private let videoView = UIView()
    #endif
    /// Where the picture lives: the whole view, except in the iOS table mode
    /// (iPhone Duo half-folded, portrait), where it is the upper half. The
    /// overlays that sit "on the picture" (spinner, skip HUD, notices, glyphs,
    /// « Passer », the next-up card) follow it rather than `view`.
    private let videoArea = UILayoutGuide()
    /// The one constraint the layout mode flips: `view.bottom` or `view.centerY`.
    private var videoAreaBottom: NSLayoutConstraint?
    private var videoHost: UIViewController?
    private var eventsTask: Task<Void, Never>?
    /// Latest known media length in ms. SwiftVLC's `player.duration` can lag a
    /// beat after `.lengthChanged`; cache it from the events stream so the
    /// scrub bar / remaining-time math stays correct.
    private var mediaLengthMs: Int32 = 0
    private var didApplyServerTrackDefaults = false
    /// The audio / subtitle ordinals in use when a wake re-resolve replaced the
    /// media, re-applied INSTEAD of the server defaults on the reopened stream
    /// (same source, so the ordinals still name the same tracks). Without it a
    /// user who had switched to the VO, or turned subtitles on, woke the Apple
    /// TV onto the server's default track (audit 2026-09-22, B5). `subtitle`
    /// nil = off. Consumed by the next `applyServerTrackDefaultsIfNeeded`.
    private var trackRestore: (audio: Int?, subtitle: Int?)?
    /// The tracks picked BY HAND for this title — a series, or a film —
    /// applied at every opening of it (`TrackPreference`), after
    /// `trackRestore`, before the server's defaults.
    private let titleTracks = TrackPreferenceStore(defaults: .standard)
    /// The account's audio / subtitle languages and subtitle mode (Profile),
    /// step 2 of the cascade; nil = not known yet, the server then decides.
    private let accountPreferences: UserPlaybackPreferences?
    /// The channel list a live player zaps through, re-fetched on demand
    /// (`LiveChannelProvider`); `nil` for anything that is not a channel.
    /// Stored for the live HUD and the « Chaînes » panel — zapping itself runs
    /// on `episodeNavigator`, built from the list the caller already had.
    private let liveChannels: LiveChannelProvider?
    /// The channel's star (iOS HUD button / table-mode block, tvOS info-panel
    /// row): the ONE owner of the favourite state, shared with the page and
    /// the list. `nil` = no star.
    private let liveFavourites: LivePlayerFavourites?
    /// The star tapped and not yet answered — shown at once, for that channel
    /// only, until the owner's toggle returns (then the owner says).
    private var favouritePending: FavouritePending?
    private struct FavouritePending {
        let channelId: String
        let value: Bool
        let tap: Int
    }
    private var favouriteTapCount = 0
    /// Bumped by each post-star re-read: only the LAST one started rebuilds.
    private var favouriteReadGeneration = 0
    /// A remembered subtitle whose track libVLC had not listed yet on the
    /// `.tracksChanged` that applied the defaults; selected as soon as it is.
    private var pendingRememberedSubtitleOrdinal: Int?
    /// The subtitle decision of the media on screen, held and put back when
    /// libVLC selects otherwise (`SubtitleHoldPolicy`, `holdSubtitleDecision`):
    /// set by the opening, replaced by the viewer's pick, nil from each open.
    private var heldSubtitle: TrackPreferencePolicy.SubtitleChoice?
    /// The held decision is the viewer's pick (kept across a transcode's
    /// error retry and a rebuild — `SubtitleHoldPolicy.retryRestore`).
    private var heldSubtitleIsPick = false
    private var subtitleCorrections = 0
    private var subtitleHoldCheck: Task<Void, Never>?
    /// A transcode's text subtitles, downloaded in the background and added to
    /// the running player (`LateSubtitles`): the files landed so far, in the
    /// order of `LateSubtitles.tracks`, and what they were downloaded for.
    private var lateSubtitleFiles: [URL] = []
    private var lateSubtitleKey: String?
    /// How many of them the CURRENT media has been given (0 from each open).
    private var lateSubtitlesAdded = 0
    private var lateSubtitleTask: Task<Void, Never>?
    private var lateSubtitleNotice: Task<Void, Never>?
    private let lateSubtitleDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("late-subtitles", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    /// Bumped wherever `info` is replaced (episode nav, wake rebuild): an iOS
    /// picker opened while the next episode was negotiating — `navGeneration`
    /// already bumped — still lists the outgoing episode's tracks.
    private var mediaToken = 0
    #if os(iOS)
    private var pipController: PiPController?
    private let pipButton = UIButton(type: .system)
    #endif
    private let controlsContainer = PassthroughView()
    private let titleLabel = UILabel()
    // Live channel furniture (`applyLiveMode`), hidden for anything else. The
    // logo and the programme line sit with the title (iOS: it keeps its place
    // in table mode, alpha 0, the film bar showing them); on iOS the badge,
    // the programme bar and its two times take the scrub bar's row in the
    // regular set and the scrub block in the table set; on tvOS the badge
    // follows the title and the bar takes `tvScrub`'s row. `openingLoader`
    // (a channel's opening screen) covers `videoArea`, as the spinner follows it.
    private let liveBadge = LiveBadgeLabel()
    private let liveProgress = UIProgressView(progressViewStyle: .default)
    private let liveStartLabel = UILabel()
    private let liveEndLabel = UILabel()
    /// « Direct »: back to the live edge, shown only behind it (timeshift).
    /// iOS: beside the badge (`liveStatusStack`); tvOS: in the control bar.
    private let liveReturnButton = UIButton(type: .system)
    #if os(iOS)
    /// The badge and « Direct », side by side — a hidden « Direct » collapses.
    private let liveStatusStack = UIStackView()
    #endif
    private let channelLogoView = UIImageView()
    private let programmeLabel = UILabel()
    /// The opening screen (`OpeningLoaderView`): replaces the spinner while
    /// a channel, a film or an episode opens (`currentOpening`).
    private lazy var openingLoader = OpeningLoaderView(accent: Self.accentColor())
    /// 0 until a logo lands, with the gap after it (tvOS `contextArtwork` pattern).
    private var channelLogoWidth: NSLayoutConstraint?
    private var channelLogoGap: NSLayoutConstraint?
    /// An empty label still reports a line height: collapsed while hidden.
    private var programmeGap: NSLayoutConstraint?
    private var programmeCollapse: NSLayoutConstraint?
    #if os(iOS)
    /// The liveness the active constraint set was built for — a flip rebuilds it.
    private var liveLayoutBuiltFor: Bool?
    #else
    /// The badge after the title — active only on a channel, or its trailing
    /// bound would shorten every film title by the badge's width.
    private var tvLiveBadgeConstraints: [NSLayoutConstraint] = []
    /// The info panel's speed entry, hidden on a channel.
    private var infoPanelSpeedButton: UIButton?
    /// The info panel's « Ajouter aux favoris » / « Retirer des favoris »
    /// entry — a channel with a star only (`offersFavourite`), last of the row.
    private let infoPanelFavouriteButton = UIButton(type: .system)
    #endif
    /// "channelId|tag" of the logo shown or being fetched.
    private var channelLogoKey: String?
    private var channelLogoTask: Task<Void, Never>?
    #if os(tvOS)
    /// Poster + "Series · S1E4" above the title in the tvOS HUD.
    ///
    /// The HUD carried the episode title and nothing else, so a viewer who
    /// woke the controls mid-episode was told *which episode* and never which
    /// series or where in it — the two things the iPhone lock screen has shown
    /// all along, via `NowPlayingInfoController`. Both are filled from the
    /// `getItem` the chapter fetch already makes, so neither costs a request.
    private let contextArtwork = UIImageView()
    private let contextLabel = UILabel()
    private var contextArtworkWidth: NSLayoutConstraint?
    /// Gap between the poster and the title — folds to 0 with the poster.
    private var contextArtworkGap: NSLayoutConstraint?
    /// Gap between the context line and the title — folds to 0 when there is
    /// no context line, since an empty label still occupies its line height.
    private var contextLabelGap: NSLayoutConstraint?
    private var contextArtworkTask: Task<Void, Never>?
    #endif
    private let timeLabel = UILabel()
    private let durationLabel = UILabel()
    private let skipHUD = InsetLabel()
    private var skipHUDHide: DispatchWorkItem?
    /// Multi-line notice for something the user must READ — the explanation a
    /// hand-picked TrueHD track gets. Not `ToastCenter`: its overlay is mounted
    /// in SwiftUI at the app root, i.e. UNDER this `.overFullScreen` controller,
    /// so a toast raised during playback is never seen. Not `skipHUD` either,
    /// a fixed-height single line that truncates a sentence.
    private let noticeView = UIView()
    private let noticeGlyph = UIImageView()
    private let noticeTitle = UILabel()
    private let noticeMessage = UILabel()
    private var noticeHide: DispatchWorkItem?

    // Shared rich-HUD elements — the iOS HUD now mirrors the tvOS transport
    // (same visual language): an always-on chapter strip, a native-style
    // center play/pause flash, and a native ±10 s skip indicator.
    private let chapterScroll = UIScrollView()
    private let chapterStack = UIStackView()
    private var chapterFetchTask: Task<Void, Never>?
    // Lazy thumbnail loads spawned by fetchChapters — tracked so an episode
    // swap / dismiss cancels the previous episode's in-flight image downloads
    // instead of letting them race the new stream's open on slow links.
    private var chapterThumbTasks: [Task<Void, Never>] = []

    /// Chapter-thumbnail fetches held back until the media is confirmed open, so
    /// they can't compete with the stream's own bytes during the open window.
    /// Fired (and cleared) by `noteMediaOpened`, re-queued and cleared by
    /// `fetchChapters` — the only thing that rebuilds the chip list the closure
    /// indexes into. Notably NOT cleared by `beginOpenLoading`: the error-retry
    /// and wake re-resolve paths go through it without re-running
    /// `fetchChapters`, so dropping it there loses the thumbnails for good.
    private var pendingChapterThumbnails: (@MainActor () -> Void)?
    private var chapterStartTicks: [Int] = []
    /// The chip carrying `.selected` — the chapter playing now. Written on
    /// change only, from `writeTimeLabels` (see `markCurrentChapter`).
    private var selectedChapterIndex: Int?
    private var chapterHeightConstraint: NSLayoutConstraint?
    private let centerGlyph = UIImageView()
    private var centerGlyphHide: DispatchWorkItem?
    private let skipGlyph = UIImageView()
    private var skipGlyphHide: DispatchWorkItem?
    /// Centered "loading" spinner. Shown whenever the engine is opening or
    /// (re)buffering — initial open, a mid-stream retry, a network re-buffer —
    /// so a stall reads as "working on it" instead of a frozen frame, and a
    /// retry confirms the action registered. Hidden the moment frames flow.
    private let loadingIndicator = UIActivityIndicatorView(style: .large)

    // Trickplay scrub previews (server-generated thumbnail grids). The bubble
    // is shown only while scrubbing; `TrickplayController` resolves position →
    // cropped thumb and re-fires `onTileLoaded` when an async tile lands.
    private let trickplay = TrickplayController()
    private let scrubPreview = UIImageView()
    private var scrubPreviewCenterX: NSLayoutConstraint?
    private var lastPreviewMs: Int32 = 0

    // Playback speed. Persisted per-session only (deliberate — 2× is a viewing
    // mode, not a setting). libVLC resets rate on media swap, so `.playing`
    // re-applies it after episode nav / retry. This is the USER's speed, the
    // one the menu, the HUD and Now Playing show; the engine may run at
    // `TrueHDTempoPolicy.regroupingRate` instead (`applyEngineRate`).
    private var playbackRate: Float = 1.0
    /// The audio track the app last asked the engine for, until the engine's
    /// (cached) selection reports it — see `applyEngineRate`.
    private var requestedAudioTrackId: String?
    private var requestedAudioTrackDeadline: Date?
    /// The audio track this opening wants, by ordinal, while libVLC does not
    /// list it yet: the first `.tracksChanged` may announce one track of two.
    /// Same rule as `pendingRememberedSubtitleOrdinal`; the viewer's pick ends it.
    private var pendingAudioOrdinal: Int?
    /// The last engine rate `applyEngineRate` logged, so a re-set of the same
    /// target (libVLC's read-back lags) does not log again. Reset per media.
    private var lastEngineRateTarget: Float?
    private static let speedOptions: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    // Audio/subtitle delay in ms (positive = track plays later). Reset on
    // every media change — delays compensate per-file mux drift.
    private var audioDelayMsState = 0
    private var subtitleDelayMsState = 0

    // Stats overlay ("nerd stats") — repainted by the 1s tick while visible.
    private let statsPanel = PlayerStatsPanel()
    private var statsVisible = false

    // Next-episode countdown card (outro + autoPlayNext + nextEpisode).
    private var nextUpCard: NextUpCountdownView?
    private var nextUpCancelledForThisItem = false

    /// VoiceOver strings for every icon-only HUD control (`PlayerAccessibility`).
    /// Built once: the labels are fixed for the player's lifetime, and the app's
    /// language cannot change while it is on screen.
    ///
    /// Cross-platform on purpose — the loading spinner is shared chrome, and a
    /// tvOS viewer using VoiceOver needs its label as much as an iPhone one.
    private lazy var hudA11y = PlayerHUDAccessibility { [self] key in loc.localized(key) }
    /// Spoken durations for the scrub control's `accessibilityValue` — read on
    /// the 1 s tick, so the formatter is built once and injected.
    private lazy var spokenTime = PlayerTimeFormat.makeSpokenFormatter(languageCode: loc.languageCode)

    #if os(iOS)
    private let closeButton = UIButton(type: .system)
    private let playPauseButton = UIButton(type: .system)
    /// The glyph `setPlayPauseIcon` last drew (`true` = ⏸), `nil` before the first.
    private var shownPlayPauseGlyph: Bool?
    private let audioButton = UIButton(type: .system)
    private let subtitleButton = UIButton(type: .system)
    private let skipBackButton = UIButton(type: .system)
    private let skipFwdButton = UIButton(type: .system)
    private let prevButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let transportRow = UIStackView()
    /// The HUD's movable constraints, one set per layout mode (see
    /// `PlayerPostureLayout`); exactly one set is active at a time.
    private var regularHUDConstraints: [NSLayoutConstraint] = []
    private var tabletopHUDConstraints: [NSLayoutConstraint] = []
    /// Last known iPhone Duo hinge reading (`unknown` everywhere else).
    private var hingeReading: HingeReading = .unknown
    private var layoutMode: PlayerLayoutMode = .regular
    /// Table mode: the black lower half, BELOW `videoView` (the live mirror of
    /// the picture is drawn over it). Also receives the "show the deck" tap.
    private let tabletopBackdrop = UIView()
    /// Table mode: the deck's tint, INSIDE `controlsContainer`, so it fades with
    /// the HUD and leaves the pure black of `tabletopBackdrop`.
    private let deckTint = UIView()
    /// A mode switch deferred while the slider was held (`scrubberDone` applies it).
    private var layoutModePending = false
    /// The deck's lock (table mode): locked, the deck never hides. Remembered.
    private var hudLocked = UserDefaults.standard.bool(forKey: SettingsKey.playerTabletopHUDLocked)
    /// Deck-only controls (hidden in regular).
    private let lockButton = UIButton(type: .system)
    private let titleBlockButton = UIButton(type: .system)
    private let chaptersButton = UIButton(type: .system)
    /// The scrub block's ground (the slider and both times sit on it).
    private let scrubBlock = UIView()
    private var chapterTitles: [String] = []
    /// « 2010 », « 15 min » — from the `getItem` `fetchChapters` already makes.
    private var tabletopItemBase: [String] = []
    /// The film bar's thumbnail, taken when the deck appears.
    private var tabletopThumbnail: UIImage?
    private var tabletopThumbnailTicks = 0
    /// Blur + fade over the mirrored picture (table mode), under the HUD.
    private let haloVeil = TabletopHaloVeil()
    /// Above `videoView`, same frame: holds libVLC's subtitle view once lifted
    /// out of the mirror (see `liftSubtitlesOutOfMirror`).
    private let subtitleOverlay = UIView()
    private static let titleLeading: CGFloat = 24
    /// The HUD edges `applySideColumnReach()` moves (iPhone Duo closed, landscape).
    private struct SideReachEdges {
        let closeTrailing: NSLayoutConstraint
        let sliderLeading: NSLayoutConstraint
        let timeLeading: NSLayoutConstraint
        let chapterLeading: NSLayoutConstraint
        let chapterTrailing: NSLayoutConstraint
    }
    private var sideReachConstraints: SideReachEdges?
    /// `PlayerScrubSlider`, not a plain `UISlider` — see its own doc comment:
    /// VoiceOver's adjust gesture has to become a SEEK, and on a stock slider
    /// nothing here would make it one (`scrubberChanged` bails unless the slider
    /// is really being dragged).
    private let slider = PlayerScrubSlider()
    private var isScrubbing = false
    /// Interactive swipe-down-to-dismiss: the whole player surface follows the
    /// finger; releasing past the threshold (or flicking down) closes the
    /// player, otherwise it springs back.
    private var dismissPan: UIPanGestureRecognizer?
    /// True once the current drag has crossed the dismiss threshold — gates the
    /// haptic tick so it fires once per crossing, not every frame.
    private var dismissPastThreshold = false
    private let dismissHaptic = UIImpactFeedbackGenerator(style: .medium)
    /// Hold-to-2× (YouTube style): long-press on the bare video surface plays
    /// at 2× while held, restoring the user's chosen rate on release.
    private var holdPress: UILongPressGestureRecognizer?
    private var isHoldBoosting = false
    private let speedButton = UIButton(type: .system)
    private let statsButton = UIButton(type: .system)
    /// « Chaînes » — a channel with a channel list only (`showsChannelsButton`);
    /// in both constraint sets (the speed slot in the regular cluster, a block
    /// of the deck's settings row in table mode).
    private let channelsButton = UIButton(type: .system)
    /// A channel's favourite star (`offersFavourite`): the cluster's leftmost
    /// icon in the regular set (so nothing else moves), a block of the deck's
    /// settings row in table mode.
    private let favouriteButton = UIButton(type: .system)
    /// The « Chaînes » panel while it is open (`openChannelsPanel`), hosted
    /// over the picture in the rect `placeChannelsPanel` gives it.
    private var channelsPanelHost: UIHostingController<LiveChannelPanel>?
    private var channelsPanelConstraints: [NSLayoutConstraint] = []
    /// Whether the active regular set put a channel's title under the cluster.
    private var regularTitleStacked: Bool?
    /// The title's own top (safe area + `titleTop`): off only while a
    /// channel's title is stacked under the cluster.
    private var titleTopConstraint: NSLayoutConstraint?
    /// The title block's leading edge, moved past the iPad's window buttons
    /// (`applyWindowControlsInset`).
    private var titleLeadingConstraint: NSLayoutConstraint?
    #else
    // tvOS custom transport: a focusable scrub bar + a focusable control row.
    // No on-screen Play/Pause button — the Siri Remote has a physical one;
    // feedback is the center glyph flash only.
    private let tvScrub = TVScrubBar()
    /// The end-of-series card, while it is on screen. Non-nil is what makes it
    /// claim focus in `preferredFocusEnvironments`.
    private var endOfSeriesCard: TVEndOfSeriesCard?
    /// The player's own option sheet — audio, subtitles, speed, the two delays.
    /// Replaces the system action sheet those five pickers used to raise; see
    /// `TVOptionPanel`.
    private var optionPanel: TVOptionPanel?
    private var optionPanelScrim: UIView?
    /// The control focused when the panel came up: `endPicker` hands the
    /// focus back to it, then forgets it.
    private weak var optionPanelOpener: UIView?
    /// The actions behind the visible rows, index-aligned with them.
    private var optionPanelActions: [() -> Void] = []
    /// Bumped by every render. A row's action that re-renders the panel — the
    /// delay nudges do, to show their running value — leaves it open; anything
    /// else closes it. Comparing the count before and after the action is what
    /// tells the two apart, without a flag each caller would have to set.
    private var optionPanelGeneration = 0
    private let controlBar = UIStackView()
    /// True while the user is sliding the scrub bar via the Siri Remote touch
    /// surface — suppresses the periodic time tick so the preview isn't
    /// snapped back (mirrors the iOS slider's `isScrubbing`).
    private var isScrubbing = false
    private let tvAudioButton = UIButton(type: .system)
    private let tvSubtitleButton = UIButton(type: .system)
    private let tvPrevButton = UIButton(type: .system)
    private let tvNextButton = UIButton(type: .system)
    private let tvSpeedButton = UIButton(type: .system)
    /// « Épisodes » and its panel (`EpisodePanel.swift`), over the lower part
    /// of the HUD: open, it takes the place of the bar, buttons and chapters.
    private let tvEpisodesButton = UIButton(type: .system)
    private let tvTransportScrim = UIView()
    private var episodePanel: TVEpisodePanel?
    private var episodePanelOpen = false
    /// Built at the first press: nothing is asked for it before.
    private lazy var episodeLoader: EpisodePanelLoader = {
        let loader = EpisodePanelLoader(api: apiClient, userId: userId)
        loader.onChange = { [weak self] in self?.renderEpisodePanel() }
        return loader
    }()
    /// tvOS info panel (native convention: swipe down on the touch surface
    /// while watching opens a settings strip): speed / audio / subtitles /
    /// delays / stats. Shown only while the HUD is hidden — when the HUD is
    /// up, down-swipes belong to the focus engine.
    private let infoPanel = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
    private let infoPanelStack = UIStackView()
    /// The row scrolls with focus, like the chapter strip: on a channel the
    /// star makes it six entries, wider than the 1920 pt screen (measured
    /// ≈ 2 100 pt in French), and an unbounded centred row cut BOTH ends —
    /// the focused first entry included. Centred while it fits.
    private let infoPanelScroll = UIScrollView()
    /// Kept from each screen edge at the row's two ends.
    private static let infoPanelSideMargin: CGFloat = 80
    private var infoPanelVisible = false
    /// The « Chaînes » strip of a channel's HUD, above the control bar —
    /// hidden (out of the focus map) for anything else and until a hidden-HUD
    /// select asks for it (`showLiveChannels`).
    private let channelStrip = TVLiveChannelStrip()
    private var channelStripVisible = false
    /// One-shot: the strip has just been asked for, focus goes to the CURRENT
    /// channel (cleared once a card holds focus, or the strip closes).
    private var channelStripWantsFocus = false
    /// Between the strip and the control bar, full width: Down from any card
    /// reaches the centred bar, Up from the bar reaches the strip.
    private let channelStripGuide = UIFocusGuide()
    /// The empty end of the chapter row, when the chapters do not fill it:
    /// Down from a button with no chapter under it reaches the last one.
    private let chapterGuide = UIFocusGuide()
    #endif

    /// Series name resolved by `fetchChapters`' `getItem` at playback start.
    /// Reused by `showEndOfSeriesOverlay` so the end-of-series card doesn't
    /// re-fetch the whole item purely for its `seriesName` (the getItem TTL has
    /// long expired by playback end). Reset per-media (episode swap / reload).
    private var resolvedSeriesName: String?
    /// Whether the item on screen is an EPISODE, from the same `getItem` the
    /// chapter fetch makes. `nil` until it lands; the countdown card treats
    /// unknown as an episode, the conservative reading (see
    /// `NextUpCountdownPolicy`). A film reaches this presenter with a "next"
    /// only through a collection's « Tout lire ».
    private var resolvedIsEpisode: Bool?
    /// Pending target, coalesced ±N commit, settle window and the `engineSeek`
    /// funnel every seek path goes through — see `SeekMachine`.
    private lazy var seeks = makeSeekMachine()

    private var reporter: PlaybackReporter?
    private let remoteCommands: RemoteCommandController
    private let nowPlaying: NowPlayingInfoController
    /// Watches for a wedged video decoder — the one failure mode no other
    /// guard in this file can see. See `PictureStallPolicy`.
    private var pictureStall = PictureStallPolicy()
    /// Watches the INPUT, which dies ~20 s before the picture does when the
    /// origin cancels a direct stream. See `FeedStallPolicy`.
    private var feedStall = FeedStallPolicy()
    /// `logVerboseFeedSample`'s cadence and its previous byte count (Debug /
    /// TestFlight builds only).
    private var verboseFeedTicks = 0
    private var verboseFeedLastReadBytes: UInt64?
    /// The follow-up that escalates a re-anchor to a full rebuild if the byte
    /// count has not moved since. Without it a re-anchor onto a genuinely dead
    /// link would hold its own seek-settle window (30 s backstop) with both
    /// watchdogs standing down behind it.
    private var feedReanchorWatchdog: DispatchWorkItem?
    private var progressTimer: Timer?
    private var hideControlsWorkItem: DispatchWorkItem?
    private var didSeekToStart = false
    /// Engine clock at the first tick of the current open (nil before it,
    /// reset by `beginOpenLoading()`) — what `ResumeSeekPolicy` measures the
    /// playback of a length-less open from.
    private var openFirstTickMs: Int32?
    /// A resume seek given up (`ResumeSeekPolicy.giveUp`): the reports keep
    /// it (`PlaybackReporter.heldResumeSeconds`) until the playhead reaches it
    /// again (a tick or a landed seek, `givenUpResumeKept`). Survives a retry;
    /// an episode or channel change drops it.
    private var givenUpResumeSeconds: Double?
    /// The viewer's last play/pause request was a PAUSE. Kept apart from the
    /// engine state because a pause sent to an engine whose input is blocked
    /// (a stalled feed) is queued and never applied: the state stays
    /// `.playing`, and the rebuild that follows used to resume playback the
    /// viewer had stopped (recette 2026-10-08, M6-06). A re-opened media honours
    /// it (`pauseOnOpen`); an episode change drops it.
    private var pauseIntended = false
    /// A pause still to be applied — a rebuild or a retry re-opened the media
    /// while `pauseIntended` held, or the viewer paused during the resume seek:
    /// once that seek has landed (`onEngineTimeChanged`). One-shot, cleared by
    /// `beginOpenLoading()` and a play press.
    private var pauseOnOpen = false
    /// True once the player has reported a real (non-zero) position. The skip
    /// intro/outro button stays hidden until then — otherwise a segment that
    /// starts at 0 flashes the button during the loading spinner.
    private var hasValidTime = false
    /// Last real (non-zero) playhead position, in ms. Tracked every tick so a
    /// mid-stream error retry can resume at the point it dropped instead of
    /// restarting at 0 (the initial resume-seek has already fired by then, so
    /// `startTime` alone wouldn't re-seek). See `handlePlaybackError`.
    private var lastKnownPositionMs: Int32 = 0
    /// The position an unexpected `.stopped` was judged at, handed to the
    /// error path (`PlaybackRetryPolicy.failurePositionMs`): the settle window
    /// it read is gone by then.
    private var failureStopPositionMs: Int64?
    /// Where the film ended, set by the `.ended` decision: SwiftVLC zeroes its
    /// clock on `.stopped`, so the stop report must not read it. Reset by
    /// `beginOpenLoading()`. See `PlaybackReporter.heldPositionSeconds`.
    private var endedAtMs: Int64?
    /// Explicit HUD state so single-tap toggling never depends on mid-animation
    /// `alpha` reads.
    private var controlsVisible = true

    /// The position currently shown by the time labels, as (whole seconds, media
    /// length). Every writer of those labels goes through `writeTimeLabels` so
    /// this stays an accurate mirror of what's on screen — which is what lets
    /// `paintPosition` skip a redundant repaint. `nil` ⇒ unknown, repaint next
    /// time; reset by `beginOpenLoading()` so fresh media always repaints.
    private var lastPaintedPosition: (seconds: Int32, lengthMs: Int32)?

    /// Debounce for the Menu button: a single press can be delivered to both
    /// the press gesture recognizer and `pressesBegan`; this collapses them to
    /// one peel action so it never hides-then-dismisses on a single press.
    private var lastMenuHandledAt = Date.distantPast
    /// One tap recognizer disambiguates single vs double itself (no
    /// `require(toFail:)` — that was starving the single tap). A single tap's
    /// toggle is deferred briefly; a second tap inside the window cancels it
    /// and seeks instead.
    private var pendingTapWork: DispatchWorkItem?
    private var lastTapTime: TimeInterval = 0

    // P3: skip intro/outro
    private var segments: [MediaSegmentDto] = []
    private var segmentFetchTask: Task<Void, Never>?
    private var activeSegmentType: MediaSegmentType?
    /// Opt-in auto-skip (#160). Read once per media open, next to the segment
    /// fetch, so a toggle flipped mid-session applies at the next episode.
    private var autoSkip: AutoSkipPreferences = .off
    /// Segments this media has already skipped on its own (`AutoSkipPolicy.key`),
    /// so a rewind into the intro is honoured rather than skipped again. Reset
    /// with the segments.
    private var autoSkippedSegmentKeys: Set<String> = []
    private let skipButton = UIButton(type: .system)
    /// Bumped by every `setSkipButtonVisible`: an animated hide finishes only
    /// if nothing changed the button since it started.
    private var skipButtonGeneration = 0
    #if os(iOS)
    /// What the skip button makes way for (`clearSkipButton`): the remaining
    /// time while the HUD is up, the stats panel in table mode.
    private lazy var skipClearOfTime = skipButton.trailingAnchor.constraint(
        lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -12)
    private lazy var skipClearOfStats = skipButton.bottomAnchor.constraint(
        lessThanOrEqualTo: statsPanel.topAnchor, constant: -12)
    #else
    /// Above the HUD's bar while it is up (`placeCornerPrompts`): the skip
    /// button, and the next-up card (which goes with its card).
    private lazy var skipLift = skipButton.bottomAnchor.constraint(
        equalTo: durationLabel.topAnchor, constant: -Self.cornerPromptGap)
    private static let cornerPromptGap: CGFloat = 20
    #endif
    /// What raises the next-up card while the HUD is up (`placeCornerPrompts`).
    private var nextUpCardLift: [NSLayoutConstraint] = []

    // P3: sleep timer
    private var sleepRemaining: TimeInterval = 0
    private var sleepActive = false
    /// The sleep timer has just asked for a pause the engine has not confirmed:
    /// a media that runs out in between must not chain (`EpisodeEndPolicy`).
    private var sleepPausePending = false
    /// « Toujours là ? » while it is on screen.
    private weak var sleepPrompt: UIAlertController?
    /// The media ended under that pause: the next play press acts on the end.
    private var endHeldBySleepTimer = false

    // P3: end-of-series / error
    private var didReportEnd = false
    private var didRetry = false
    /// Retries spent at one place in the film — see `RetryLoopGuard`.
    private var retryLoop = RetryLoopGuard()
    /// Set while an error retry sits between its failure and its `play()` (it
    /// awaits the proxy check, then the audio session — see
    /// `handlePlaybackError`): the attempt it replaces can still emit a late
    /// error in that window, and that must not be read as the retry failing. A
    /// token rather than a Bool, so an abandoned retry (episode swap, wake
    /// re-resolve) can never clear a newer retry's guard.
    private var pendingRetryToken: Int?
    private var retryTokenCounter = 0
    // True once `noteMediaOpened()` has confirmed a demuxer exists. Until then
    // the spinner stays up whatever libVLC says about the state — see
    // `clearLoadingIfOpen()`.
    private var mediaConfirmedOpen = false
    // Held weakly so a late-arriving successful open can tear down the failure
    // alert (libVLC's connection can complete after the watchdog gave up).
    private weak var errorAlert: UIAlertController?
    // Set when a film gives up (« Lecture impossible », « Fichier endommagé »),
    // cleared by the next open or a late recovery: the reports then hold
    // `lastKnownPositionMs`, never the clock SwiftVLC reset to 0. A strong
    // flag, not `errorAlert`: that one is weak, set only after `present`, and
    // gone once « Fermer » has dismissed it.
    private var playbackGaveUp = false
    // Wall-clock of the first open of this session — the fallback reference of
    // `elapsedSincePlay()` while no `play()` has been issued yet.
    private var firstPlayStart = Date.distantPast
    // Whether the current media is being fetched through the in-app loopback
    // proxy (broken-IPv6 servers). Lets the error fallback avoid re-proxying.
    private var usingProxy = false

    // SwiftVLC end-of-media disambiguation: `.stopped` fires for natural end,
    // teardown, AND media swap. `isTearingDown` suppresses end handling during
    // dismissal; `lastPlayStart` ignores the `.stopped` that can follow a
    // fresh `play(media)` (old media winding down). It is nil from the moment
    // a fresh open begins (`beginOpenLoading()`) until that open's `play()`:
    // every stop in that gap belongs to the media being replaced, which is
    // also what keeps a failed attempt's trailing `.stopped` from being handled
    // a second time once its retry is under way.
    private var isTearingDown = false
    #if os(tvOS)
    /// The tvOS HUD title (a film, an episode).
    static let tvTitleFontSize: CGFloat = 18
    /// A CHANNEL's title on tvOS (« 2 · Banc Ciné »), read from the sofa —
    /// the badge and the programme line beneath scale with it from their
    /// film sizes, so the block stays balanced (`applyLiveVisibility`, the
    /// one applier). Owner's pick among 28 / 32 / 38 (captures 28/11).
    static let tvLiveTitleFontSize: CGFloat = 32
    /// « EN DIRECT » and the programme line at the film title's size.
    static let tvLiveBadgeBaseFontSize: CGFloat = 18
    static let tvProgrammeBaseFontSize: CGFloat = 20
    #endif
    /// Released by `finishReplacement` before its view loaded (no reporter).
    private var releasedBeforeLoad = false
    private var lastPlayStart: Date?

    // Episode-nav race guard (same pattern as NowPlayingInfoController):
    // bumped at every navigateToEpisode call and re-checked after its awaits so
    // a slow PlaybackInfo can't apply stale state over a newer navigation —
    // and never after teardown (which would restart the engine and re-arm a
    // progress timer nothing will ever invalidate).
    private var navGeneration = 0
    /// The episode previous / next is negotiating; `itemId` still names the one left.
    private var episodeOnItsWay: String? { episodeNavTarget?.gen == navGeneration ? episodeNavTarget?.id : nil }
    private var episodeNavTarget: (id: String, gen: Int)?

    // MARK: Live TV channel state

    /// The media on screen is a live TV channel (`PlaybackInfo.isLive`).
    private var isLive: Bool { info.isLive }
    /// The current channel's ONE fresh negotiation after a failure has been
    /// spent (`LivePlaybackPolicy.failureAction`). Reset by a zap, by
    /// « Réessayer », and by 30 s of healthy playback after the re-open.
    private var liveDidRenegotiate = false
    /// Seconds the re-opened stream has played since `liveDidRenegotiate` was
    /// set — counted on the 1 s heartbeat.
    private var liveHealthySeconds = 0
    private static let liveRenegotiationRenewSeconds = 30
    /// When the viewer paused the channel, for `LivePlaybackPolicy.resumeAction`.
    private var livePausedAt: Date?
    /// The pause's last heartbeat, and its longest gap between two — an app
    /// suspended during the pause sent no ping (`serverSilenceLimit`).
    private var livePauseLastBeat: Date?
    private var livePauseSilence: TimeInterval = 0
    /// The timeshift window of the channel's play session — nil from a fresh
    /// open (zap, re-open) until its first tick anchors it.
    private var liveTimeline: LiveTimeline?
    /// A restart of the same session on its way: its target (the position
    /// until the first tick), when it started, and its no-picture watchdog.
    private var liveRestartTargetMs: Int32?
    private var liveRestartStartedAt: Date?
    private var liveRestartWatchdog: DispatchWorkItem?
    /// The `navGeneration` of the live swap (a zap away from a channel, or a
    /// `reopenLive`) between its stop of the outgoing stream and the `play()`
    /// of the next one. A token rather than a Bool, like `pendingRetryToken`:
    /// a swap overtaken by a newer one must never clear the newer one's flag.
    private var liveSwapGeneration: Int?
    /// A live swap is in flight: the outgoing stream is stopped and closed,
    /// so any failure signal now is that dead stream's (or the swap owns the
    /// recovery). `failureAction(reopenInFlight:)` reads it, and the
    /// « re-open at the held position » path stands down behind it.
    private var liveSwapInFlight: Bool { liveSwapGeneration != nil }
    /// The Task of the live swap in flight, until its network work is over
    /// (cleared with its flag by `endLiveSwap`). A newer swap awaits it before
    /// negotiating: an overtaken swap may hold a negotiation still open on the
    /// server, which it releases — awaited — when it comes back stale. On a
    /// one-stream tuner, negotiating the next channel meanwhile was refused.
    private var liveSwapTask: (gen: Int, task: Task<Void, Never>)?
    /// How long a swap waits for the one it overtook. That one can be inside
    /// its PlaybackInfo POST, whose own timeout is 20 s, then its awaited
    /// release (a close + `stopEncoding`, normally well under a second): 25 s
    /// covers both with margin. Past it the server is unresponsive anyway, and
    /// the new swap negotiates regardless — the worst case is a refused open,
    /// which ends on the existing failed-zap path (« Impossible d'ouvrir … »,
    /// re-open, then « La chaîne ne répond plus »); the overtaken release
    /// still lands on its own when the server answers.
    private static let liveSwapChainTimeout: TimeInterval = 25
    /// The channel's stream was released while the viewer had it paused (a
    /// wake, a dead engine or a stop during the pause): nothing is open, so
    /// the next play re-opens at the live edge whatever the pause lasted.
    private var liveReleasedWhilePaused = false
    /// The channel the zap in flight is heading to — set at the press, cleared
    /// when that zap reaches its `play()` or is abandoned. Previous / next, the
    /// title and the programme follow IT at once (`headLiveZap`), so a second
    /// quick press counts from it, not from the channel still on screen.
    private var liveZapTarget: EpisodeRef?
    /// The channel a press counts from and the HUD describes.
    private var liveHeadingId: String { liveZapTarget?.id ?? itemId }
    /// The title of the channel `itemId` names — what a failed zap restores.
    private var onScreenTitle: String
    /// The last channel list read from `liveChannels` (programme, logo).
    private var liveChannelList: [LiveChannel] = []
    /// A read of `liveChannels` has landed, even an empty one: what tells the
    /// « Chaînes » panel « loading » from « no channel » (`liveChannelList`
    /// never stores an empty answer).
    private var liveChannelListLoaded = false
    /// The programme read in flight, then its sleep until the next read.
    private var liveProgrammeTask: Task<Void, Never>?
    /// The channel an open of which `openingLoader` shows (nil: none).
    private var currentOpening: OpeningRequest?
    /// What `openingLoader` shows, the viewer's wait it measures, and its
    /// image / logo / slow-message work (which fetches run during the open:
    /// `docs/rules/live-tv.md`, « The opening screen »).
    private var openingContent: OpeningContent?
    private var openingWait: OpeningWait?
    private var openingSlowAnnounced = false
    /// The first open hid the HUD for the screen: a table mode found later
    /// (its mode is read after the view loads) shows the deck back, and
    /// tvOS skips the channel pill that screen already said.
    private var openingHidHUD = false
    /// Same, for the table-mode check alone: kept until the first layout
    /// pass reads the mode — a direct-play film confirms its open (which
    /// clears `openingHidHUD`) before the view has appeared.
    private var openingHidHUDBeforeMode = false
    /// The screen was up when the app went to the background.
    private var openingBackgrounded = false
    /// The open was confirmed while the screen was up and no picture is
    /// shown yet: the screen holds until one is (`OpeningPictureHold`).
    private var openingConfirmedAt: Date?
    /// « En pause » was announced for the current release (`sayLivePause`).
    private var livePauseSaid = false
    /// Polls libVLC's displayed-picture counter from the confirm on.
    private var openingHoldTask: Task<Void, Never>?
    /// An episode change waits for its `play()`: the episode it replaces still
    /// ticks meanwhile, and its tick must not confirm the new open
    /// (`OpeningLoaderPolicy.acceptsConfirm`, the live swap's
    /// `liveSwapInFlight` for films). Cleared by `beginOpenLoading` and at
    /// the `play()`.
    private var mediaSwapAwaitingPlay = false
    private var openingSlowTask: Task<Void, Never>?
    /// The programme image being fetched (nil once it landed or failed).
    private var openingImageInFlight: OpeningLoaderPolicy.ImageKey?
    private var openingImageTask: Task<Void, Never>?
    private var openingLogoKey: String?
    private var openingLogoTask: Task<Void, Never>?

    /// Our slot in `RemotePlaystateRouter` (inbound pause / seek / stop from
    /// another Jellyfin session). Handed back on teardown; the router ignores a
    /// stale token, so a late teardown cannot evict the player that replaced us.
    private var remotePlaystateToken = 0

    // App-lifecycle wake resilience. When the device sleeps (Apple TV / phone
    // locked) mid-playback, the stream socket dies AND the OS invalidates the
    // hardware VideoToolbox decode session + the audio session. On resume we
    // re-resolve a FRESH PlaybackInfo (new ApiKey + playSessionId) and rebuild
    // playback from where we left off. **Recovery runs on `didBecomeActive`, not
    // `willEnterForeground`** — tvOS won't hand out a valid VT hardware session
    // (or let the audio session activate) until the app is genuinely
    // foreground-active, so restarting any earlier reproduces the original bug:
    // a black frame (invalid VT session) with audio (`561015905`) errors flooding.
    private var didBackgroundWhilePlaying = false
    private var positionAtBackgroundMs: Int32 = 0
    private var backgroundedAt: Date?
    private var reResolve = ReResolveGate()
    private var didBecomeActiveObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?
    // A background longer than this is a genuine sleep/power-off: the VT decode
    // session is dead even if libVLC still reports `.playing`/`.paused`, so we
    // rebuild unconditionally. A shorter blip only rebuilds if the engine died.
    private static let wakeRebuildThreshold: TimeInterval = 8

    // "Media never opened" watchdog. libVLC 4.0 can fail to open a stream
    // (server 404/416 on the static URL, codec the demuxer rejects) by going
    // straight to `.stopped` with `lengthMs == 0` and emitting no
    // `.encounteredError` — none of the end/error guards match, so the user
    // is stranded on a frozen black screen. This fires if no valid time AND no
    // length has arrived within the timeout, routing to the normal error path.
    private var openWatchdog: Timer?
    // Short leash on the first attempt so a stalled open (e.g. degraded IPv6)
    // falls back to the proxy retry fast; the retry gets the longer leash.
    private static let firstOpenTimeout: TimeInterval = 15
    private static let retryOpenTimeout: TimeInterval = 30

    // Polish: a track/chapter picker is up — freeze the HUD behind it.
    private var pickerPresented = false

    // MARK: - SyncPlay ("Watch Together")
    // When the shared controller reports we're in a group at bind time, the
    // presenter's play/pause/seek entry points route through it (the server
    // echoes the command and THAT is what moves the playhead) instead of
    // touching the local engine.
    private let syncPlay = SyncPlayController.shared
    /// The group's count as this player was opened — see its own comment.
    private let syncPlayTitleCount = SyncPlayController.shared.titleCount
    /// Presence + waiting + event chrome. All three are information-only and
    /// non-interactive — see the RULE at the top of `SyncPlayHUD.swift`.
    private let syncPlayPresence = SyncPlayPresenceStrip()
    private let syncPlayWaiting = SyncPlayWaitingOverlay()
    private let syncPlayEvents = SyncPlayEventLine()
    /// Last participant list rendered, so a repaint can name who arrived or left.
    private var syncPlayLastParticipants: [String] = []
    /// Pending "show the waiting scrim" — cancelled if the group settles first.
    private var syncPlayWaitingWork: DispatchWorkItem?
    private static let syncPlayWaitingDelay: TimeInterval = 0.35
    /// « Quitter la séance ? » while it is on screen (#175). Weak, and also
    /// cleared by both of its actions: the tvOS Menu peel and `pressesBegan`
    /// read it to stand down behind the alert, so it must not outlive it.
    private weak var leaveConfirmationAlert: UIAlertController?
    /// The iOS track / speed / delay menu while it is on screen (tvOS raises
    /// its own panel, `optionPanel`).
    private weak var pickerSheet: UIAlertController?

    init(
        itemId: String, info: PlaybackInfo, title: String, startTime: Double?,
        previousEpisode: EpisodeRef?, nextEpisode: EpisodeRef?,
        episodeNavigator: EpisodeNavigator?, apiClient: any PlaybackAPI & LibraryAPI & ServerAPI & UserPreferencesAPI,
        userId: String, autoPlayNext: Bool, maxBitrate: Int, imageBuilder: ImageURLBuilder,
        loc: LocalizationManager, accountPreferences: UserPlaybackPreferences?,
        liveChannels: LiveChannelProvider? = nil, liveFavourites: LivePlayerFavourites? = nil,
        onDismiss: (() -> Void)?
    ) {
        self.itemId = itemId
        self.info = info
        self.accountPreferences = accountPreferences
        self.liveChannels = liveChannels
        self.liveFavourites = liveFavourites
        self.titleText = title
        self.onScreenTitle = title
        self.startTime = startTime
        self.previousEpisode = previousEpisode
        self.nextEpisode = nextEpisode
        self.episodeNavigator = episodeNavigator
        self.apiClient = apiClient
        self.userId = userId
        self.autoPlayNext = autoPlayNext
        self.maxBitrate = maxBitrate
        self.imageBuilder = imageBuilder
        self.loc = loc
        self.onDismiss = onDismiss
        var navTarget: ((EpisodeRef) -> Void)?
        var playPauseTarget: (() -> Void)?
        self.remoteCommands = RemoteCommandController(
            onNavigate: { ref in navTarget?(ref) },
            onTogglePlayPause: { playPauseTarget?() }
        )
        self.nowPlaying = NowPlayingInfoController(
            apiClient: apiClient, userId: userId,
            imageBuilder: imageBuilder, authToken: info.authToken
        )
        super.init(nibName: nil, bundle: nil)
        navTarget = { [weak self] ref in self?.navigateToEpisode(ref) }
        playPauseTarget = { [weak self] in self?.handleRemotePlayPause() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Released before its view loaded (`finishReplacement`), then
        // presented late anyway by UIKit: it must start nothing — no start
        // report for a session already released, no engine — and goes away
        // as soon as it has appeared (`dismissIfReleasedBeforeLoad`).
        guard !isTearingDown else {
            view.backgroundColor = .black
            logger.notice("VLC player loaded after being released — starting nothing")
            return
        }
        // Redirect libVLC's stderr firehose into OSLog. Done here rather than at
        // launch so `libvlc_new` (plugin scan) still happens on first playback.
        VLCEngineLog.installOnce()
        view.backgroundColor = .black
        setupVideoView()
        #if os(iOS)
        setupTabletopBackdrop()
        #endif
        setupControls()
        #if os(iOS)
        setupDeckTint()
        defer { installHingeObserver() }
        #endif
        setupSkipButton()
        // Above every HUD view: the slow line must not sit under its dim.
        openingLoader.hostYieldedStatus(in: view)
        setupGestures()
        setupReporter()
        startPlayback()
        applyLiveMode()
        if isLive {
            showLiveOpening(of: itemId, fallbackName: titleText)
            refreshLiveProgramme()
        } else {
            showMediaOpening(.firstOpen, title: titleText)
        }
        // A channel's first open shows its opening screen, not the HUD over
        // it (any tap / press reveals the HUD as ever); VoiceOver keeps it.
        if OpeningLoaderPolicy.startsWithHUDHidden(withScreen: currentOpening != nil,
                                                       voiceOverRunning: UIAccessibility.isVoiceOverRunning,
                                                       tableMode: isTableMode) {
            UIView.performWithoutAnimation { hideControlsImmediately() }
            openingHidHUD = true
            #if os(iOS)
            openingHidHUDBeforeMode = true
            #endif
        } else {
            scheduleHideControls()
        }
        setupLifecycleObservers()
        // VoiceOver: the player is the whole screen, so the app still drawn
        // behind the `.overFullScreen` presentation must not be reachable by
        // swiping, and the HUD stays up for as long as VoiceOver runs.
        view.accessibilityViewIsModal = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(voiceOverStatusChanged),
            name: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil
        )
        bindSyncPlay()
        remotePlaystateToken = RemotePlaystateRouter.shared.register { [weak self] command in
            self?.applyRemotePlaystate(command) ?? false
        }
    }

    // MARK: - VoiceOver (audit 2026-09-22, U6)

    /// The two-finger double tap: play / pause, the gesture VoiceOver users
    /// expect from any player — the same path as the on-screen button.
    override func accessibilityPerformMagicTap() -> Bool {
        guard !isOverlayOwningInput, mediaConfirmedOpen else { return false }
        playPauseTapped()
        return true
    }

    /// True while something other than the transport owns the screen — the
    /// teardown, an alert (error, leave confirmation), a picker, and on tvOS
    /// the option panel or the end-of-series card. Those layers take the HUD
    /// out of the focus map on purpose; a VoiceOver gesture must not bring it
    /// back behind them, nor toggle a playback nobody can see.
    private var isOverlayOwningInput: Bool {
        if isTearingDown || errorAlert != nil || leaveConfirmationAlert != nil || pickerPresented {
            return true
        }
        #if os(tvOS)
        if optionPanel != nil || endOfSeriesCard != nil { return true }
        #endif
        return false
    }

    #if os(iOS)
    /// The two-finger Z: close the player, exactly as the ✕ does (so a
    /// Watch Together session still asks before leaving the group).
    override func accessibilityPerformEscape() -> Bool {
        // The « Chaînes » panel peels first, like Menu on tvOS.
        if channelsSurfaceOpen {
            closeChannelsSurface()
            return true
        }
        closePlayer(.user)
        return true
    }
    #endif

    /// Turning VoiceOver on brings the HUD back and keeps it; turning it off
    /// hands the HUD back to its usual 4 s timer.
    @objc private func voiceOverStatusChanged() {
        if UIAccessibility.isVoiceOverRunning {
            hideControlsWorkItem?.cancel()
            guard !isOverlayOwningInput else { return }
            showControls()
        } else if controlsVisible {
            scheduleHideControls()
        }
    }

    #if os(iOS)
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    #endif

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard isBeingDismissed else {
            // Not a dismissal of THIS controller (its host went away under
            // it?): nothing is torn down here — say so, an orphan starts here.
            logger.info("VLC player view disappearing without its own dismissal")
            return
        }
        #if os(iOS)
        view.window?.windowScene?.askStatusBarAgain()
        #endif
        if !isTearingDown {
            reporter?.reportStop()
            teardown()
            onDismiss?()
        }
    }

    /// A new playback REPLACED this player, or `dismissPresentations`
    /// closed it (`PlayerPresentation`): the dismissal's own path, when UIKit
    /// did not run it — a player that left the presentation chain with the
    /// cover that presented it sees no `viewWillDisappear` with
    /// `isBeingDismissed`, and played on headless. Once: false when
    /// `viewWillDisappear` already ran it (`isTearingDown`).
    ///
    /// A player whose view never loaded (its present deferred, then dropped
    /// with the cover it was asked from) has no reporter: its negotiated
    /// info was never reported, so it is RELEASED here — its one close — and
    /// nothing else ran to be torn down (no engine, no SyncPlay binding: a
    /// group it never joined is not left).
    func finishReplacement() -> Bool {
        switch PlayerReplacementTeardown.action(isTearingDown: isTearingDown, hasReporter: reporter != nil) {
        case .none:
            return false
        case .releaseUnreported:
            isTearingDown = true
            releasedBeforeLoad = true
            logger.notice("VLC player closed before its view loaded — session released")
            PlayerPresentation.releaseServerSession(info, client: apiClient)
            onDismiss?()
            return true
        case .stopReported:
            logger.notice("VLC player closed without its own dismissal path — tearing down")
            reporter?.reportStop()
            teardown()
            onDismiss?()
            return true
        }
    }

    /// A player released before its view loaded that UIKit presented anyway:
    /// nothing runs in it, so it leaves at once.
    @discardableResult
    private func dismissIfReleasedBeforeLoad() -> Bool {
        guard releasedBeforeLoad else { return false }
        dismiss(animated: false)
        return true
    }

    #if os(tvOS)
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        dismissIfReleasedBeforeLoad()
    }
    #endif

    private func teardown() {
        isTearingDown = true
        RemotePlaystateRouter.shared.unregister(remotePlaystateToken)
        unbindSyncPlay()
        setLoading(false)
        cancelOpenWatchdog()
        cancelFeedReanchorWatchdog()
        progressTimer?.invalidate()
        progressTimer = nil
        remoteCommands.detach()
        nowPlaying.detach()
        hideControlsWorkItem?.cancel()
        pendingTapWork?.cancel()
        seeks.cancelPending()
        skipHUDHide?.cancel()
        noticeHide?.cancel()
        lateSubtitleTask?.cancel()
        lateSubtitleNotice?.cancel()
        subtitleHoldCheck?.cancel()
        try? FileManager.default.removeItem(at: lateSubtitleDirectory)
        centerGlyphHide?.cancel()
        skipGlyphHide?.cancel()
        pendingTimeRefreshes.forEach { $0.cancel() }
        pendingTimeRefreshes = []
        segmentFetchTask?.cancel()
        chapterFetchTask?.cancel()
        liveProgrammeTask?.cancel()
        liveProgrammeTask = nil
        openingSlowTask?.cancel()
        openingLogoTask?.cancel()
        cancelOpeningArtwork()
        endOpeningHold()
        openingLoader.hideAtOnce()
        channelLogoTask?.cancel()
        channelLogoTask = nil
        chapterThumbTasks.forEach { $0.cancel() }
        chapterThumbTasks = []
        pendingChapterThumbnails = nil
        #if os(tvOS)
        dismissOptionPanel()
        if episodePanel != nil { episodeLoader.cancel() }
        // The HUD poster outlives the two media-swap paths that cancel it
        // otherwise, so a dismissal mid-fetch would leave an authenticated GET
        // nobody consumes — and, if it landed during the dismiss animation, a
        // write plus a `layoutIfNeeded()` into a controller already tearing
        // down. Same discipline as every other unstructured task here.
        contextArtworkTask?.cancel()
        contextArtworkTask = nil
        #endif
        trickplay.reset()
        eventsTask?.cancel()
        eventsTask = nil
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        if let didBecomeActiveObserver { NotificationCenter.default.removeObserver(didBecomeActiveObserver) }
        backgroundObserver = nil
        didBecomeActiveObserver = nil
        #if os(iOS)
        pipController = nil
        #endif
        videoHost?.willMove(toParent: nil)
        videoHost?.view.removeFromSuperview()
        videoHost?.removeFromParent()
        videoHost = nil
        player.stop()
        PlaybackAudioSession.deactivate()
    }

    // MARK: - Engine bridge (SwiftVLC)

    /// Current position in ms, from `player.currentTime`.
    private var currentMs: Int32 {
        let c = player.currentTime.components
        return Int32(clamping: Int(c.seconds) * 1000
            + Int(c.attoseconds / 1_000_000_000_000_000))
    }

    /// Cached media length in ms (`mediaLengthMs`).
    private var lengthMs: Int32 { mediaLengthMs }

    /// True only while actively playing (as libVLC's own `isPlaying`, which
    /// was false during pause/stop/buffering).
    private var enginePlaying: Bool { player.state == .playing }

    private func makeSeekMachine() -> SeekMachine {
        // A channel seeks in its timeshift window: its own position and its
        // edge, never libVLC's length (frozen while behind, broken after a
        // restart) — and every reposition restarts the session's stream.
        let machine = SeekMachine(
            currentMs: { [weak self] in
                guard let self else { return 0 }
                return self.isLive ? self.livePositionMs : self.currentMs
            },
            viewerMs: { [weak self] in
                guard let self else { return 0 }
                return self.isLive ? self.livePositionMs : self.rebuildPositionMs
            },
            lengthMs: { [weak self] in
                guard let self else { return 0 }
                return self.isLive ? self.liveSeekLengthMs : self.lengthMs
            },
            engineState: { [weak self] in
                guard let state = self?.player.state else { return .other("gone") }
                switch state {
                case .opening: return .opening
                case .buffering: return .buffering
                case .playing: return .playing
                case .paused: return .paused
                default: return .other(state.description)
                }
            }
        )
        machine.performSeek = { [weak self] target in
            guard let self else { return }
            if self.isLive {
                // Nothing to restart (no timeline yet, a swap or the alert
                // owns the screen): no settle window to wait out either.
                if !self.restartLive(atMs: target, reason: "seek") { self.seeks.endSettle() }
            } else {
                try? self.player.seek(to: .milliseconds(Int(target)))
            }
        }
        machine.commitUserSeek = { [weak self] target in
            self?.userEngineSeek(ms: target)
            self?.refreshTimeUISoon()
        }
        machine.paint = { [weak self] ms, length in self?.paintPosition(ms, lengthMs: length) }
        machine.showSpinner = { [weak self] in self?.setLoading(true) }
        machine.onSettled = { [weak self] isPlaying in
            guard let self, self.syncPlay.isInGroup else { return }
            self.syncPlay.reportSeekSettled(isPlaying: isPlaying)
        }
        machine.onStranded = { [weak self] target in self?.handleStrandedSeek(targetMs: target) ?? false }
        // Where the playhead is after a landed seek, even with no tick to say
        // so (a seek in pause) — what `PlaybackEndPolicy.stopPositionMs` and a
        // retry's resume position read.
        // Unconditional: a seek back to 0 from the last seconds must not leave
        // the end-of-file position behind (`resumeSeconds` already refuses ≤ 1 s).
        // A landed seek at or past a given-up resume releases it, as a tick
        // there would (none comes in pause).
        machine.onLanded = { [weak self] target in
            guard let self else { return }
            self.lastKnownPositionMs = target
            self.givenUpResumeSeconds = PlaybackReporter.givenUpResumeKept(self.givenUpResumeSeconds, playheadMs: target)
        }
        machine.acceptsUserSeek = { [weak self] in self?.userSeeksAllowed ?? false }
        machine.holdsMissedTarget = { [weak self] in self?.isLive == false }
        // Playing below it, the resume is lost: held like one given up, under
        // the same exclusion (`ResumeSeekPolicy.decide`).
        machine.onMissedSeekOver = { [weak self] target in
            guard let self, !self.syncPlay.isInGroup else { return }
            self.givenUpResumeSeconds = PlaybackReporter.givenUpResumeKept(Double(target) / 1000, playheadMs: self.currentMs)
        }
        return machine
    }

    private func enginePlay() {
        sleepPausePending = false
        // The same answer as « Continuer »: another round of the timer.
        if dismissSleepPrompt() { startSleepTimerIfNeeded() }
        if endHeldBySleepTimer {
            // « Continuer » over a media that ended as the timer fired.
            endHeldBySleepTimer = false
            pauseIntended = false
            handlePlaybackEnded()
            return
        }
        // Behind « La chaîne ne répond plus » a play press (lock screen,
        // Control Center, a remote Unpause) must not re-open the channel and
        // take the alert down: « Réessayer » is the way back.
        if isLive, errorAlert != nil { return }
        // A play press during a re-open, a restart or a resume seek cancels a
        // pause asked meanwhile (all pause later, on `pauseOnOpen`).
        pauseOnOpen = false
        // A paused channel resumes from the paused picture (timeshift,
        // 2026-11-29): its play session kept every segment, so the SAME
        // stream restarts at the paused position — libVLC's own resume of a
        // live HLS stream lands ~12 s behind live whatever the pause. A pause
        // the session may not have survived (`LivePlaybackPolicy.resumeAction`),
        // or a stream released during the pause, re-opens at the live edge
        // instead; its swap closes the old stream ONCE (or, released
        // meanwhile, its latched stop is silent).
        if isLive, livePausedAt != nil || liveReleasedWhilePaused {
            let pausedFor = livePausedAt.map { Date().timeIntervalSince($0) }
            let silence = livePauseLongestSilence(now: Date())
            let released = liveReleasedWhilePaused
            livePausedAt = nil
            liveReleasedWhilePaused = false
            if !liveSwapInFlight {
                pauseIntended = false
                if released {
                    reopenLive(reason: "resume after a release during the pause")
                    return
                }
                switch LivePlaybackPolicy.resumeAction(pausedFor: pausedFor, longestSilence: silence) {
                case .reopenAtLiveEdge:
                    reopenLive(reason: "resume after a pause the session may not have kept")
                    return
                case .resumeInPlace:
                    if !restartLive(atMs: livePositionMs, reason: "resume in place", exact: true) {
                        reopenLive(reason: "resume: no timeline to resume in")
                    }
                    return
                case .resume:
                    break
                }
            }
        }
        pauseIntended = false; player.resume()
    }
    private func enginePause() {
        pauseIntended = true
        stampLivePause()
        // Paused while a restart / an open is still on its way: it opens,
        // then pauses on its first REAL tick — never now: a media paused
        // before it ticks never ticks, a restart never lands (its watchdog
        // then released the stream, the place lost).
        if isLive, !hasValidTime {
            pauseOnOpen = true
            return
        }
        // A film not showing yet, or its resume seek on its way: pause once
        // the picture is there.
        if pauseWaitsForResume, player.state != .paused {
            pauseOnOpen = true
            return
        }
        player.pause()
    }

    /// A film is heading to its resume position, to be paused there.
    private var pauseAwaitsPicture: Bool { pauseOnOpen && !isLive }

    private var pauseWaitsForResume: Bool {
        ResumeSeekPolicy.pauseWaits(
            hasTicked: hasValidTime, resumePending: startSeekPending,
            isSettlingOwnSeek: seeks.isSettlingOwnSeek, isLive: isLive
        )
    }

    /// Every pause of a live channel is timed — `enginePlay` asks how long,
    /// and how long the app was silent meanwhile — and leaves the live edge.
    private func stampLivePause() {
        guard isLive else { return }
        let now = Date()
        livePausedAt = now
        livePauseLastBeat = now
        livePauseSilence = 0
        liveTimeline?.notePause()
    }

    /// The channel is paused for real: stamped through `enginePause` AND the
    /// engine not playing (a PiP-window play leaves the stamp on a playing
    /// engine; a wake leaves a paused one `.buffering` for a moment).
    private var livePausedForReal: Bool {
        livePausedAt != nil && pauseIntended && player.state != .playing
    }

    /// `LivePlaybackPolicy.pauseHoldLimit`; a DEBUG build reads a shorter one
    /// from the `-debug.livePauseHoldSeconds` launch argument (bench only).
    private var livePauseHoldLimit: TimeInterval {
        #if DEBUG
        let seconds = UserDefaults.standard.double(forKey: "debug.livePauseHoldSeconds")
        if seconds > 0 { return seconds }
        #endif
        return LivePlaybackPolicy.pauseHoldLimit
    }

    /// `LiveTimeline.rewindLimitMs`; a DEBUG build reads a shorter one from
    /// the `-debug.liveRewindLimitSeconds` launch argument (bench only).
    private var liveRewindLimitMs: Int32 {
        #if DEBUG
        let seconds = UserDefaults.standard.double(forKey: "debug.liveRewindLimitSeconds")
        if seconds > 0 { return Int32(seconds * 1000) }
        #endif
        return LiveTimeline.rewindLimitMs
    }

    /// The longest stretch without a heartbeat since the pause (an app
    /// suspended in the background sends no ping) — including the one
    /// ending now.
    private func livePauseLongestSilence(now: Date) -> TimeInterval {
        max(livePauseSilence, livePauseLastBeat.map { now.timeIntervalSince($0) } ?? 0)
    }

    // MARK: - Live timeshift (restart of the same session)

    /// The channel's position in its session: the target of a restart still
    /// on its way (libVLC reads 0 then), else libVLC's time — the session's
    /// own clock, also after a restart (see `LiveTimeline`).
    private var livePositionMs: Int32 {
        if let target = liveRestartTargetMs { return target }
        if hasValidTime { return currentMs }
        return liveTimeline?.edgeMs(at: Date()) ?? 0
    }

    /// What the seek machine clamps a channel's target to: the edge, minus
    /// its margin (`SeekCoalescer.clamp` stops `endGuardMs` short of the
    /// length it is given). 0 without a timeline (nothing to seek in yet).
    private var liveSeekLengthMs: Int32 {
        guard let timeline = liveTimeline else { return 0 }
        return timeline.maxTargetMs(at: Date()) + SeekCoalescer.endGuardMs
    }

    /// Repositions a channel INSIDE its play session — a seek, a resume in
    /// place, « Direct »: the SAME stream URL (no server call, nothing to
    /// close), a fresh libVLC media at `:start-time`. One mechanism for every
    /// reposition (bench 29/11: 67 restarts on the iPhone, 10 on the Apple TV,
    /// picture in 0.4–2.6 s within the window, none lost; a plain libVLC seek
    /// after one does nothing, its length broken). The target is clamped to
    /// the window (`LiveTimeline`); it is the position until the first tick,
    /// which must land near it (`LivePlaybackPolicy.restartLanded`) — or the
    /// session is not what the timeline believes and the channel re-opens at
    /// the live edge, as it also does when no tick comes
    /// (`liveRestartTimeout`). Returns false when there is nothing to restart
    /// (no timeline yet, a swap or the alert owns the screen).
    @discardableResult
    private func restartLive(atMs requested: Int32, reason: String, exact: Bool = false) -> Bool {
        // Never on a stream the app has closed (released during a pause,
        // given up on): its URL would start an orphan transcode nobody stops
        // (bench 29/11, review C1 — the kill timer reaped it 64 s later).
        guard isLive, !isTearingDown, !liveSwapInFlight, errorAlert == nil, !liveReleasedWhilePaused,
              var timeline = liveTimeline else { return false }
        // A seek during a pause the session may not have survived (too long,
        // or the app silent): restarting it started a NEW 6 s transcode under
        // the old session (bench 29/11). Release it and keep the pause — the
        // next play re-opens at the live edge.
        if livePausedForReal, let pausedAt = livePausedAt,
           LivePlaybackPolicy.resumeAction(pausedFor: Date().timeIntervalSince(pausedAt),
                                           longestSilence: livePauseLongestSilence(now: Date())) == .reopenAtLiveEdge {
            releasePausedLiveChannel("\(reason) after a pause the session may not have kept")
            return false
        }
        let now = Date()
        // A resume restarts exactly where the picture paused — never snapped
        // ahead to the edge, never into the old-session re-open below.
        let target = exact ? timeline.resume(at: requested, at: now) : timeline.reposition(to: requested, at: now)
        liveTimeline = timeline
        // Back to the edge of an OLD session: a re-open is faster and truer
        // (`LiveTimeline.edgeRestartAgeLimit`); the window restarts with it.
        // A pause held across it is kept (`reopenLive` clears it at entry,
        // and opens paused on what it finds here when it plays).
        if timeline.followsEdge, timeline.edgeReopens(at: now) {
            let keepPause = pauseIntended
            seeks.endSettle() // the re-open owns the spinner now
            reopenLive(reason: "\(reason): back to the edge of a session older than \(Int(LiveTimeline.edgeRestartAgeLimit / 60)) min")
            pauseIntended = keepPause
            return true
        }
        logger.notice("live restart of \(self.itemId, privacy: .public) at \(target, privacy: .public) ms — \(reason, privacy: .public)")
        liveRestartTargetMs = target
        liveRestartStartedAt = Date()
        // The new media re-selects its defaults: carry the tracks on screen
        // over (as a rebuild does — `applyServerTrackDefaultsIfNeeded`), and
        // invalidate a picker opened on the old media's track objects. The
        // subtitle is the HELD decision (`SubtitleHoldPolicy.keptOrdinal`),
        // as on a wake: libVLC may show its own default-flagged pick, or none
        // while a held track is still on its way.
        if didApplyServerTrackDefaults, !player.audioTracks.isEmpty {
            trackRestore = (audio: pendingAudioOrdinal ?? player.selectedAudioTrack.flatMap { player.audioTracks.firstIndex(of: $0) },
                            subtitle: SubtitleHoldPolicy.keptOrdinal(
                                held: heldSubtitle,
                                engineSelected: player.selectedSubtitleTrack.flatMap { player.subtitleTracks.firstIndex(of: $0) }
                            ))
        }
        didApplyServerTrackDefaults = false
        requestedAudioTrackId = nil // a fresh media: its track ids are its own
        requestedAudioTrackDeadline = nil
        lastEngineRateTarget = nil
        pendingRememberedSubtitleOrdinal = nil
        // A fresh media, on which libVLC re-picks its own default: the hold
        // gets its whole budget back (the decision itself is carried above).
        subtitleCorrections = 0
        mediaToken += 1
        beginOpenLoading()
        cancelOpenWatchdog()
        // Its stop is the old media's: `lastPlayStart` is nil from here to the
        // new `play()` (`PlaybackEndPolicy`).
        player.stop()
        hasValidTime = false
        mediaLengthMs = 0
        let (url, viaProxy) = streamOpenURL(for: info, tryProxy: usingProxy)
        usingProxy = viaProxy
        guard let media = makeMedia(url) else {
            liveRestartTargetMs = nil
            reopenLive(reason: "restart: no media for the stream URL")
            return true
        }
        media.addOption(":start-time=\(Double(target) / 1000)")
        // A seek made while paused shows its picture, then stays paused.
        pauseOnOpen = pauseIntended
        scheduleLiveRestartWatchdog()
        activateSessionThenPlay(media, isLiveRestart: true)
        refreshTimeUISoon()
        return true
    }

    /// A restart that shows no tick in this long re-opens at the live edge
    /// (bench: the slowest within the window took 2.6 s; past the edge 3.8 s).
    private static let liveRestartTimeout: TimeInterval = 10

    private func scheduleLiveRestartWatchdog() {
        liveRestartWatchdog?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isTearingDown, self.liveRestartTargetMs != nil, !self.liveSwapInFlight else { return }
            self.liveRestartTargetMs = nil
            self.abandonLiveRestart("restart never showed a picture")
        }
        liveRestartWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.liveRestartTimeout, execute: work)
    }

    /// The first tick of a channel's media: a fresh session anchors its
    /// timeline (its edge is the wall clock from here), a restart checks it
    /// landed where it was asked. Returns false when it re-opened instead.
    private func noteLiveFirstTick() -> Bool {
        let now = Date()
        guard let timeline = liveTimeline else {
            liveTimeline = LiveTimeline(anchorPositionMs: currentMs, at: now, rewindLimitMs: liveRewindLimitMs)
            logger.notice("live timeline anchored at \(self.currentMs, privacy: .public) ms")
            return true
        }
        guard let target = liveRestartTargetMs else { return true }
        liveRestartTargetMs = nil
        liveRestartWatchdog?.cancel()
        liveRestartWatchdog = nil
        let took = liveRestartStartedAt.map { String(format: "%.2f", now.timeIntervalSince($0)) } ?? "?"
        logger.notice("live restart landed at \(self.currentMs, privacy: .public) ms for \(target, privacy: .public) ms in \(took, privacy: .public) s (edge \(timeline.edgeMs(at: now), privacy: .public) ms)")
        guard LivePlaybackPolicy.restartLanded(targetMs: target, firstTickMs: currentMs) else {
            logger.error("live restart landed \(Int(self.currentMs) - Int(target), privacy: .public) ms away — the session is not the timeline's")
            abandonLiveRestart("restart landed outside the session")
            return false
        }
        // Landed (maybe past the target): the bar follows the engine again.
        seeks.releaseCommittedTarget()
        return true
    }

    /// Once a minute while a channel plays: where the timeline puts the
    /// viewer — what a « EN DIRECT » that flips by itself would show in an
    /// export (the drift between the wall-clock edge and the playhead).
    private func logLiveTimelineMinutely() {
        guard isLive, let timeline = liveTimeline, hasValidTime else { return }
        liveTimelineLogTicks += 1
        guard liveTimelineLogTicks % 60 == 0 else { return }
        let now = Date()
        let position = livePositionMs
        logger.notice("""
            live timeline pos=\(position, privacy: .public) edge=\(timeline.edgeMs(at: now), privacy: .public) \
            offset=\(timeline.offsetMs(position: position, at: now), privacy: .public) \
            follows=\(timeline.followsEdge, privacy: .public) atEdge=\(timeline.isAtLiveEdge(position: position, at: now), privacy: .public) \
            state=\(self.player.state.description, privacy: .public)
            """)
    }
    private var liveTimelineLogTicks = 0

    /// Samples the playhead every `liveSteadySampleSeconds` of steady
    /// playback and lets the timeline re-base on it (`LiveTimeline.followPlayhead`).
    /// Any reposition, pause, restart or seek in flight drops the sample.
    private func followLivePlayhead() {
        guard isLive, liveTimeline != nil, hasValidTime, enginePlaying,
              liveRestartTargetMs == nil, !seeks.isSettling else {
            liveSteadySample = nil
            return
        }
        let now = Date()
        let position = currentMs
        guard let sample = liveSteadySample else {
            liveSteadySample = (position, now)
            return
        }
        let elapsed = now.timeIntervalSince(sample.date)
        guard elapsed >= Self.liveSteadySampleSeconds else { return }
        liveSteadySample = (position, now)
        let before = liveTimeline?.offsetMs(position: position, at: now) ?? 0
        if liveTimeline?.followPlayhead(position: position, advancedMs: position - sample.position,
                                        over: elapsed, at: now) == true {
            logger.notice("live edge re-based on the playhead: offset \(before, privacy: .public) → \(LiveTimeline.rebasedOffsetMs, privacy: .public) ms")
        }
    }
    private var liveSteadySample: (position: Int32, date: Date)?
    private static let liveSteadySampleSeconds: TimeInterval = 10

    /// A fresh session (open, zap, re-open): no timeline until its first
    /// tick, no restart on its way.
    private func resetLiveTimeline() {
        liveTimeline = nil
        liveSteadySample = nil
        liveRestartTargetMs = nil
        liveRestartWatchdog?.cancel()
        liveRestartWatchdog = nil
    }

    /// A restart that failed: the channel re-opens at the live edge — or,
    /// paused, releases its stream and stays paused (a paused channel never
    /// starts by itself; the next play re-opens).
    private func abandonLiveRestart(_ why: String) {
        if pauseIntended {
            releasePausedLiveChannel(why)
        } else {
            reopenLive(reason: why)
        }
    }

    /// « Direct »: back to the live edge, inside the same session (the
    /// window is kept) — from a pause too, unless the session may be gone.
    @objc private func liveReturnTapped() {
        // Nothing is touched when nothing can happen (a swap or the alert
        // owns the screen): the pause and its icon stay as they are.
        guard isLive, !isTearingDown, !liveSwapInFlight, errorAlert == nil else { return }
        seeks.cancelPending()
        let sessionGone = liveReleasedWhilePaused || livePausedAt.map { pausedAt in
            LivePlaybackPolicy.resumeAction(pausedFor: Date().timeIntervalSince(pausedAt),
                                            longestSilence: livePauseLongestSilence(now: Date())) == .reopenAtLiveEdge
        } ?? false
        guard sessionGone || liveTimeline != nil else { return }
        livePausedAt = nil
        liveReleasedWhilePaused = false
        pauseIntended = false
        #if os(iOS)
        setPlayPauseIcon(playing: true)
        #endif
        if sessionGone {
            reopenLive(reason: "back to live after a pause the session may not have kept")
        } else {
            restartLive(atMs: .max, reason: "back to live")
        }
        scheduleHideControls()
    }

    /// Shows/hides the centered loading spinner. Driven from playback start, the
    /// retry path, engine state changes (opening/buffering → on; playing/paused →
    /// off), and the post-seek settle window (`SeekMachine.showSpinner`); also
    /// force-cleared once real frames flow.
    private func setLoading(_ loading: Bool) {
        updateOpeningLoader(loading: loading)
        // `clearLoadingIfOpen` rides the ~4×/s engine tick for the whole film, so
        // without this guard `stopAnimating()` is re-sent thousands of times to an
        // indicator that is already stopped and hidden.
        guard loading != loadingIndicator.isAnimating else { return }
        // Diagnostics (only real transitions reach here): `.info`, kept out of
        // the persisted log but still in this launch's diagnostics export.
        logger.info("spinner \(loading ? "ON" : "OFF", privacy: .public)")
        if loading { loadingIndicator.startAnimating() }
        else { loadingIndicator.stopAnimating() }
    }

    /// Arms the spinner for a **fresh open** and un-confirms the media.
    ///
    /// Distinct from a bare `setLoading(true)`, which mid-playback rebuffering
    /// also does: only an open (initial play, error retry, wake re-resolve,
    /// episode nav) invalidates "we know a demuxer exists".
    private func beginOpenLoading() {
        mediaConfirmedOpen = false
        playbackGaveUp = false
        openFirstTickMs = nil
        mediaSwapAwaitingPlay = false
        lateSubtitlesAdded = 0
        pauseOnOpen = false
        sleepPausePending = false
        endHeldBySleepTimer = false
        endedAtMs = nil
        // Until this open reaches its `play()`, any `.stopped` is the media it
        // replaces winding down — including the trailing stop of an attempt
        // whose failure is already being retried. See `PlaybackEndPolicy`.
        lastPlayStart = nil
        // Fresh open ⇒ libVLC re-selects every module; drop facts learned from
        // the previous media so the stats HUD can't show a stale decode chain.
        VLCEngineFacts.shared.reset()
        // Same reasoning for the stall detector's sampling window: its last
        // picture count belongs to a stream that no longer exists. Its recovery
        // BUDGET is deliberately not restored here — this method is on the
        // recovery's own path, see `PictureStallPolicy.resetWindow`.
        pictureStall.resetWindow()
        feedStall.resetWindow()
        cancelFeedReanchorWatchdog()
        // A new media's first position must always repaint, even if it lands on
        // the same whole second as the outgoing one's last painted position.
        lastPaintedPosition = nil
        // NOTE: deliberately does NOT drop `pendingChapterThumbnails`. Two of
        // this method's four callers (the error retry and the wake re-resolve)
        // reopen the SAME item and never call `fetchChapters()` again, so the
        // parked queue is the only thing that will ever load those thumbnails —
        // and its chip indices stay valid because the strip isn't rebuilt.
        // `fetchChapters()` owns that clear, next to its chip teardown.
        setLoading(true)
    }

    /// Hides the spinner only once the media is CONFIRMED open.
    ///
    /// **RULE — every "frames are flowing" path clears the spinner through this,
    /// never through a bare `setLoading(false)`.** libVLC emits `.playing` as
    /// soon as the input starts, *before* a demuxer is built, so a stream that
    /// never opens still produces one — and clearing on it turned a dead open
    /// into a black screen that reads as playing (HUD showing pause, 0:00/0:00,
    /// no spinner, no error) until the watchdog eventually fired. The only two
    /// signals that prove a demuxer exists are a real `lengthChanged > 0` and a
    /// moving playhead, and both go through `noteMediaOpened()`.
    ///
    /// Teardown and the error dialog still call `setLoading(false)` directly:
    /// they own the screen and must clear it whether or not anything opened.
    ///
    /// Nor while a resume seek is still to be sent: a rebuild on a slow link
    /// showed the frame at 0:00 without a spinner for ≈ 4.5 s before the seek
    /// left (recette 2026-10-08, B2-OBS-2). The seek fires on the first time
    /// update with a known length, so this assumes a source with a resume point
    /// has a length — true of every file the server can resume; a live stream
    /// has no resume point (`startTime == nil`).
    private func clearLoadingIfOpen() {
        guard mediaConfirmedOpen, !startSeekPending else { return }
        setLoading(false)
    }

    /// What the diagnostics export reports as the last open: engine, the
    /// server's play method, the source container and whether the loopback
    /// proxy carries the stream — the two questions a remote stall report
    /// raises first, and neither was visible in a TestFlight log.
    private func recordPlaybackDiagnostics() {
        PlaybackDiagnostics.record(
            engine: "vlc", playMethod: info.playMethod, container: info.sourceContainer,
            route: usingProxy ? .proxy : .direct
        )
    }

    /// Builds the SwiftVLC `Media` for a streamed URL with `network-caching`
    /// (as the libVLC 3 engine did).
    private func makeMedia(_ url: URL) -> Media? {
        guard let media = try? Media(url: url) else { return nil }
        // Every fresh open funnels through here with `info` and `usingProxy`
        // already describing it — the one place the export's `last_playback`
        // line can be kept true (the error retry below records its own).
        recordPlaybackDiagnostics()
        // 8 s read-ahead (3 s → 5 s → 8 s): a deeper cushion rides out a
        // transient origin drop and, crucially, gives a reconnect time to
        // re-establish the upstream BEFORE the buffer drains — so the drop
        // stays invisible. Raised to 8 s on 2026-09-21 after two freezes on a
        // reverse-proxied server (« Just Play Dead », see `FeedStallPolicy`):
        // the buffer is what buys the feed watchdog the room to re-anchor
        // while the picture is still running. Costs proportionally more
        // initial buffering; matches the retry path's network-caching.
        media.addOption(":network-caching=8000")
        // A fresh open of a channel starts at its session's first segment,
        // or libVLC skips the margin the 4-segment start was waited for
        // (`LivePlaybackPolicy.freshOpenStartSeconds`). A restart has set
        // `liveRestartTargetMs` before it gets here and adds its own.
        if let start = LivePlaybackPolicy.freshOpenStartSeconds(isLive: isLive, isRestart: liveRestartTargetMs != nil) {
            media.addOption(":start-time=\(start)")
        }
        attachExternalSubtitles(to: media)
        return media
    }

    /// Consume SwiftVLC's event stream. One Task per presenter lifetime;
    /// rebinding media (episode nav / retry) keeps the same stream.
    private func startEventLoop() {
        guard eventsTask == nil else { return }
        // `self` is re-acquired per event, never held across the `await` of the
        // loop (audit 2026-09-22, P12): bound once before it, as it used to be,
        // the task kept the whole controller — engine, 1 s timer, HUD — alive
        // for as long as the stream stayed open, i.e. for ever if a dismissal
        // path ever skipped `teardown`.
        // Unbounded, and only what is read below: the default stream keeps the
        // newest 64, and while the main thread is busy opening a film the
        // ticks pushed out the one `.playing`, `.lengthChanged` or `.stopped`.
        let events = player.events(policy: .unbounded) { event in
            switch event {
            case .lengthChanged, .timeChanged, .stateChanged, .tracksChanged, .encounteredError: true
            default: false
            }
        }
        eventsTask = Task { @MainActor [weak self, events] in
            for await event in events {
                guard let self else { return }
                switch event {
                case .lengthChanged(let d):
                    let c = d.components
                    self.mediaLengthMs = Int32(clamping: Int(c.seconds) * 1000
                        + Int(c.attoseconds / 1_000_000_000_000_000))
                    if self.mediaLengthMs > 0 { self.noteMediaOpened() }
                    #if os(tvOS)
                    // Chapter marks need BOTH the boundaries and the runtime.
                    // Either can land first — the chapter fetch races the
                    // engine's open — so both writers push.
                    self.refreshChapterMarks()
                    #endif
                case .timeChanged:
                    self.onEngineTimeChanged()
                case .stateChanged(let state):
                    self.onEngineStateChanged(state)
                case .tracksChanged:
                    self.applyServerTrackDefaultsIfNeeded()
                    self.applyPendingAudioIfListed()
                    // Every selection path ends here — cascade default,
                    // remembered pick, wake / rebuild restore, retry, next
                    // episode, « Reprendre plus loin ». At open the rate is
                    // normally in place before any block is played (simulator
                    // harness, report §16.3); a nil or stale first selection is
                    // corrected by the next event or the 1 s tick.
                    self.applyEngineRate(reason: "pistes")
                    self.applyPendingRememberedSubtitleIfListed()
                    self.scheduleSubtitleHold()
                    #if os(iOS)
                    self.updateMirror()   // the aspect is known now
                    // The deck's subtitle / audio blocks: SwiftVLC's
                    // `selectedSubtitleTrack` only moves on this event, so the
                    // refresh made right after a selection read the OLD track,
                    // 4–13 s on screen and to VoiceOver (recette 2026-10-08, M4-02).
                    self.refreshTabletopValues()
                    #endif
                case .encounteredError:
                    self.handleEngineFailure("encountered-error")
                default:
                    break
                }
            }
        }
    }

    // MARK: - Reporter

    private func setupReporter() {
        // System-button targets (play/pause + prev/next on tvOS Siri Remote,
        // Lock Screen / CarPlay on iOS) attach for *every* session — play/pause
        // is the dedicated remote button (prev/next are suppressed when the
        // episode-nav graph is absent via nil EpisodeRefs + hasNavigator).
        remoteCommands.attach(
            previous: previousEpisode,
            next: nextEpisode,
            hasNavigator: episodeNavigator != nil
        )
        // Title / artwork / S×E× on the Lock Screen widget (a channel: a live
        // stream, the programme on the artist line once it is read).
        nowPlaying.attach(itemId: itemId, title: titleText, durationSeconds: nil, isLive: isLive)
        reporter = PlaybackReporter(
            apiClient: apiClient,
            context: { [weak self] in
                guard let self else { return nil }
                // Live read, not a bound snapshot: the same reporter instance
                // survives episode swaps / wake re-resolves, and each report
                // must carry the CURRENT session's playSessionId.
                return PlaybackReporter.Context(itemId: self.itemId, info: self.info)
            },
            timeSource: { [weak self] in
                guard let self else { return (0, true) }
                return (Double(self.currentMs) / 1000.0, !self.enginePlaying)
            },
            pendingResume: { [weak self] in self?.pendingResumeSecondsForReport }
        )
    }

    private func startProgressTimer() {
        progressTimer?.invalidate()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.onSecondTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        progressTimer = t
    }

    /// Single 1 s heartbeat: progress reporting + skip-segment check + sleep countdown.
    private func onSecondTick() {
        reporter?.onTick()
        // SwiftVLC refreshes `selectedAudioTrack` on its own task; a reading
        // made on `.tracksChanged` can be one event stale. The tick settles it
        // within a second (a no-op when the engine already runs at the target).
        applyEngineRate(reason: "tic")
        let now = Double(currentMs) / 1000.0
        let dur: Double? = lengthMs > 0 ? Double(lengthMs) / 1000 : nil
        nowPlaying.update(elapsed: now, duration: dur, rate: enginePlaying ? 1.0 : 0.0)
        updateSkipButton(currentTime: now)
        // Second chance to close a settling seek: if VLC went quiet on time
        // updates the heartbeat's own sampling still sees the playhead move.
        if seeks.isSettling, !seeks.sampleSettle() { clearLoadingIfOpen() }
        // ...and a second chance to REPAINT, for exactly the same reason.
        // `refreshTimeUI()` was reachable only from `onEngineTimeChanged`, so
        // while libVLC was silent during a seek settle the two labels stayed
        // wherever their two different authors had left them (`scrubberChanged`
        // wrote `timeLabel` alone until 2027-01-01) — giving an
        // impossible pair (measured 2/2 on 2026-08-24: `1:53:14 / -1:21:30` on
        // a 2 h 06 film, i.e. a 3 h 14 total, at the precise moment the user is
        // asking themselves why the picture is frozen). The pending-target
        // branch (`SeekMachine.displayPosition`) already paints the target into BOTH labels. Costs nothing in
        // the steady state: `refreshTimeUI` returns at once while scrubbing, and
        // `paintPosition`'s two gates (HUD hidden, unchanged whole second)
        // swallow the rest.
        refreshTimeUI()
        // A paused channel's heartbeat: the longest gap between two is how
        // long the app was silent (suspended) during the pause.
        if isLive, let pausedAt = livePausedAt {
            let now = Date()
            livePauseSilence = livePauseLongestSilence(now: now)
            livePauseLastBeat = now
            // Past the hold limit the session is released, which frees the
            // tuner the pause held — the next play re-opens at the live edge.
            // The release itself waits for the engine to settle before the
            // server hears of it (`releasePausedLiveChannel`), the wake tick
            // included. Only while the engine IS paused: a play from the PiP
            // window bypasses `enginePlay` and leaves the stamp behind.
            if !liveReleasedWhilePaused, !liveSwapInFlight, errorAlert == nil, livePausedForReal,
               now.timeIntervalSince(pausedAt) >= livePauseHoldLimit {
                releasePausedLiveChannel("paused past the hold limit")
            }
        }
        if isLive { tickLiveProgramme() }
        followLivePlayhead()
        logLiveTimelineMinutely()
        renewLiveRenegotiationIfHealthy()
        holdSubtitleDecision()
        checkFeedStall()
        checkPictureStall()
        logVerboseFeedSample()
        #if os(iOS)
        // The film bar's thumbnail, retaken every 10 s while the deck shows:
        // the one taken on entry predates the first picture (black), and a
        // locked deck never re-shows to retake it (~4 ms per take).
        tabletopThumbnailTicks += 1
        if layoutMode == .tabletop, TabletopHalo.subtitleView(in: videoView) != nil { updateMirror() }
        if layoutMode == .tabletop, controlsVisible, tabletopThumbnailTicks % 10 == 0 { refreshTabletopThumbnail() }
        #endif
        if statsVisible { refreshStats() }
        if sleepActive {
            sleepRemaining -= 1
            if SleepTimerPolicy.fires(remaining: sleepRemaining, isOpening: isOpeningForSleepTimer) { fireSleepTimer() }
        }
    }

    /// A live channel re-opened after a failure gets its one re-negotiation
    /// back once the new stream has really played 30 s: a cut an hour later
    /// is a new failure, not the same one coming back.
    private func renewLiveRenegotiationIfHealthy() {
        guard isLive, liveDidRenegotiate, mediaConfirmedOpen, enginePlaying else { return }
        liveHealthySeconds += 1
        guard liveHealthySeconds >= Self.liveRenegotiationRenewSeconds else { return }
        liveDidRenegotiate = false
        liveHealthySeconds = 0
    }

    /// A seek the user asked for was never honoured: the settle window reached
    /// its 30 s backstop without the playhead moving (`SeekMachine.onStranded`).
    ///
    /// Before this, the backstop only turned the spinner off — over a frozen
    /// picture under a HUD still reading "playing" (measured 2026-08-21, the
    /// right-edge scrub libVLC refused). When the engine stayed `.playing`,
    /// `PictureStallPolicy` rebuilt ~8 s later; when it stayed `.opening` /
    /// `.buffering`, nothing ever did, both watchdogs requiring `.playing`.
    /// The cure is the one the stall net already uses — a fresh negotiation
    /// resumed at the target — and it spends the SAME budget, so the two nets
    /// together rebuild at most `PictureStallPolicy.recoveryBudget` times.
    ///
    /// Out of scope on purpose: a group (its echo is not `byUser`, and a solo
    /// rebuild would desynchronise it); an engine in any other state — paused
    /// lands at once, stopped / error belong to `PlaybackEndPolicy` and
    /// `handlePlaybackError`; and the open phase, which the open watchdog owns.
    ///
    /// Returns whether the rebuild started — the spinner then stays up through
    /// the negotiation, which is asynchronous and runs on the old, frozen
    /// picture until the fresh stream opens.
    private func handleStrandedSeek(targetMs: Int32) -> Bool {
        guard !isTearingDown, mediaConfirmedOpen, !syncPlay.isInGroup else { return false }
        switch player.state {
        case .playing, .opening, .buffering: break
        default: return false
        }
        guard pictureStall.recoveriesLeft > 0 else {
            logger.error("seek-stranded no recovery left target=\(targetMs, privacy: .public)")
            DiagnosticsUploader.send(reason: "seek-stranded-exhausted", engine: "vlc")
            giveUpAfterSpentRecovery("seek-stranded")
            return false
        }
        logger.notice("""
            seek-stranded recover target=\(targetMs, privacy: .public) \
            state=\(self.player.state.description, privacy: .public) \
            modules=\(VLCEngineFacts.shared.summary ?? "?", privacy: .public)
            """)
        // Sent BEFORE the rebuild, which resets what the document describes.
        DiagnosticsUploader.send(reason: "seek-stranded", engine: "vlc")
        return rebuildSpendingRecovery(from: targetMs)
    }

    /// The rebuild of the nets that do not sample the picture — the stranded
    /// seek and the feed escalation — on the picture net's budget (see
    /// `PictureStallPolicy.spendRecovery`: one budget, or a stream that breaks
    /// the same way every time rebuilds four times instead of two; recette
    /// 2026-10-08, M6-10). Spent only once the rebuild is actually under way:
    /// `false` means no budget is left, a re-resolve is already running (it owns
    /// the recovery) or the player is closing — neither used anything. A failed
    /// negotiation surfaces (retry, then the alert): the media is neither
    /// stopped nor re-opening, so the open watchdog, whose guard reads the OLD
    /// media's time and length, would leave the spinner turning for ever (M6-07).
    private func rebuildSpendingRecovery(from ms: Int32) -> Bool {
        guard pictureStall.recoveriesLeft > 0 else { return false }
        guard reResolveAndResume(from: ms, surfacingFailure: true) else { return false }
        _ = pictureStall.spendRecovery()
        return true
    }

    /// A net wanted a rebuild and the shared budget is spent: « Lecture
    /// impossible », once, instead of a frozen picture under a HUD that says
    /// « playing » (audit 2026-11-13, PL-01). Only for THAT refusal — a rebuild
    /// already negotiating owns the recovery, a closing player needs nothing.
    /// The engine is paused first: a wedged decoder keeps its clock and its
    /// sound running, and its ticks would otherwise go on behind the alert
    /// (progress reports climbing, audio playing). `recoveryExhausted` makes
    /// the retry policy give up without spending a retry the next open would
    /// re-arm; the error path then releases the server session and uploads its
    /// `playback-failed` document.
    private func giveUpAfterSpentRecovery(_ net: String) {
        guard !isTearingDown, !reResolve.isNegotiating, !liveSwapInFlight, pictureStall.recoveriesLeft == 0 else { return }
        #if os(iOS)
        // In the background (locked screen with audio, PiP) the picture counter
        // proves nothing and an alert is unreachable: never pause the sound
        // there — the pre-PL-01 behaviour (log + document) stands.
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        logger.error("\(net, privacy: .public) recovery budget spent — surfacing the failure")
        stampLivePause()
        player.pause()
        handlePlaybackError(recoveryExhausted: true)
    }

    /// The one guard that watches the PICTURE instead of the clock, the engine
    /// state or an error — the state and the errors say nothing when the video
    /// decoder wedges or the pipeline stalls, and the clock may or may not move.
    /// See `PictureStallPolicy` for the two measured signatures it recognises.
    private func checkPictureStall() {
        switch pictureStall.sample(
            displayedPictures: player.statistics?.displayedPictures,
            positionMs: currentMs,
            isPlaying: enginePlaying,
            hasVideoTrack: !player.videoTracks.isEmpty,
            // A rebuild negotiating runs on the old, frozen picture: judging it
            // spent the budget on refused recoveries (M6-10).
            seekSettling: seeks.isSettling || reResolve.isNegotiating,
            mediaConfirmedOpen: mediaConfirmedOpen
        ) {
        case .healthy, .stalling:
            break
        case .exhausted:
            // Once per run of frozen samples, at the threshold: the budget is
            // spent, so the app gives up rather than leave the frozen picture
            // on screen with nothing said (PL-01).
            let clockMoved = pictureStall.stallClockMoved
            logger.notice("""
                picture-stall no recovery left pos=\(Int(self.currentMs / 1000), privacy: .public)s \
                clockMoved=\(clockMoved, privacy: .public) \
                modules=\(VLCEngineFacts.shared.summary ?? "?", privacy: .public)
                """)
            // The case worth a document above all others: the picture is frozen
            // and the app has nothing left to try.
            DiagnosticsUploader.send(
                reason: clockMoved ? "picture-stall-exhausted" : "playback-freeze-exhausted",
                engine: "vlc"
            )
            giveUpAfterSpentRecovery("picture-stall")
        case .recover:
            // Everything worth knowing about WHY, in one line: the picture
            // counters, the demuxer's own complaints, and the module chain
            // libVLC selected. This is a net, not a cure — a recurrence has to
            // be diagnosable from a log rather than reproduced on demand.
            let stats = player.statistics
            let clockMoved = pictureStall.stallClockMoved
            logger.notice("""
                picture-stall recover pos=\(Int(self.currentMs / 1000), privacy: .public)s \
                clockMoved=\(clockMoved, privacy: .public) \
                displayed=\(stats?.displayedPictures ?? 0, privacy: .public) \
                lost=\(stats?.lostPictures ?? 0, privacy: .public) \
                late=\(stats?.latePictures ?? 0, privacy: .public) \
                corrupt=\(stats?.demuxCorrupted ?? 0, privacy: .public) \
                discont=\(stats?.demuxDiscontinuity ?? 0, privacy: .public) \
                modules=\(VLCEngineFacts.shared.summary ?? "?", privacy: .public)
                """)
            // On tvOS this line would otherwise be written where nobody can
            // read it. Sent BEFORE the rebuild, because the rebuild is what
            // resets the counters this document is about — and fire-and-forget,
            // so it can never delay the recovery it describes. The reason names
            // the shape: a wedged decoder (clock moving) or a whole pipeline
            // stalled (clock frozen, sound gone too).
            DiagnosticsUploader.send(reason: clockMoved ? "picture-stall" : "playback-freeze", engine: "vlc")
            // The picture is proven still: say so while the server answers.
            setLoading(true)
            // Surfacing: a refused negotiation otherwise left a frozen picture
            // under an endless spinner, with no alert (M6-07).
            _ = reResolveAndResume(from: rebuildPositionMs, surfacingFailure: true)
        }
    }

    /// Debug / TestFlight builds only (`VerboseDiagnostics`): one
    /// `CINEMAX-FEED` line every `feedSampleSeconds` — position, engine state,
    /// route, bytes read since the previous line, pictures. A stall document
    /// shows the moment of the fault; this shows whether the feed was already
    /// thinning before it, and whether the relay actually fed after it.
    /// Rides the existing heartbeat, never a timer of its own.
    private func logVerboseFeedSample() {
        guard VerboseDiagnostics.isEnabled else { return }
        verboseFeedTicks += 1
        guard verboseFeedTicks % VerboseDiagnostics.feedSampleSeconds == 0 else { return }
        let stats = player.statistics
        let line = VerboseDiagnostics.FeedSample(
            positionSeconds: Int(currentMs / 1000),
            state: player.state.description,
            route: isAdaptiveStream ? "hls" : (usingProxy ? "relay" : "direct"),
            readBytes: stats?.readBytes,
            previousReadBytes: verboseFeedLastReadBytes,
            inputBitrate: stats.map { Double($0.inputBitrate) },
            displayedPictures: stats?.displayedPictures,
            lostPictures: stats?.lostPictures
        ).line
        verboseFeedLastReadBytes = stats?.readBytes
        logger.notice("\(line, privacy: .public)")
    }

    /// The guard that watches the INPUT instead of the picture — the origin
    /// cancelling a direct stream kills the feed ~20 s before the buffer runs
    /// dry and anything shows on screen. See `FeedStallPolicy`.
    private func checkFeedStall() {
        let readBytes = player.statistics?.readBytes
        feedStall.noteInputEnd(reports: VLCEngineFacts.shared.inputEndReports, readBytes: readBytes)
        switch feedStall.sample(
            readBytes: readBytes,
            sourceSizeBytes: info.sourceSizeBytes,
            isPlaying: enginePlaying,
            feed: isAdaptiveStream ? .adaptive : (usingProxy ? .relay : .direct),
            // A rebuild negotiating runs on the old engine, whose feed is the
            // one that died: judging it fired a second cure into the first
            // (2026-10-21, a re-anchor 6 s into the negotiation, then « escalation
            // refused »). Same gate as `checkPictureStall`.
            seekSettling: seeks.isSettling || reResolve.isNegotiating,
            mediaConfirmedOpen: mediaConfirmedOpen
        ) {
        case .healthy:
            break
        case .failoverToRelay:
            failOverToRelayAfterFeedStall()
        case .stalling(let seconds):
            // Once per episode of silence, at the threshold — past it the
            // budget is spent and the counter climbs for the rest of the film.
            guard seconds == FeedStallPolicy.stallSeconds else { return }
            logger.notice("""
                feed-stall no re-anchor left pos=\(Int(self.currentMs / 1000), privacy: .public)s \
                read=\(self.player.statistics?.readBytes ?? 0, privacy: .public) \
                modules=\(VLCEngineFacts.shared.summary ?? "?", privacy: .public)
                """)
        case .reanchor:
            reanchorAfterFeedStall()
        }
    }

    /// The DIRECT route's cure for a cut feed: rebuild through the loopback
    /// relay at once, and keep the relay for the rest of the session.
    ///
    /// A re-anchor seek was measured to bring back nothing on a direct cut
    /// (Apple TV behind Cloudflare, 2026-10-08 and 2026-10-21: `read=` frozen
    /// across both seeks, ~16 s lost before the rebuild, which then re-opened
    /// direct onto the same edge — see `FeedStallPolicy`). The relay owns the
    /// one reconnect that works mid-stream (`CinemaxStreamProxy.UpstreamHandler`),
    /// so after this the next cut is invisible. Pinning the session first is
    /// what routes the rebuild: `reResolveAndResume` opens through the relay
    /// when `shouldRouteThroughProxy`, which reads that pin. The give-up branch
    /// still releases it if the relay fails too (`noteProxiedPlaybackFailed`).
    private func failOverToRelayAfterFeedStall() {
        let stats = player.statistics
        logger.notice("""
            feed-stall direct → relay pos=\(Int(self.currentMs / 1000), privacy: .public)s \
            read=\(stats?.readBytes ?? 0, privacy: .public) \
            inputBitrate=\(stats?.inputBitrate ?? 0, format: .fixed(precision: 1), privacy: .public) \
            displayed=\(stats?.displayedPictures ?? 0, privacy: .public) \
            modules=\(VLCEngineFacts.shared.summary ?? "?", privacy: .public)
            """)
        // Before the rebuild, which resets the counters the document describes.
        DiagnosticsUploader.send(reason: "feed-stall-relay", engine: "vlc")
        StreamTransportPolicy.shared.noteDirectPlaybackFailed()
        if !rebuildSpendingRecovery(from: rebuildPositionMs) {
            logger.error("feed-stall relay failover refused (no recovery left, or a rebuild is running)")
            giveUpAfterSpentRecovery("feed-stall-relay")
        }
    }

    /// The RELAY route's cure: forces libVLC to open a FRESH loopback
    /// connection — hence a fresh upstream request — at the position on screen.
    ///
    /// A seek re-opens the input without rebuilding the player, and runs while
    /// the picture is still playing out of the buffer. It is the wrong cure for
    /// a wedged decoder (`PictureStallPolicy` owns that) and was measured to be
    /// the wrong one for a DIRECT cut, which fails over instead (above). One
    /// second back rather than the exact position: a seek to where the
    /// playhead already is can be answered as a no-op, and a second of replay
    /// is imperceptible.
    private func reanchorAfterFeedStall() {
        let stats = player.statistics
        logger.notice("""
            feed-stall re-anchor pos=\(Int(self.currentMs / 1000), privacy: .public)s \
            read=\(stats?.readBytes ?? 0, privacy: .public) \
            inputBitrate=\(stats?.inputBitrate ?? 0, format: .fixed(precision: 1), privacy: .public) \
            displayed=\(stats?.displayedPictures ?? 0, privacy: .public) \
            discont=\(stats?.demuxDiscontinuity ?? 0, privacy: .public) \
            proxy=\(self.usingProxy, privacy: .public) \
            modules=\(VLCEngineFacts.shared.summary ?? "?", privacy: .public)
            """)
        // Sent before the seek, like every other fault document here: on tvOS
        // this line is otherwise written where nobody can read it, and the
        // re-anchor is what resets the counters it describes.
        DiagnosticsUploader.send(reason: "feed-stall", engine: "vlc")
        // From the held position, not the clock: on a rebuilt media whose
        // resume seek has not left, the clock reads 0, and that 0 — now the
        // settling target — was what the escalation's rebuild then took.
        seeks.engineSeek(max(0, rebuildPositionMs - 1000))
        scheduleFeedReanchorWatchdog(readBytesAtReanchor: stats?.readBytes)
    }

    /// Escalates to the full rebuild when a re-anchor did not bring the feed
    /// back. Needed because the re-anchor opens a seek-settle window, and both
    /// watchdogs stand down behind one — on a genuinely dead link that window
    /// would otherwise hold for its own 30 s backstop with nothing watching.
    ///
    /// The baseline is captured by the closure, never stored on the
    /// controller: a stored copy was cleared by the very cancel below, before
    /// the work item existed, so the escalation never fired (Apple TV,
    /// 2026-10-08 — two re-anchors held to the 30 s backstop, ~80 s of spinner).
    private func scheduleFeedReanchorWatchdog(readBytesAtReanchor before: UInt64?) {
        cancelFeedReanchorWatchdog()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isTearingDown else { return }
            self.feedReanchorWatchdog = nil
            let now = self.player.statistics?.readBytes
            guard let before, let now, now <= before else { return }
            logger.error("""
                feed-stall re-anchor did not restore the feed \
                (read=\(now, privacy: .public)) — rebuilding
                """)
            if !self.rebuildSpendingRecovery(from: self.rebuildPositionMs) {
                logger.error("feed-stall escalation refused (no recovery left, or a rebuild is running)")
                self.giveUpAfterSpentRecovery("feed-stall-escalation")
            }
        }
        feedReanchorWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.feedReanchorGrace, execute: work)
    }

    private func cancelFeedReanchorWatchdog() {
        feedReanchorWatchdog?.cancel()
        feedReanchorWatchdog = nil
    }

    /// How long a re-anchor is given to bring bytes back before the player is
    /// rebuilt. Longer than a healthy re-open (a fresh connection delivers its
    /// first bytes in well under a second) and shorter than the buffer the
    /// re-anchor is racing.
    private static let feedReanchorGrace: TimeInterval = 8

    // MARK: - Skip intro / outro (P3)

    private func setupSkipButton() {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = UIColor.black.withAlphaComponent(0.55)
        config.baseForegroundColor = .white
        config.image = UIImage(systemName: "forward.fill")
        config.imagePadding = 8
        skipButton.configuration = config
        skipButton.translatesAutoresizingMaskIntoConstraints = false
        setSkipButtonVisible(false, change: .setup)
        skipButton.addTarget(self, action: #selector(skipSegmentTapped), for: .primaryActionTriggered)
        #if os(iOS)
        view.addSubview(skipButton)
        #else
        view.insertSubview(skipButton, belowSubview: scrubPreview)
        #endif
        let skipBottom = skipButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -64)
        let skipTrailing = skipButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -32)
        // Under a label's compression resistance (`.defaultHigh`): the button
        // makes way for the time and the stats, it never squeezes their text.
        for preferred in [skipBottom, skipTrailing] { preferred.priority = .defaultHigh - 1 }
        NSLayoutConstraint.activate([
            skipTrailing,
            skipBottom,
            // Table mode: stays on the upper screen. Elsewhere the video area
            // reaches the bottom of the view, so this ceiling never bites.
            skipButton.bottomAnchor.constraint(lessThanOrEqualTo: videoArea.bottomAnchor, constant: -24)
        ])
        #if os(iOS)
        clearSkipButton(over: 0)
        #else
        placeCornerPrompts(over: 0)
        #endif
    }

    /// The next-up card (and, on Apple TV, the skip button) stands above the
    /// controls while the HUD is up, and back in the corner with it: there it
    /// covered the times and the buttons. Tied to the HUD's own views, so an
    /// expanding chapter row takes it along. In table mode the controls are on
    /// the lower screen: the card keeps its corner of the upper one.
    private func placeCornerPrompts(over duration: TimeInterval) {
        #if os(tvOS)
        let lifted = CornerPromptPolicy.raisesCard(controlsUp: controlsVisible, tableMode: false)
        let lifts = [skipLift] + nextUpCardLift
        let onScreen = !skipButton.isHidden || nextUpCard?.isHidden == false
        #else
        let lifted = CornerPromptPolicy.raisesCard(controlsUp: controlsVisible, tableMode: layoutMode == .tabletop)
        let lifts = nextUpCardLift
        let onScreen = nextUpCard?.isHidden == false
        #endif
        guard lifts.contains(where: { $0.isActive != lifted }) else { return }
        let slides = CornerPromptPolicy.slides(
            hudFades: duration > 0, promptOnScreen: onScreen, motionEnabled: MotionEffects.isEnabledNow)
        if slides { view.layoutIfNeeded() }
        lifts.forEach { $0.isActive = lifted }
        if slides {
            UIView.animate(withDuration: duration) { self.view.layoutIfNeeded() }
        } else if onScreen {
            UIView.performWithoutAnimation { view.layoutIfNeeded() }
        }
    }

    /// Where the next-up card stands over the HUD. iPhone / iPad: above the
    /// chapters, clear of the top row, clear of the transport buttons, whole on
    /// screen — short of height, it gives them up in that order: the buttons
    /// are what a finger reaches for at that moment. All under a label's
    /// compression resistance, so nothing is squeezed.
    private func makeNextUpCardLift(_ card: UIView) -> [NSLayoutConstraint] {
        #if os(tvOS)
        [card.bottomAnchor.constraint(equalTo: durationLabel.topAnchor, constant: -Self.cornerPromptGap)]
        #else
        let onScreen = card.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 8)
        let clearOfTop = card.topAnchor.constraint(greaterThanOrEqualTo: closeButton.bottomAnchor, constant: 8)
        let clearOfButtons = card.bottomAnchor.constraint(lessThanOrEqualTo: transportRow.topAnchor, constant: -8)
        let aboveChapters = card.bottomAnchor.constraint(equalTo: chapterScroll.topAnchor, constant: -4)
        onScreen.priority = .defaultHigh - 1
        clearOfButtons.priority = .defaultHigh - 2
        clearOfTop.priority = .defaultHigh - 3
        aboveChapters.priority = .defaultHigh - 4
        return [onScreen, clearOfButtons, clearOfTop, aboveChapters]
        #endif
    }

    #if os(iOS)
    /// Keeps « Passer » off what shares its corner. HUD up: it slides left of
    /// the remaining time, on the same row, with the HUD's own fade — the only
    /// free place of an iPhone HUD (the transport row right above spans the
    /// portrait width, and reaches the button's column in landscape), and a
    /// short enough slide to stay under a finger about to press. Table mode:
    /// above the stats panel, which spans the bottom of the upper screen.
    private func clearSkipButton(over duration: TimeInterval) {
        let time = layoutMode == .regular && controlsVisible
        let stats = layoutMode == .tabletop && statsVisible
        guard time != skipClearOfTime.isActive || stats != skipClearOfStats.isActive else { return }
        let animated = duration > 0 && !skipButton.isHidden && MotionEffects.isEnabledNow
        if animated { view.layoutIfNeeded() }
        skipClearOfTime.isActive = time
        skipClearOfStats.isActive = stats
        if animated { UIView.animate(withDuration: duration) { self.view.layoutIfNeeded() } }
    }
    #endif

    private func fetchSegments() {
        segmentFetchTask?.cancel()
        segments = []
        activeSegmentType = nil
        autoSkippedSegmentKeys = []
        autoSkip = AutoSkipPreferences.current()
        setSkipButtonVisible(false, change: .itemReset)
        // A channel has no intro or credits to skip.
        guard !isLive else { return }
        let client = apiClient
        let id = itemId
        segmentFetchTask = Task { [weak self] in
            let fetched = (try? await client.getMediaSegments(itemId: id, includeSegmentTypes: [.intro, .outro, .recap])) ?? []
            guard !Task.isCancelled else { return }
            self?.segments = SkipSegmentPresentation.timeline(fetched)
        }
    }

    private func updateSkipButton(currentTime: Double) {
        guard hasValidTime else {
            if !skipButton.isHidden { setSkipButtonVisible(false, change: .invalidTime) }
            nextUpCard?.hide()
            activeSegmentType = nil
            return
        }
        guard let (segment, end) = SkipSegmentPresentation.activeSegment(in: segments, at: currentTime) else {
            if activeSegmentType != nil {
                activeSegmentType = nil
                setSkipButtonVisible(false, change: .segmentLeft)
            }
            nextUpCard?.hide()
            return
        }
        let secondsRemaining = Double(lengthMs) / 1000 - currentTime
        let key = AutoSkipPolicy.key(type: segment.type, startTicks: segment.startTicks)
        let presentation = SkipSegmentPresentation.decide(.init(
            segmentType: segment.type,
            autoSkip: autoSkip,
            alreadySkipped: autoSkippedSegmentKeys.contains(key),
            isPlaying: enginePlaying && !seeks.isSettling,
            startSeekPending: startSeekPending,
            inSyncPlayGroup: syncPlay.isInGroup,
            canChain: autoPlayNext && nextEpisode != nil && episodeNavigator != nil && !nextUpCancelledForThisItem,
            secondsRemaining: secondsRemaining,
            isEpisode: resolvedIsEpisode ?? true,
            openingOnScreen: openingLoader.isOnScreen,
            isLive: isLive
        ))
        switch presentation {
        case .autoSkip(let action):
            autoSkippedSegmentKeys.insert(key)
            activeSegmentType = nil
            setSkipButtonVisible(false, change: .autoSkipped)
            nextUpCard?.hide()
            logger.notice("auto-skip type=\(segment.type?.rawValue ?? "?", privacy: .public) action=\(String(describing: action), privacy: .public) from=\(Int(currentTime), privacy: .public)s to=\(Int(end), privacy: .public)s")
            switch action {
            case .handOffToNext:
                if let next = nextEpisode {
                    // The hand-off stands for « seek to the end, then
                    // autoplay »: its stop must carry the END, like the
                    // seek path's does, or an episode whose credits open
                    // under 90 % stays unwatched (audit 2026-11-19, PL-12).
                    // `reportStop` reads its position synchronously, so
                    // the override is dropped at once: if the negotiation
                    // fails, this episode plays on and reports its playhead.
                    endedAtMs = Int64(lengthMs)
                    navigateToEpisode(next, isAutoplay: true)
                    endedAtMs = nil
                }
            case .seekToEnd:
                showSkipHUD(loc.localized(SkipSegmentPresentation.skippedKey(for: segment.type)), duration: 1.6)
                userEngineSeek(ms: Int32(end * 1000), byUser: false)
                refreshTimeUISoon()
            case .none:
                break
            }
        case .unchanged:
            break
        // Both stand where the « Épisodes » cards are: back when it closes.
        case .nextUpCard where episodesCoverCorner, .skipButton where episodesCoverCorner:
            break
        case .nextUpCard:
            guard let next = nextEpisode else { return }
            if activeSegmentType != nil {
                activeSegmentType = nil
                setSkipButtonVisible(false, change: .handedToNextUpCard)
            }
            showNextUpCard(for: next)
            nextUpCard?.update(secondsRemaining: Int(secondsRemaining.rounded()))
        case .skipButton:
            // A seek back out of the countdown window must take the card with it.
            nextUpCard?.hide()
            if activeSegmentType != segment.type {
                activeSegmentType = segment.type
                skipButton.configuration?.title = loc.localized(SkipSegmentPresentation.buttonKey(for: segment.type))
                setSkipButtonVisible(true, change: .segmentEntered)
                #if os(tvOS)
                if CornerPromptPolicy.takesFocus(justAppeared: true, hudHidden: controlsContainer.alpha == 0) {
                    setNeedsFocusUpdate()
                }
                #endif
            }
        }
    }

    /// The « Épisodes » panel is over the corner of the skip button and of the
    /// next-up card (Apple TV only).
    private var episodesCoverCorner: Bool {
        #if os(tvOS)
        episodePanelOpen
        #else
        false
        #endif
    }

    /// The ONE writer of the skip button's visibility. Animated only when
    /// `SkipButtonPresentation` says so; an animated hide sets `isHidden` in its
    /// completion — so the tvOS focus engine never lands on an invisible
    /// button — unless a later change superseded it (`skipButtonGeneration`).
    private func setSkipButtonVisible(_ visible: Bool, change: SkipButtonChange) {
        skipButtonGeneration += 1
        let generation = skipButtonGeneration
        let animated = SkipButtonPresentation.animates(change, motionEnabled: MotionEffects.isEnabledNow)
        let offstage = CGAffineTransform(translationX: CinemaMotion.overlaySlideDistance, y: 0)
        guard animated else {
            // Instant: snap, whatever was in flight.
            skipButton.layer.removeAllAnimations()
            skipButton.isHidden = !visible
            skipButton.alpha = 1
            skipButton.transform = .identity
            return
        }
        if visible {
            if skipButton.isHidden {
                skipButton.alpha = 0
                skipButton.transform = offstage
                skipButton.isHidden = false
            }
            UIView.animate(withDuration: CinemaMotion.overlaySlide, delay: 0,
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.skipButton.alpha = 1
                self.skipButton.transform = .identity
            }
        } else {
            guard !skipButton.isHidden else { return }
            UIView.animate(withDuration: CinemaMotion.overlaySlideOut, delay: 0,
                           options: [.curveEaseIn, .beginFromCurrentState]) {
                self.skipButton.alpha = 0
                self.skipButton.transform = offstage
            } completion: { [weak self] _ in
                guard let self, self.skipButtonGeneration == generation else { return }
                self.skipButton.isHidden = true
                self.skipButton.alpha = 1
                self.skipButton.transform = .identity
            }
        }
    }

    /// Lazily builds the countdown card (it bakes in the next episode's title,
    /// so episode navigation tears it down for a fresh one).
    private func showNextUpCard(for next: EpisodeRef) {
        if nextUpCard == nil {
            // "Next episode" is wrong for a collection's « Tout lire », where
            // the next item is a film. Unknown counts as an episode, the same
            // reading the policy takes.
            let formatKey = (resolvedIsEpisode ?? true)
                ? "player.nextUp.countdown" : "player.nextUp.countdown.title"
            let card = NextUpCountdownView(
                countdownFormat: loc.localized(formatKey),
                episodeTitle: next.title,
                playTitle: loc.localized("player.nextUp.play"),
                cancelTitle: loc.localized("action.cancel")
            )
            card.onPlayNow = { [weak self] in
                guard let self, let n = self.nextEpisode else { return }
                self.nextUpCard?.hide()
                self.navigateToEpisode(n)
            }
            card.onCancel = { [weak self] in
                guard let self else { return }
                self.nextUpCancelledForThisItem = true
                self.nextUpCard?.hide()
                #if os(tvOS)
                self.setNeedsFocusUpdate()
                self.updateFocusIfNeeded()
                #endif
            }
            #if os(iOS)
            view.addSubview(card)
            #else
            view.insertSubview(card, belowSubview: scrubPreview)
            #endif
            let cardBottom = card.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -64)
            // Under the lift, and like it under a label's own compression
            // resistance: at it, the lifted card flattened the remaining time.
            cardBottom.priority = .defaultHigh - 5
            NSLayoutConstraint.activate([
                card.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -32),
                cardBottom,
                // Same ceiling as the skip button (table mode).
                card.bottomAnchor.constraint(lessThanOrEqualTo: videoArea.bottomAnchor, constant: -24)
            ])
            nextUpCard = card
            nextUpCardLift = makeNextUpCardLift(card)
            placeCornerPrompts(over: 0)
        }
        let wasHidden = nextUpCard?.isHidden ?? true
        nextUpCard?.show()
        #if os(tvOS)
        if CornerPromptPolicy.takesFocus(justAppeared: wasHidden, hudHidden: controlsContainer.alpha == 0) {
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
        #endif
    }

    private func tearDownNextUpCard() {
        nextUpCard?.removeFromSuperview()
        nextUpCard = nil
        nextUpCardLift = []
        nextUpCancelledForThisItem = false
    }

    @objc private func skipSegmentTapped() {
        // The segment under the playhead, never the first of its type: a media
        // can carry two credits, and the first one's end is behind the second.
        let active = SkipSegmentPresentation.activeSegment(in: segments, at: Double(currentMs) / 1000)
        let named = activeSegmentType
        setSkipButtonVisible(false, change: .userSkipped)
        activeSegmentType = nil
        // Pressed in the segment's last second: it ends by itself — and a
        // « Passer le résumé » read a moment too late never skips the intro
        // that follows (the next tick offers that one).
        guard let active, active.segment.type == named else { return }
        userEngineSeek(ms: Int32(active.end * 1000))
        refreshTimeUISoon()
    }

    // MARK: - Sleep timer (P3)

    private func startSleepTimerIfNeeded() {
        let seconds = SleepTimerOption.currentDefaultSeconds
        guard seconds > 0 else { sleepActive = false; return }
        sleepRemaining = seconds
        sleepActive = true
        logger.notice("sleep-timer armed for \(Int(seconds), privacy: .public) s")
    }

    /// A media is on its way: an episode change (the heartbeat stopped at its
    /// entry), an open not confirmed, its resume seek or its opening screen
    /// still pending. A channel's own opens keep a pause (`enginePause` →
    /// `pauseOnOpen`), except during a swap, which drops it.
    private var isOpeningForSleepTimer: Bool {
        if isLive { return liveSwapInFlight }
        return progressTimer?.isValid != true || !mediaConfirmedOpen || startSeekPending || openingLoader.isOnScreen
    }

    private func fireSleepTimer() {
        sleepActive = false
        sleepPausePending = player.state != .paused
        logger.notice("sleep-timer fired at \(self.currentMs / 1000, privacy: .public) s of \(self.itemId, privacy: .public)")
        enginePause()
        #if os(iOS)
        // An approximation of PiP gating (SwiftVLC's PiPController exposes
        // no reliable "is active" signal): when the app is .background — the
        // PiP-window viewing case — an alert presented here is unreachable, so
        // pause silently. `.inactive` (Control Center, notification shade, call
        // banner) still presents: the prompt is simply revealed when the
        // overlay drops.
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        let alert = UIAlertController(
            title: loc.localized("sleep.prompt.title"),
            message: loc.localized("sleep.prompt.subtitle"),
            preferredStyle: .alert
        )
        let keepWatching = UIAlertAction(title: loc.localized("sleep.prompt.keepWatching"), style: .default) { [weak self] _ in
            // Armed first: the play may act on a held end, which stops the
            // timer when nothing follows.
            self?.startSleepTimerIfNeeded()
            self?.enginePlay()
        }
        alert.addAction(keepWatching)
        alert.addAction(UIAlertAction(title: loc.localized("sleep.prompt.stop"), style: .runByMenu(iOS: .destructive)) { [weak self] _ in
            guard let self else { return }
            // The Menu press that answered must not also reach the peel.
            self.lastMenuHandledAt = Date()
            self.closePlayer(.user)
        })
        sleepPrompt = alert
        presentPlayerAlert(alert, isWanted: { [weak self] in self?.sleepPrompt === alert })
    }

    /// Playback goes on without an answer (the lock screen, a headset, another
    /// client): the question is answered, and must not stay over the film (A13).
    @discardableResult
    private func dismissSleepPrompt() -> Bool {
        guard let prompt = sleepPrompt else { return false }
        sleepPrompt = nil
        // Being dismissed: its own « Continuer ». Under another alert: that
        // one is the message, and a dismissal here would take it down.
        guard prompt.presentingViewController != nil, !prompt.isBeingDismissed,
              prompt.presentedViewController == nil else { return false }
        prompt.dismiss(animated: true)
        return true
    }

    // MARK: - UI

    private func setupVideoView() {
        videoView.translatesAutoresizingMaskIntoConstraints = false
        videoView.backgroundColor = .black
        view.addSubview(videoView)
        view.addLayoutGuide(videoArea)
        let areaBottom = videoArea.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        videoAreaBottom = areaBottom
        NSLayoutConstraint.activate([
            videoArea.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            videoArea.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            videoArea.topAnchor.constraint(equalTo: view.topAnchor),
            areaBottom,
            videoView.leadingAnchor.constraint(equalTo: videoArea.leadingAnchor),
            videoView.trailingAnchor.constraint(equalTo: videoArea.trailingAnchor),
            videoView.topAnchor.constraint(equalTo: videoArea.topAnchor),
            videoView.bottomAnchor.constraint(equalTo: videoArea.bottomAnchor)
        ])

        // SwiftVLC renders through a SwiftUI representable. Host it in a child
        // UIHostingController pinned to `videoView`. Interaction is disabled so
        // the tap recognizer on `videoView` keeps receiving HUD toggles (the
        // libVLC 3 engine's `drawable` was a plain UIView with the same behavior).
        let surface = PlayerEngineSurface(player: player) { [weak self] controller in
            #if os(iOS)
            self?.pipController = controller as? PiPController
            #endif
        }
        let host = UIHostingController(rootView: surface)
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        videoView.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: videoView.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: videoView.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: videoView.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: videoView.bottomAnchor)
        ])
        host.didMove(toParent: self)
        videoHost = host
    }

    private func setupControls() {
        controlsContainer.translatesAutoresizingMaskIntoConstraints = false
        controlsContainer.backgroundColor = .black.withAlphaComponent(0.45)
        view.addSubview(controlsContainer)
        NSLayoutConstraint.activate([
            controlsContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            controlsContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            controlsContainer.topAnchor.constraint(equalTo: view.topAnchor),
            controlsContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = titleText
        #if os(iOS)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        // The title must yield to the top-right control cluster: in narrow
        // portrait a long title would otherwise win the layout and shove the
        // PiP/audio/subtitle buttons into each other. Low compression
        // resistance + truncation keeps the buttons tappable.
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        #else
        titleLabel.font = .systemFont(ofSize: Self.tvTitleFontSize, weight: .semibold)
        #endif
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        controlsContainer.addSubview(titleLabel)

        #if os(tvOS)
        contextArtwork.translatesAutoresizingMaskIntoConstraints = false
        contextArtwork.contentMode = .scaleAspectFill
        contextArtwork.clipsToBounds = true
        contextArtwork.layer.cornerRadius = 8
        // Decorative: the label beside it carries the same information, and an
        // opaque box while nothing has loaded would read as a broken image.
        contextArtwork.isAccessibilityElement = false
        controlsContainer.addSubview(contextArtwork)

        contextLabel.translatesAutoresizingMaskIntoConstraints = false
        contextLabel.font = .systemFont(ofSize: 20, weight: .medium)
        contextLabel.textColor = UIColor.white.withAlphaComponent(0.7)
        contextLabel.lineBreakMode = .byTruncatingTail
        controlsContainer.addSubview(contextLabel)
        #endif

        // SyncPlay ("Watch Together") pill — sits just under the title, hidden
        // until a group binds. Same translucent rounded language as `skipHUD`.
        // The player HUD is always-dark and uses raw UIKit font sizes
        // throughout (matches `timeFont`/`hudFont` below), so hardcoded sizes
        // here are consistent with the file, not the SwiftUI CinemaFont rule.
        // Presence sits INSIDE the controls container: it is chrome, and it
        // fades with the HUD.
        syncPlayPresence.translatesAutoresizingMaskIntoConstraints = false
        syncPlayPresence.isHidden = true
        controlsContainer.addSubview(syncPlayPresence)
        NSLayoutConstraint.activate([
            syncPlayPresence.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            syncPlayPresence.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8)
        ])

        // The waiting overlay and the event line sit on `view`, OUTSIDE the
        // controls container, because both must stay readable after the HUD
        // auto-hides — a held picture with the explanation faded out is the
        // freeze this exists to prevent.
        syncPlayWaiting.translatesAutoresizingMaskIntoConstraints = false
        // Directly above the picture and BELOW `controlsContainer`. Added on top
        // instead, its 55 % scrim washed the whole tvOS transport — including
        // the accent focus ring, the one thing telling the user where they are —
        // while leaving every control fully operable. It still outlives the
        // HUD's auto-hide from here, because the container is transparent once
        // faded.
        view.insertSubview(syncPlayWaiting, aboveSubview: videoView)
        NSLayoutConstraint.activate([
            syncPlayWaiting.topAnchor.constraint(equalTo: view.topAnchor),
            syncPlayWaiting.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            syncPlayWaiting.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            syncPlayWaiting.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        syncPlayEvents.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(syncPlayEvents)
        #if os(tvOS)
        let eventInset: CGFloat = 64
        #else
        let eventInset: CGFloat = 20
        #endif
        // Below the presence strip, which is itself below the title. Pinned to
        // the safe-area top instead, it landed exactly on `titleLabel` (iOS) and
        // over the series poster + "Série · S1E4" line (tvOS) — and being added
        // after `controlsContainer`, it drew on top of both. Cross-container
        // constraint: both are descendants of `view`, and an empty presence
        // strip has zero height, so the no-group case is unchanged.
        NSLayoutConstraint.activate([
            syncPlayEvents.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: eventInset),
            syncPlayEvents.topAnchor.constraint(equalTo: syncPlayPresence.bottomAnchor, constant: 12),
            syncPlayEvents.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -eventInset)
        ])

        #if os(tvOS)
        let timeFont: CGFloat = 26
        let hudFont: CGFloat = 34
        let titleTop: CGFloat = 48
        let titleLead: CGFloat = 64
        let hudMinW: CGFloat = 220
        let hudH: CGFloat = 80
        #else
        let timeFont: CGFloat = 14
        let hudFont: CGFloat = 20
        let titleTop: CGFloat = 16
        let titleLead = Self.titleLeading
        let hudMinW: CGFloat = 140
        let hudH: CGFloat = 56
        #endif

        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.text = "0:00"
        timeLabel.font = .monospacedDigitSystemFont(ofSize: timeFont, weight: .semibold)
        timeLabel.textColor = .white
        controlsContainer.addSubview(timeLabel)

        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        durationLabel.text = "0:00"
        durationLabel.font = .monospacedDigitSystemFont(ofSize: timeFont, weight: .semibold)
        durationLabel.textColor = .white
        controlsContainer.addSubview(durationLabel)

        // Transient HUD shown on chapter jump (both platforms).
        skipHUD.translatesAutoresizingMaskIntoConstraints = false
        skipHUD.font = .systemFont(ofSize: hudFont, weight: .bold)
        skipHUD.textColor = .white
        skipHUD.textAlignment = .center
        skipHUD.insets = UIEdgeInsets(top: 0, left: hudFont * 0.7, bottom: 0, right: hudFont * 0.7)
        skipHUD.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        skipHUD.layer.cornerRadius = 16
        skipHUD.clipsToBounds = true
        skipHUD.alpha = 0
        view.addSubview(skipHUD)

        // Notice (`showNotice`). On `view`, outside `controlsContainer`, so it
        // outlives the HUD's 4 s auto-hide; and non-interactive, like every
        // overlay on `view`, or its rectangle becomes a dead zone for the
        // dismiss pan and the HUD tap (the stats panel's lesson).
        noticeView.translatesAutoresizingMaskIntoConstraints = false
        noticeView.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        noticeView.layer.cornerRadius = 16
        noticeView.alpha = 0
        noticeView.isUserInteractionEnabled = false
        noticeGlyph.tintColor = .white
        noticeGlyph.contentMode = .scaleAspectFit
        noticeGlyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: hudFont * 0.9, weight: .semibold)
        noticeGlyph.setContentHuggingPriority(.required, for: .horizontal)
        noticeGlyph.setContentCompressionResistancePriority(.required, for: .horizontal)
        noticeTitle.font = .systemFont(ofSize: hudFont * 0.85, weight: .bold)
        noticeTitle.textColor = .white
        noticeTitle.numberOfLines = 0
        noticeMessage.font = .systemFont(ofSize: hudFont * 0.72, weight: .regular)
        noticeMessage.textColor = UIColor.white.withAlphaComponent(0.85)
        noticeMessage.numberOfLines = 0
        let noticeText = UIStackView(arrangedSubviews: [noticeTitle, noticeMessage])
        noticeText.axis = .vertical
        noticeText.spacing = 4
        let noticeRow = UIStackView(arrangedSubviews: [noticeGlyph, noticeText])
        noticeRow.axis = .horizontal
        noticeRow.alignment = .center
        noticeRow.spacing = hudFont * 0.6
        noticeRow.translatesAutoresizingMaskIntoConstraints = false
        noticeView.addSubview(noticeRow)
        view.addSubview(noticeView)
        #if os(tvOS)
        let noticeMaxW: CGFloat = 1000
        #else
        let noticeMaxW: CGFloat = 520
        #endif
        let noticePad = hudFont * 0.8
        NSLayoutConstraint.activate([
            noticeRow.topAnchor.constraint(equalTo: noticeView.topAnchor, constant: noticePad * 0.75),
            noticeRow.bottomAnchor.constraint(equalTo: noticeView.bottomAnchor, constant: -noticePad * 0.75),
            noticeRow.leadingAnchor.constraint(equalTo: noticeView.leadingAnchor, constant: noticePad),
            noticeRow.trailingAnchor.constraint(equalTo: noticeView.trailingAnchor, constant: -noticePad),
            noticeView.centerXAnchor.constraint(equalTo: videoArea.centerXAnchor),
            // Above the centre, where `skipHUD` and the seek-settle spinner sit:
            // the re-anchoring seek a track switch fires raises that spinner at
            // exactly the moment this notice appears.
            noticeView.bottomAnchor.constraint(equalTo: videoArea.centerYAnchor, constant: -(hudH / 2 + 16)),
            noticeView.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -48),
            noticeView.widthAnchor.constraint(lessThanOrEqualToConstant: noticeMaxW)
        ])

        let safe = view.safeAreaLayoutGuide
        #if os(tvOS)
        // Zero until an image actually lands, so a title with no artwork sits
        // exactly where it always did rather than beside an empty gap.
        let artworkWidth = contextArtwork.widthAnchor.constraint(equalToConstant: 0)
        contextArtworkWidth = artworkWidth
        // A channel's logo stands before the poster slot (zero wide, with a
        // zero gap, until one lands — so a film's poster and title sit exactly
        // where they always did); its programme line goes beneath the title.
        let logoLeading = setupTVLiveTitleViews(safe: safe, leading: titleLead, top: titleTop)
        NSLayoutConstraint.activate([
            contextArtwork.topAnchor.constraint(equalTo: safe.topAnchor, constant: titleTop),
            logoLeading,
            artworkWidth,
            contextArtwork.heightAnchor.constraint(equalTo: contextArtwork.widthAnchor, multiplier: 3.0 / 2.0),

            contextLabel.topAnchor.constraint(equalTo: safe.topAnchor, constant: titleTop),
            contextLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            contextLabel.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -24)
        ])
        // Below the context line, and to the right of the poster when there is
        // one. Both the poster's width and this gap start at 0 and are set
        // together the moment an image lands, so a title with no artwork sits
        // exactly where it always did.
        let titleLead2 = titleLabel.leadingAnchor.constraint(equalTo: contextArtwork.trailingAnchor, constant: 0)
        contextArtworkGap = titleLead2
        // An empty `UILabel` does NOT collapse — it still reports its font's
        // line height — so a movie, which has no series line, would push its
        // title down ~28 pt for a blank row. The gap is driven to 0 with the
        // label's own `isHidden` in `applyHUDContext`.
        let contextGap = titleLabel.topAnchor.constraint(equalTo: contextLabel.bottomAnchor, constant: 0)
        contextLabelGap = contextGap
        NSLayoutConstraint.activate([contextGap, titleLead2])
        #else
        // Required, as always. Stored: a channel's title in a narrow window
        // goes UNDER the cluster instead, and only then is this deactivated
        // (`makeRegularHUDConstraints`, `LiveTitlePlacement`).
        let topConstraint = titleLabel.topAnchor.constraint(equalTo: safe.topAnchor, constant: titleTop)
        topConstraint.isActive = true
        titleTopConstraint = topConstraint
        // A channel's logo before the title (zero wide until one lands, so
        // anything else keeps its title exactly where it always was) and its
        // programme beneath.
        setupLiveTitleViews(safe: safe, leading: titleLead)
        #endif
        NSLayoutConstraint.activate([
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -24),

            skipHUD.centerXAnchor.constraint(equalTo: videoArea.centerXAnchor),
            skipHUD.centerYAnchor.constraint(equalTo: videoArea.centerYAnchor),
            skipHUD.widthAnchor.constraint(greaterThanOrEqualToConstant: hudMinW),
            // The HUD also carries localized sentences now (episode-nav failure),
            // and it's a single-line label pinned only by its centre — without a
            // ceiling a long translation grows straight past the screen edges.
            skipHUD.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -48),
            skipHUD.heightAnchor.constraint(equalToConstant: hudH)
        ])

        // Native-style center play/pause flash + ±10 s skip indicator. Shared
        // across platforms so iOS and tvOS speak the same visual language.
        centerGlyph.translatesAutoresizingMaskIntoConstraints = false
        centerGlyph.tintColor = .white
        centerGlyph.contentMode = .center
        centerGlyph.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        centerGlyph.clipsToBounds = true
        centerGlyph.alpha = 0
        view.addSubview(centerGlyph)

        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        loadingIndicator.color = .white
        loadingIndicator.hidesWhenStopped = true
        // Purely decorative — it must never hit-test. `UIActivityIndicatorView`
        // defaults to `isUserInteractionEnabled = true` (unlike `UILabel` /
        // `UIImageView`), and this one sits dead centre of the screen, so while
        // a seek settled the spinner swallowed the touch: `shouldReceive` only
        // admits the dismiss pan for `touch.view === videoView`, so a
        // swipe-down started in the middle simply never began, for as long as
        // the spinner was up.
        loadingIndicator.isUserInteractionEnabled = false
        // Not hit-testable (above) but still ANNOUNCED: a spinner is the only
        // thing on screen while the engine opens, and without a label VoiceOver
        // describes the wait as an empty black screen. Accessibility and
        // hit-testing are independent — this element is reachable by the rotor
        // and inert to touch, which is exactly what is wanted.
        loadingIndicator.isAccessibilityElement = true
        loadingIndicator.accessibilityLabel = hudA11y.loading
        loadingIndicator.accessibilityTraits = .updatesFrequently
        view.addSubview(loadingIndicator)
        NSLayoutConstraint.activate([
            loadingIndicator.centerXAnchor.constraint(equalTo: videoArea.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: videoArea.centerYAnchor)
        ])
        setupOpeningLoader()

        skipGlyph.translatesAutoresizingMaskIntoConstraints = false
        skipGlyph.tintColor = .white
        skipGlyph.contentMode = .center
        skipGlyph.alpha = 0
        skipGlyph.layer.shadowColor = UIColor.black.cgColor
        skipGlyph.layer.shadowOpacity = 0.5
        skipGlyph.layer.shadowRadius = 8
        skipGlyph.layer.shadowOffset = .zero
        view.addSubview(skipGlyph)

        #if os(tvOS)
        centerGlyph.layer.cornerRadius = 60
        skipGlyph.layer.cornerRadius = 0
        NSLayoutConstraint.activate([
            centerGlyph.centerXAnchor.constraint(equalTo: videoArea.centerXAnchor),
            centerGlyph.centerYAnchor.constraint(equalTo: videoArea.centerYAnchor),
            centerGlyph.widthAnchor.constraint(equalToConstant: 120),
            centerGlyph.heightAnchor.constraint(equalToConstant: 120),
            skipGlyph.centerYAnchor.constraint(equalTo: videoArea.centerYAnchor),
            skipGlyph.centerXAnchor.constraint(equalTo: videoArea.centerXAnchor),
            skipGlyph.widthAnchor.constraint(equalToConstant: 110),
            skipGlyph.heightAnchor.constraint(equalToConstant: 110)
        ])
        #else
        centerGlyph.layer.cornerRadius = 50
        NSLayoutConstraint.activate([
            centerGlyph.centerXAnchor.constraint(equalTo: videoArea.centerXAnchor),
            centerGlyph.centerYAnchor.constraint(equalTo: videoArea.centerYAnchor),
            centerGlyph.widthAnchor.constraint(equalToConstant: 100),
            centerGlyph.heightAnchor.constraint(equalToConstant: 100),
            skipGlyph.centerYAnchor.constraint(equalTo: videoArea.centerYAnchor),
            skipGlyph.centerXAnchor.constraint(equalTo: videoArea.centerXAnchor),
            skipGlyph.widthAnchor.constraint(equalToConstant: 100),
            skipGlyph.heightAnchor.constraint(equalToConstant: 100)
        ])
        #endif

        // Trickplay scrub-preview bubble. Lives on the controls container so it
        // fades with the HUD; horizontal position tracks the scrub location.
        scrubPreview.translatesAutoresizingMaskIntoConstraints = false
        scrubPreview.contentMode = .scaleAspectFill
        scrubPreview.clipsToBounds = true
        scrubPreview.layer.cornerRadius = 8
        scrubPreview.layer.borderWidth = 2
        scrubPreview.layer.borderColor = UIColor.white.withAlphaComponent(0.85).cgColor
        scrubPreview.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        scrubPreview.isHidden = true
        #if os(iOS)
        controlsContainer.addSubview(scrubPreview)
        #else
        // Beside the HUD, over the corner prompts: they stand where it passes.
        view.addSubview(scrubPreview)
        #endif
        trickplay.onTileLoaded = { [weak self] in self?.refreshScrubPreviewImage() }

        // Stats overlay — anchored under the title, outside the HUD container
        // so it stays readable while the controls are hidden.
        view.addSubview(statsPanel)
        #if os(iOS)
        // Below a channel's programme line — collapsed to nothing otherwise.
        let statsTop = programmeLabel.bottomAnchor
        #else
        let statsTop = titleLabel.bottomAnchor
        #endif
        statsPanel.pin(leading: titleLabel.leadingAnchor, below: statsTop, safe: safe, videoArea: videoArea)

        #if os(tvOS)
        buildTVTransport(safe: safe)
        #else
        buildIOSTransport(safe: safe)
        #endif
    }

    private func setStatsVisible(_ visible: Bool) {
        statsVisible = visible
        statsPanel.isHidden = !visible
        if visible { refreshStats() }
        #if os(iOS)
        clearSkipButton(over: 0)
        #endif
    }

    // MARK: - iOS transport UI

    #if os(iOS)
    /// Builds the iOS HUD with the same visual language as the tvOS transport:
    /// title top-left, a top-right cluster (audio / subtitles / Done), a
    /// centered transport row (prev / −15 / play-pause / +15 / next), a scrub
    /// bar with current time + remaining above it, and the always-on chapter
    /// strip — no stray full-screen center play button.
    private func buildIOSTransport(safe: UILayoutGuide) {
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.3)
        slider.addTarget(self, action: #selector(scrubberTouchDown), for: .touchDown)
        slider.addTarget(self, action: #selector(scrubberChanged), for: .valueChanged)
        slider.addTarget(self, action: #selector(scrubberDone), for: [.touchUpInside, .touchUpOutside])
        slider.accessibilityLabel = hudA11y.scrubBar
        // VoiceOver's adjust gesture (swipe up / down) is handed over as a ±1
        // step and routed through the SAME coalesced skip the transport buttons
        // use — never a direct engine seek, and never the slider's own value,
        // which `scrubberChanged` ignores unless the user is really dragging.
        slider.onAccessibilityStep = { [weak self] step in
            guard let self else { return }
            step > 0 ? iosSkipForward() : iosSkipBack()
        }
        controlsContainer.addSubview(slider)

        // Close (✕) — part of the HUD, so it fades in/out with the controls.
        var closeConfig = UIButton.Configuration.plain()
        closeConfig.image = UIImage(systemName: "xmark",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))
        closeConfig.baseForegroundColor = .white
        closeConfig.background.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        closeConfig.cornerStyle = .capsule
        // 15 pt around the 14 pt glyph: a 44 pt target (was ~32).
        closeConfig.contentInsets = NSDirectionalEdgeInsets(top: 15, leading: 15, bottom: 15, trailing: 15)
        closeButton.configuration = closeConfig
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.accessibilityLabel = loc.localized("action.done")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        controlsContainer.addSubview(closeButton)
        controlsContainer.bringSubviewToFront(closeButton)

        configureIOS(audioButton, "waveform", pt: 17, loc.localized("player.audio"), compact: true)
        audioButton.addTarget(self, action: #selector(openAudioMenu), for: .touchUpInside)
        controlsContainer.addSubview(audioButton)
        configureIOS(subtitleButton, "captions.bubble", pt: 17, loc.localized("player.subtitles"), compact: true)
        subtitleButton.addTarget(self, action: #selector(openSubtitleMenu), for: .touchUpInside)
        controlsContainer.addSubview(subtitleButton)
        configureIOS(pipButton, "pip.enter", pt: 17, loc.localized("player.pip"), compact: true)
        pipButton.addTarget(self, action: #selector(pipTapped), for: .touchUpInside)
        controlsContainer.addSubview(pipButton)
        configureIOS(speedButton, "gauge.with.needle", pt: 17, loc.localized("player.speed"), compact: true)
        speedButton.addTarget(self, action: #selector(openSpeedMenu), for: .touchUpInside)
        controlsContainer.addSubview(speedButton)
        configureIOS(statsButton, "chart.xyaxis.line", pt: 17, loc.localized("player.stats"), compact: true)
        statsButton.addTarget(self, action: #selector(toggleStats), for: .touchUpInside)
        controlsContainer.addSubview(statsButton)
        // « Chaînes »: shown on a channel with a channel list only
        // (`applyLiveVisibility`), in the speed slot a channel leaves empty.
        configureIOS(channelsButton, "list.bullet", pt: 17, hudA11y.channels, compact: true)
        channelsButton.addTarget(self, action: #selector(channelsTapped), for: .touchUpInside)
        channelsButton.isHidden = true
        controlsContainer.addSubview(channelsButton)
        // The channel's star: shown on a channel with a star only
        // (`applyLiveVisibility`), dressed by `renderFavourite`.
        configureIOS(favouriteButton, "star", pt: 17, hudA11y.addFavourite, compact: true)
        favouriteButton.addTarget(self, action: #selector(favouriteTapped), for: .touchUpInside)
        favouriteButton.isHidden = true
        controlsContainer.addSubview(favouriteButton)

        transportRow.translatesAutoresizingMaskIntoConstraints = false
        transportRow.axis = .horizontal
        transportRow.alignment = .center
        transportRow.spacing = 24
        controlsContainer.addSubview(transportRow)

        configureIOS(prevButton, "backward.end.fill", pt: 24, loc.localized("player.previousEpisode"))
        prevButton.addTarget(self, action: #selector(prevEpisodeTapped), for: .touchUpInside)
        configureIOS(skipBackButton, PlayerSkipConfig.backwardSymbol, pt: 30, hudA11y.skipBack)
        skipBackButton.addTarget(self, action: #selector(iosSkipBack), for: .touchUpInside)

        var ppCfg = UIButton.Configuration.plain()
        ppCfg.image = UIImage(systemName: "pause.fill",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .bold))
        ppCfg.baseForegroundColor = .white
        playPauseButton.configuration = ppCfg
        playPauseButton.translatesAutoresizingMaskIntoConstraints = false
        // The one HUD control that carried NO label at all: an icon-only button
        // VoiceOver announced as "bouton". Its label follows the glyph, so it is
        // re-set by `setPlayPauseIcon(playing:)` rather than only here.
        playPauseButton.accessibilityLabel = hudA11y.pause
        playPauseButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)

        configureIOS(skipFwdButton, PlayerSkipConfig.forwardSymbol, pt: 30, hudA11y.skipForward)
        skipFwdButton.addTarget(self, action: #selector(iosSkipForward), for: .touchUpInside)
        configureIOS(nextButton, "forward.end.fill", pt: 24, loc.localized("player.nextEpisode"))
        nextButton.addTarget(self, action: #selector(nextEpisodeTapped), for: .touchUpInside)

        // Both episode buttons stay in the row for the player's lifetime and are
        // shown/hidden by `refreshEpisodeButtons()`. They used to be added here
        // only when the matching neighbour existed AT OPEN, and nothing ever
        // revisited that decision — so a button absent then stayed absent for
        // the whole session: stepping back from the last episode left "next"
        // missing even though a next episode now existed.
        transportRow.addArrangedSubview(prevButton)
        transportRow.addArrangedSubview(skipBackButton)
        transportRow.addArrangedSubview(playPauseButton)
        transportRow.addArrangedSubview(skipFwdButton)
        transportRow.addArrangedSubview(nextButton)
        refreshEpisodeButtons()

        chapterScroll.translatesAutoresizingMaskIntoConstraints = false
        chapterScroll.showsHorizontalScrollIndicator = false
        chapterScroll.isHidden = true
        chapterScroll.contentInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        chapterScroll.delegate = self
        chapterStack.axis = .horizontal
        chapterStack.alignment = .top
        chapterStack.spacing = 16
        chapterStack.translatesAutoresizingMaskIntoConstraints = false
        chapterScroll.addSubview(chapterStack)
        controlsContainer.addSubview(chapterScroll)

        let chH = chapterScroll.heightAnchor.constraint(equalToConstant: 0)
        chH.isActive = true
        chapterHeightConstraint = chH

        NSLayoutConstraint.activate([
            chapterStack.topAnchor.constraint(equalTo: chapterScroll.contentLayoutGuide.topAnchor),
            chapterStack.bottomAnchor.constraint(equalTo: chapterScroll.contentLayoutGuide.bottomAnchor),
            chapterStack.leadingAnchor.constraint(equalTo: chapterScroll.contentLayoutGuide.leadingAnchor),
            chapterStack.trailingAnchor.constraint(equalTo: chapterScroll.contentLayoutGuide.trailingAnchor),
            chapterStack.heightAnchor.constraint(equalTo: chapterScroll.frameLayoutGuide.heightAnchor)
        ])
        for deckOnly in [lockButton, titleBlockButton, chaptersButton] {
            deckOnly.translatesAutoresizingMaskIntoConstraints = false
            deckOnly.isHidden = true
            controlsContainer.addSubview(deckOnly)
        }
        lockButton.addTarget(self, action: #selector(toggleHUDLock), for: .touchUpInside)
        chaptersButton.addTarget(self, action: #selector(openChapterMenu), for: .touchUpInside)
        chaptersButton.accessibilityLabel = loc.localized("player.chapters")
        titleBlockButton.showsMenuAsPrimaryAction = true
        // An open menu must not lose its deck: the auto-hide faded the deck
        // and left « Statistiques » alone on screen (recette 2026-10-08,
        // M4-11). `toggleStats` re-arms it.
        titleBlockButton.addAction(UIAction { [weak self] _ in self?.hideControlsWorkItem?.cancel() },
                                   for: .menuActionTriggered)
        titleBlockButton.accessibilityLabel = titleText
        scrubBlock.translatesAutoresizingMaskIntoConstraints = false
        scrubBlock.backgroundColor = TabletopHUDStyle.blockFill
        scrubBlock.layer.cornerRadius = TabletopHUDStyle.cornerRadius
        scrubBlock.isUserInteractionEnabled = false
        scrubBlock.isHidden = true
        controlsContainer.insertSubview(scrubBlock, belowSubview: slider)
        // Above the scrub block, which hosts it in table mode.
        setupLiveRow()

        regularHUDConstraints = makeRegularHUDConstraints(size: view.bounds.size)
        NSLayoutConstraint.activate(regularHUDConstraints)

        // Trickplay preview floats above the slider, tracking the thumb.
        let previewCenterX = scrubPreview.centerXAnchor.constraint(equalTo: slider.leadingAnchor)
        scrubPreviewCenterX = previewCenterX
        NSLayoutConstraint.activate([
            scrubPreview.widthAnchor.constraint(equalToConstant: 160),
            scrubPreview.heightAnchor.constraint(equalToConstant: 90),
            scrubPreview.bottomAnchor.constraint(equalTo: timeLabel.topAnchor, constant: -10),
            previewCenterX
        ])
    }

    /// The HUD as it always was. Rebuilt on every switch back to regular: the
    /// table mode moves the very same views. Re-creates the five edges
    /// `applySideColumnReach()` adjusts, so it never mutates dead constraints.
    private func makeRegularHUDConstraints(size: CGSize) -> [NSLayoutConstraint] {
        let safe = view.safeAreaLayoutGuide
        // Anchor the top-right cluster to the container's OWN safe area (it's
        // pinned to the screen edges, so this equals the screen safe area) —
        // removes any cross-hierarchy ambiguity vs `view.safeAreaLayoutGuide`.
        let cSafe = controlsContainer.safeAreaLayoutGuide
        // Constants adjusted per layout pass by `applySideColumnReach()`.
        let closeTrailing = closeButton.trailingAnchor.constraint(equalTo: cSafe.trailingAnchor, constant: -12)
        let sliderLeading = slider.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24)
        let timeLeading = timeLabel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24)
        let chapterLeading = chapterScroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16)
        let chapterTrailing = chapterScroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16)
        sideReachConstraints = SideReachEdges(closeTrailing: closeTrailing, sliderLeading: sliderLeading,
                                              timeLeading: timeLeading, chapterLeading: chapterLeading,
                                              chapterTrailing: chapterTrailing)
        // A channel has no speed button: the stats button closes the gap.
        let hidden = LivePlaybackPolicy.hiddenControls(isLive: isLive)
        liveLayoutBuiltFor = isLive
        let speedSlot: UIButton = hidden.contains(.speed) ? pipButton : speedButton
        // « Chaînes » takes that gap back on a channel with a list, so the
        // cluster keeps a film's count in portrait.
        let statsNeighbour: UIButton = offersChannelList ? channelsButton : speedSlot
        // A channel's star: the LEFTMOST icon, left of stats, so every other
        // icon keeps its place; the title stops at it.
        let clusterLeading: UIButton = offersFavourite ? favouriteButton : statsButton
        // The live row (badge / « Direct », programme bar) sits on the
        // time labels' row, above the timeshift slider — a channel has no
        // film clock — and so keeps the slider's side reach on the iPhone
        // Duo closed (`applySideColumnReach`).
        let liveRow = liveRowConstraints(leading: slider.leadingAnchor, trailing: slider.trailingAnchor,
                                         centerY: timeLabel.centerYAnchor, inset: 0)
        // A channel in a narrow window: the title block goes under the
        // cluster, at full width — beside six icons it was cut to « Ba… »
        // (owner: a short label, never a truncation). Anything else keeps the
        // title beside the cluster, which it must never run under.
        let stacked = LiveTitlePlacement.stacksBelowCluster(isLive: isLive, viewWidth: size.width,
                                                            windowControlsInset: windowControlsInset)
        regularTitleStacked = stacked
        // Films and episodes keep exactly their own top; only a stacked
        // channel title hangs from the cluster instead.
        titleTopConstraint?.isActive = !stacked
        let titleRow: [NSLayoutConstraint] = stacked
            ? [titleLabel.topAnchor.constraint(equalTo: closeButton.bottomAnchor, constant: 4)]
            : [programmeLabel.trailingAnchor.constraint(lessThanOrEqualTo: clusterLeading.leadingAnchor, constant: -12),
               titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: clusterLeading.leadingAnchor, constant: -12)]
        return liveRow + titleRow + [
            favouriteButton.trailingAnchor.constraint(equalTo: statsButton.leadingAnchor, constant: -4),
            favouriteButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            channelsButton.trailingAnchor.constraint(equalTo: speedSlot.leadingAnchor, constant: -4),
            channelsButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            closeTrailing,
            closeButton.topAnchor.constraint(equalTo: cSafe.topAnchor, constant: 8),
            subtitleButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),
            subtitleButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            audioButton.trailingAnchor.constraint(equalTo: subtitleButton.leadingAnchor, constant: -4),
            audioButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            pipButton.trailingAnchor.constraint(equalTo: audioButton.leadingAnchor, constant: -4),
            pipButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            speedButton.trailingAnchor.constraint(equalTo: pipButton.leadingAnchor, constant: -4),
            speedButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            statsButton.trailingAnchor.constraint(equalTo: statsNeighbour.leadingAnchor, constant: -4),
            statsButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),

            sliderLeading,
            slider.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),
            slider.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -22),

            timeLeading,
            timeLabel.bottomAnchor.constraint(equalTo: slider.topAnchor, constant: -8),
            durationLabel.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),
            durationLabel.bottomAnchor.constraint(equalTo: slider.topAnchor, constant: -8),

            transportRow.centerXAnchor.constraint(equalTo: controlsContainer.centerXAnchor),
            transportRow.bottomAnchor.constraint(equalTo: timeLabel.topAnchor, constant: -16),

            chapterLeading,
            chapterTrailing,
            chapterScroll.bottomAnchor.constraint(equalTo: transportRow.topAnchor, constant: -16)
        ]
    }

    private func configureIOS(_ b: UIButton, _ symbol: String, pt: CGFloat, _ a11y: String, compact: Bool = false) {
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: pt, weight: .semibold))
        cfg.baseForegroundColor = .white
        // `compact` = the top-right cluster (PiP/audio/subtitle): tighter
        // insets so four icons + a title fit in narrow portrait. Default
        // insets are for the larger center transport controls.
        // Compact still meets 44 pt in HEIGHT (was ~31 pt all round); the width
        // stays tighter so the five icons fit beside the title in portrait,
        // which is what yields — see the compression priorities below.
        cfg.contentInsets = compact
            ? NSDirectionalEdgeInsets(top: 12, leading: 9, bottom: 12, trailing: 9)
            : NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        b.configuration = cfg
        b.accessibilityLabel = a11y
        // Without this, buttons added directly to the container (audio /
        // subtitle) keep autoresizing-mask constraints that conflict with and
        // break the top-right Auto Layout chain — collapsing the close button
        // to a 0-height strip on the left.
        b.translatesAutoresizingMaskIntoConstraints = false
        // Buttons must keep their intrinsic size so the 4-icon cluster never
        // compresses/overlaps in narrow portrait — the title yields instead.
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        b.setContentHuggingPriority(.required, for: .horizontal)
    }

    private var audioPickerSource: UIView? { audioButton }
    private var subtitlePickerSource: UIView? { subtitleButton }
    private var speedPickerSource: UIView? { speedButton }
    #else
    private var audioPickerSource: UIView? { nil }
    private var subtitlePickerSource: UIView? { nil }
    private var speedPickerSource: UIView? { nil }
    #endif

    private func setupGestures() {
        #if os(iOS)
        // Recognizer lives on `videoView` (the proven-reliable spot — an
        // ancestor-level recognizer doesn't get taps through VLC's drawable
        // subview). `controlsContainer` is a PassthroughView, so empty-area
        // taps fall through here even while the HUD is visible. Single vs
        // double is resolved in `handleTap` by timing (no `require(toFail:)`,
        // which was starving the single tap).
        videoView.isUserInteractionEnabled = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.numberOfTapsRequired = 1
        videoView.addGestureRecognizer(tap)
        // Table mode: a tap on the lower screen toggles the deck (no double-tap
        // seek there — it is not the picture).
        tabletopBackdrop.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleDeckTap)))

        // Swipe-down-to-dismiss. Lives on `videoView` like the tap (touches on
        // HUD controls / the chapter strip never reach it) and only begins on a
        // predominantly-downward drag, so horizontal chapter scrolls and the
        // slider stay untouched.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
        pan.delegate = self
        videoView.addGestureRecognizer(pan)
        dismissPan = pan

        // Hold-to-2×: long-press on the bare video surface boosts to 2× while
        // held. Stationary by definition, so it never races the dismiss pan;
        // the shared delegate restricts it to bare-video touches like the pan.
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHoldBoost(_:)))
        hold.minimumPressDuration = 0.5
        hold.delegate = self
        videoView.addGestureRecognizer(hold)
        holdPress = hold
        #else
        // Most presses flow through the responder chain to `pressesBegan` below;
        // the focus engine drives navigation; TVScrubBar seeks left/right only
        // while focused.
        //
        // Menu is the exception: it MUST be caught by a dedicated press gesture
        // recognizer on `view`, not by `pressesBegan`. While the HUD is visible
        // a control (`tvScrub`) holds focus, and a focused control lets tvOS run
        // its default "Menu dismisses the modal" before the press bubbles to the
        // controller — so the `pressesBegan` peel logic never fired and Menu shut
        // the player even with the HUD up. The recognizer intercepts Menu first
        // in every focus state (this is the canonical tvOS pattern; it was the
        // pre-`002819e` design, lost when Menu was folded into `pressesBegan`).
        let menuPress = UITapGestureRecognizer(target: self, action: #selector(handleMenuPress))
        menuPress.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(menuPress)

        // The one global gesture is the native "swipe down for the info panel" —
        // armed only while the HUD is hidden (down-swipes belong to the focus
        // engine while it's up).
        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(handleInfoPanelSwipe))
        swipeDown.direction = .down
        swipeDown.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        view.addGestureRecognizer(swipeDown)
        #endif
    }

    #if os(tvOS)
    /// Performs a hidden-HUD press (`VLCStreamPresenter.hiddenHUDIntent`):
    /// its action, then the HUD — except a zap, which leaves the HUD hidden
    /// so the next up / down zaps again (with the HUD up, arrows belong to
    /// the focus engine). A zap with nowhere to go reveals instead, so the
    /// press is never dead.
    private func performHiddenHUDIntent(_ intent: HiddenHUDIntent) {
        switch intent {
        case .playPause: playPauseTapped()
        case .skipBack:
            guard !isLive, seeks.skip(bySeconds: -PlayerSkipConfig.intervalSeconds) else { break }
            showSkipGlyph(forward: false)
        case .skipForward:
            guard !isLive, seeks.skip(bySeconds: PlayerSkipConfig.intervalSeconds) else { break }
            showSkipGlyph(forward: true)
        case .revealOnly: break
        case .zapPrevious, .zapNext:
            // Never behind an alert (« La chaîne ne répond plus », …): a zap's
            // open would take it down. `pressesBegan` already stands down
            // while one is presented; this keeps the zap out regardless.
            guard presentedViewController == nil else { break }
            if zapLive(forward: intent == .zapNext) { return }
        case .revealWithChannels:
            // The strip first: the reveal's focus pass then lands on the
            // current channel (`channelStripWantsFocus`).
            showLiveChannels()
            revealControls()
            return
        }
        revealControls()
    }

    /// Who takes a press is `TVPressRouting`'s decision; this only carries it out.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let route = TVPressRouting.route(presses.map(TVPressRouting.Press.init), .init(
            alertUp: leaveConfirmationAlert != nil || presentedViewController != nil,
            overlayUp: endOfSeriesCard != nil || optionPanel != nil,
            infoPanelUp: infoPanelVisible,
            nextUpCardUp: nextUpCard.map { !$0.isHidden && $0.alpha > 0 } ?? false,
            skipButtonFocused: skipButton.isFocused,
            hudHidden: controlsContainer.alpha == 0,
            isLive: isLive,
            livePause: showsLivePause,
            canReopenChannelStrip: offersChannelList && !channelStripVisible
                && controlBar.arrangedSubviews.contains(where: { $0.isFocused && !$0.isHidden })
        ))
        switch route {
        case .passOn:
            super.pressesBegan(presses, with: event)
        case .menu:
            handleMenu()
        case .playPause:
            playPauseTapped()
            revealControls()
        case .playPauseUnderInfoPanel:
            playPauseTapped()
        case .hiddenHUD(let intent):
            performHiddenHUDIntent(intent)
        case .ignore:
            break
        case .reopenChannelStrip:
            showLiveChannels()
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
            scheduleHideControls()
        case .keepHUDAlive:
            scheduleHideControls()
            super.pressesBegan(presses, with: event)
        }
    }

    /// Moving focus (the user is clearly interacting) keeps the HUD alive, and
    /// the chapter strip only expands to full size while it holds focus —
    /// otherwise just its top edge peeks below the control row.
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if controlsContainer.alpha > 0 { scheduleHideControls() }
        updateChannelStripGuide(nextFocused: context.nextFocusedView)
        if episodePanelOpen { episodePanel?.focusMoved(to: context.nextFocusedView) }
        guard !chapterScroll.isHidden else { return }
        let inChapters = (context.nextFocusedItem as? UIView).map { v -> Bool in
            var cur: UIView? = v
            while let c = cur { if c === chapterScroll { return true }; cur = c.superview }
            return false
        } ?? false
        let target: CGFloat = inChapters ? chapterFullHeight : chapterPeekHeight
        if chapterHeightConstraint?.constant != target {
            chapterHeightConstraint?.constant = target
            coordinator.addCoordinatedAnimations({ self.view.layoutIfNeeded() })
        }
    }

    /// The guide between the strip and the control bar points at the OTHER
    /// side of wherever focus now is: from a card, Down reaches the centred
    /// bar whatever the card's column; from the bar, Up comes back to the card
    /// last stood on (else the current channel).
    private func updateChannelStripGuide(nextFocused: UIView?) {
        guard channelStripVisible else { return }
        if let card = nextFocused as? TVLiveChannelCard {
            channelStripWantsFocus = false
            channelStrip.lastFocusedCard = card
            // Logos follow focus: the cards near it fetch, the far ones cancel.
            channelStrip.loadLogos(around: card)
            channelStripGuide.preferredFocusEnvironments = [tvAudioButton.isHidden ? controlBar : tvAudioButton]
        } else {
            channelStripGuide.preferredFocusEnvironments = [channelStrip.lastFocusedCard ?? channelStrip.currentCard]
                .compactMap { $0 }
        }
    }

    /// On only while there are chapters to reach.
    private func refreshChapterGuide() {
        chapterGuide.isEnabled = !chapterScroll.isHidden && !episodePanelOpen
        chapterGuide.preferredFocusEnvironments = [chapterStack.arrangedSubviews.last].compactMap { $0 }
    }

    private let chapterPeekHeight: CGFloat = 40
    private let chapterFullHeight: CGFloat = 178 // 150 chip + 8 top inset + lift headroom

    private func revealControls() {
        showControls()
        scheduleHideControls()
    }

    // MARK: tvOS transport UI

    private func buildTVTransport(safe: UILayoutGuide) {
        // Bottom scrim so white text/controls stay legible over bright video.
        let scrim = tvTransportScrim
        scrim.translatesAutoresizingMaskIntoConstraints = false
        scrim.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        controlsContainer.insertSubview(scrim, at: 0)

        // Focusable scrub bar: left/right seek ±10 s ONLY while it holds focus,
        // so the focus engine can move left/right between the control buttons
        // when the bar is not focused.
        tvScrub.translatesAutoresizingMaskIntoConstraints = false
        tvScrub.accessibilityLabel = loc.localized("player.scrubBar")
        // On a channel the bar spans its timeshift window (tune-in → live
        // edge) and every entry seeks inside it (`scrubSpanMs`); none before
        // the window exists (`seeksAllowed`), none during an opening
        // (`userSeeksAllowed`).
        tvScrub.onSeek = { [weak self] delta in
            guard let self else { return }
            let forward = delta >= 0
            guard self.seeks.skip(
                bySeconds: forward ? PlayerSkipConfig.intervalSeconds : -PlayerSkipConfig.intervalSeconds
            ) else { return }
            self.showSkipGlyph(forward: forward)
            self.scheduleHideControls()
        }
        tvScrub.onSelect = { [weak self] in self?.playPauseTapped() }
        // Siri Remote touch-surface slide: live label preview while sliding
        // (no engine thrash), single seek committed on release.
        tvScrub.onScrubPreview = { [weak self] progress in
            // Before `isScrubbing` is set: only the commit clears it. Before
            // `cancelPending` too: during an opening it would drop the resume
            // seek's settle target.
            guard let self, self.userSeeksAllowed else { return }
            self.isScrubbing = true
            self.seeks.cancelPending() // a live drag supersedes a queued skip
            self.hideControlsWorkItem?.cancel()
            let len = self.scrubSpanMs
            guard len > 0 else { return }
            let target = self.scrubTargetMs(progress: progress)
            self.writeTimeLabels(position: target, lengthMs: len)
            self.updateTVScrubPreview(progress: progress, targetMs: target)
        }
        tvScrub.onScrubCommit = { [weak self] progress in
            guard let self else { return }
            self.scrubPreview.isHidden = true
            let len = self.scrubSpanMs
            self.isScrubbing = false
            guard len > 0, self.userSeeksAllowed else {
                self.scheduleHideControls(); return
            }
            let target = self.scrubTargetMs(progress: progress)
            // Hold the bar/labels at the target; the periodic tick keeps
            // showing it (not the stale pre-seek currentMs) until VLC's
            // position actually reaches it — no snap-back flicker.
            self.seeks.hold(at: target)
            self.writeTimeLabels(position: target, lengthMs: len)
            self.updateScrubBar(progress: progress)
            self.userEngineSeek(ms: target)
            self.scheduleHideControls()
        }
        controlsContainer.addSubview(tvScrub)
        // A channel's programme bar and its two times, on the time labels'
        // row above the bar (a channel has no film clock; the bar itself is
        // the timeshift window).
        setupLiveRow()
        NSLayoutConstraint.activate([
            liveStartLabel.leadingAnchor.constraint(equalTo: tvScrub.leadingAnchor),
            liveStartLabel.centerYAnchor.constraint(equalTo: timeLabel.centerYAnchor),
            liveProgress.leadingAnchor.constraint(equalTo: liveStartLabel.trailingAnchor, constant: 20),
            liveProgress.trailingAnchor.constraint(equalTo: liveEndLabel.leadingAnchor, constant: -20),
            liveProgress.centerYAnchor.constraint(equalTo: timeLabel.centerYAnchor),
            liveEndLabel.trailingAnchor.constraint(equalTo: tvScrub.trailingAnchor),
            liveEndLabel.centerYAnchor.constraint(equalTo: timeLabel.centerYAnchor)
        ])
        // « EN DIRECT » after the channel's name (`applyLiveVisibility`
        // activates these on a channel only).
        tvLiveBadgeConstraints = [
            liveBadge.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 16),
            liveBadge.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            liveBadge.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -24)
        ]

        controlBar.translatesAutoresizingMaskIntoConstraints = false
        controlBar.axis = .horizontal
        controlBar.alignment = .center
        controlBar.spacing = 8
        controlsContainer.addSubview(controlBar)

        configureTV(tvPrevButton, "backward.end.fill", loc.localized("player.previousEpisode"))
        tvPrevButton.addTarget(self, action: #selector(prevEpisodeTapped), for: .primaryActionTriggered)
        configureTV(tvAudioButton, "waveform", loc.localized("player.audio"))
        tvAudioButton.addTarget(self, action: #selector(openAudioMenu), for: .primaryActionTriggered)
        configureTV(tvSubtitleButton, "captions.bubble", loc.localized("player.subtitles"))
        tvSubtitleButton.addTarget(self, action: #selector(openSubtitleMenu), for: .primaryActionTriggered)
        configureTV(tvNextButton, "forward.end.fill", loc.localized("player.nextEpisode"))
        tvNextButton.addTarget(self, action: #selector(nextEpisodeTapped), for: .primaryActionTriggered)

        // Same contract as the iOS transport row — see the note there.
        controlBar.addArrangedSubview(tvPrevButton)
        controlBar.addArrangedSubview(tvNextButton)
        // « Direct » after the channel buttons, behind the live edge only.
        controlBar.addArrangedSubview(liveReturnButton)
        refreshEpisodeButtons()
        controlBar.addArrangedSubview(tvAudioButton)
        controlBar.addArrangedSubview(tvSubtitleButton)
        configureTV(tvSpeedButton, "gauge.with.needle", loc.localized("player.speed"))
        tvSpeedButton.addTarget(self, action: #selector(openSpeedMenu), for: .primaryActionTriggered)
        controlBar.addArrangedSubview(tvSpeedButton)
        configureEpisodesButton()
        controlBar.addArrangedSubview(tvEpisodesButton)

        // Always-on chapter strip — horizontal, focusable. Hidden only until
        // chapters are fetched (or if the media has none).
        chapterScroll.translatesAutoresizingMaskIntoConstraints = false
        chapterScroll.showsHorizontalScrollIndicator = false
        chapterScroll.isHidden = true
        // Horizontal slack so the focus engine can scroll the first/last chip
        // inward — otherwise an edge chip's lift + ring is clipped by the
        // scroll frame. Top inset gives the upward lift room too.
        chapterScroll.contentInset = UIEdgeInsets(top: 8, left: 48, bottom: 0, right: 48)
        chapterStack.axis = .horizontal
        chapterStack.alignment = .top
        chapterStack.spacing = 18
        chapterStack.translatesAutoresizingMaskIntoConstraints = false
        chapterScroll.addSubview(chapterStack)
        controlsContainer.addSubview(chapterScroll)

        NSLayoutConstraint.activate([
            scrim.leadingAnchor.constraint(equalTo: controlsContainer.leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: controlsContainer.trailingAnchor),
            scrim.bottomAnchor.constraint(equalTo: controlsContainer.bottomAnchor),
            scrim.topAnchor.constraint(equalTo: tvScrub.topAnchor, constant: -56),

            timeLabel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 64),
            timeLabel.bottomAnchor.constraint(equalTo: tvScrub.topAnchor, constant: -14),
            durationLabel.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -64),
            durationLabel.bottomAnchor.constraint(equalTo: tvScrub.topAnchor, constant: -14),

            tvScrub.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 64),
            tvScrub.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -64),
            tvScrub.heightAnchor.constraint(equalToConstant: 24),
            tvScrub.bottomAnchor.constraint(equalTo: controlBar.topAnchor, constant: -28),

            controlBar.centerXAnchor.constraint(equalTo: controlsContainer.centerXAnchor),
            controlBar.bottomAnchor.constraint(equalTo: chapterScroll.topAnchor, constant: -20),

            chapterScroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 64),
            chapterScroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -64),
            chapterScroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -28),
            chapterStack.topAnchor.constraint(equalTo: chapterScroll.contentLayoutGuide.topAnchor),
            chapterStack.bottomAnchor.constraint(equalTo: chapterScroll.contentLayoutGuide.bottomAnchor),
            chapterStack.leadingAnchor.constraint(equalTo: chapterScroll.contentLayoutGuide.leadingAnchor),
            chapterStack.trailingAnchor.constraint(equalTo: chapterScroll.contentLayoutGuide.trailingAnchor),
            // Pin to the chip's intrinsic 150pt, NOT the animating frame height
            // (40↔178) — tying 150pt chips to a 40pt frame floods Auto Layout.
            chapterStack.heightAnchor.constraint(equalToConstant: 150)
        ])
        let ch = chapterScroll.heightAnchor.constraint(equalToConstant: 0)
        ch.isActive = true
        chapterHeightConstraint = ch

        controlsContainer.addLayoutGuide(chapterGuide)
        chapterGuide.isEnabled = false
        // Chapters wider than the row leave it no width.
        let guideLeading = chapterGuide.leadingAnchor.constraint(equalTo: chapterStack.trailingAnchor)
        guideLeading.priority = .defaultLow
        NSLayoutConstraint.activate([
            guideLeading,
            chapterGuide.leadingAnchor.constraint(lessThanOrEqualTo: chapterScroll.trailingAnchor),
            chapterGuide.trailingAnchor.constraint(equalTo: chapterScroll.trailingAnchor),
            chapterGuide.topAnchor.constraint(equalTo: chapterScroll.topAnchor),
            chapterGuide.bottomAnchor.constraint(equalTo: chapterScroll.bottomAnchor)
        ])

        // « Chaînes » (a channel only, `showLiveChannels`): the first row above
        // the control bar, over the programme row (`tvScrub`'s, unfocusable on
        // a channel). Hidden, it is out of the focus map and moves nothing.
        channelStrip.isHidden = true
        channelStrip.onPick = { [weak self] id in
            guard let self, let channel = self.liveChannel(id) else { return }
            self.pickChannel(channel)
        }
        controlsContainer.addSubview(channelStrip)
        controlsContainer.addLayoutGuide(channelStripGuide)
        channelStripGuide.isEnabled = false
        NSLayoutConstraint.activate([
            // Cards start at the page margin (64): 16 + the strip's 48 inset.
            channelStrip.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            channelStrip.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            channelStrip.heightAnchor.constraint(equalToConstant: TVLiveChannelStrip.height),
            channelStrip.bottomAnchor.constraint(equalTo: tvScrub.topAnchor, constant: -36),
            channelStripGuide.leadingAnchor.constraint(equalTo: channelStrip.leadingAnchor),
            channelStripGuide.trailingAnchor.constraint(equalTo: channelStrip.trailingAnchor),
            channelStripGuide.topAnchor.constraint(equalTo: channelStrip.bottomAnchor),
            channelStripGuide.bottomAnchor.constraint(equalTo: controlBar.topAnchor)
        ])

        // Trickplay preview floats above the scrub bar, tracking the position.
        let previewCenterX = scrubPreview.centerXAnchor.constraint(equalTo: tvScrub.leadingAnchor)
        scrubPreviewCenterX = previewCenterX
        NSLayoutConstraint.activate([
            scrubPreview.widthAnchor.constraint(equalToConstant: 320),
            scrubPreview.heightAnchor.constraint(equalToConstant: 180),
            scrubPreview.bottomAnchor.constraint(equalTo: timeLabel.topAnchor, constant: -16),
            previewCenterX
        ])

        buildInfoPanel(safe: safe)
    }

    /// Top settings strip (speed / audio / subtitles / delays / stats) —
    /// opened by swiping down on the Siri Remote while the HUD is hidden,
    /// closed by Menu. Mirrors the tvOS system player's (`AVPlayerViewController`)
    /// info panel convention.
    private func buildInfoPanel(safe: UILayoutGuide) {
        infoPanel.translatesAutoresizingMaskIntoConstraints = false
        infoPanel.isHidden = true
        infoPanel.alpha = 0
        view.addSubview(infoPanel)

        infoPanelStack.translatesAutoresizingMaskIntoConstraints = false
        infoPanelStack.axis = .horizontal
        infoPanelStack.alignment = .center
        infoPanelStack.spacing = 12
        infoPanelScroll.translatesAutoresizingMaskIntoConstraints = false
        infoPanelScroll.showsHorizontalScrollIndicator = false
        // The focused entry's lift must not be cut by the scroll's frame.
        infoPanelScroll.clipsToBounds = false
        infoPanelScroll.addSubview(infoPanelStack)
        infoPanel.contentView.addSubview(infoPanelScroll)

        let entries: [(String, String, Selector)] = [
            ("gauge.with.needle", "player.speed", #selector(openSpeedMenu)),
            ("waveform", "player.audio", #selector(openAudioMenu)),
            ("captions.bubble", "player.subtitles", #selector(openSubtitleMenu)),
            ("waveform.badge.minus", "player.audioDelay", #selector(openAudioDelayMenu)),
            ("captions.bubble.fill", "player.subtitleDelay", #selector(openSubtitleDelayMenu)),
            ("chart.xyaxis.line", "player.stats", #selector(toggleStats))
        ]
        for (symbol, key, action) in entries {
            let b = UIButton(type: .system)
            var cfg = UIButton.Configuration.plain()
            cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold))
            cfg.title = loc.localized(key)
            cfg.imagePadding = 10
            cfg.baseForegroundColor = .white
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20)
            b.configuration = cfg
            b.addTarget(self, action: action, for: .primaryActionTriggered)
            infoPanelStack.addArrangedSubview(b)
            if action == #selector(openSpeedMenu) { infoPanelSpeedButton = b }
        }
        // A channel's star, LAST: the panel's focus still lands on its first
        // entry. Shown on a channel with a star only (`applyLiveVisibility`),
        // titled by `renderFavourite`.
        infoPanelFavouriteButton.addTarget(self, action: #selector(favouriteTapped), for: .primaryActionTriggered)
        infoPanelFavouriteButton.isHidden = true
        infoPanelStack.addArrangedSubview(infoPanelFavouriteButton)
        renderFavourite()

        NSLayoutConstraint.activate([
            infoPanel.topAnchor.constraint(equalTo: view.topAnchor),
            infoPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            infoPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            infoPanelScroll.leadingAnchor.constraint(equalTo: infoPanel.contentView.leadingAnchor),
            infoPanelScroll.trailingAnchor.constraint(equalTo: infoPanel.contentView.trailingAnchor),
            infoPanelScroll.topAnchor.constraint(equalTo: safe.topAnchor, constant: 24),
            infoPanelScroll.bottomAnchor.constraint(equalTo: infoPanel.bottomAnchor, constant: -32)
        ] + infoPanelRowConstraints())
    }

    /// The row inside its scroll: the content is the screen's width while
    /// the row fits (row centred, as before), else the row plus a margin at
    /// each end — the focus engine then scrolls the focused entry into view.
    private func infoPanelRowConstraints() -> [NSLayoutConstraint] {
        let content = infoPanelScroll.contentLayoutGuide
        let frame = infoPanelScroll.frameLayoutGuide
        let margin = Self.infoPanelSideMargin
        let fitsScreen = content.widthAnchor.constraint(equalTo: frame.widthAnchor)
        fitsScreen.priority = .defaultLow
        return [
            infoPanelStack.topAnchor.constraint(equalTo: content.topAnchor),
            infoPanelStack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            infoPanelStack.heightAnchor.constraint(equalTo: frame.heightAnchor),
            infoPanelStack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            content.widthAnchor.constraint(greaterThanOrEqualTo: frame.widthAnchor),
            content.widthAnchor.constraint(greaterThanOrEqualTo: infoPanelStack.widthAnchor, constant: 2 * margin),
            fitsScreen
        ]
    }

    /// Menu button target (press gesture recognizer). Routes to `handleMenu`.
    @objc private func handleMenuPress() { handleMenu() }

    /// Menu button — peels one layer at a time (matches the system
    /// `AVPlayerViewController`): info panel up → close it; HUD visible → hide
    /// it (and cancel the auto-hide timer); **bare video → exit the player**.
    ///
    /// Called from BOTH the press gesture recognizer AND `pressesBegan`, because
    /// tvOS routes the Menu press to different responders depending on focus:
    /// while a control holds focus (HUD visible) the recognizer wins over the
    /// system's default modal-dismiss; while the HUD is hidden no control is
    /// focused and `pressesBegan` is the only path that fires (see the note on
    /// `handleRemotePlayPause`). A single physical press can reach both within
    /// the same event, so `lastMenuHandledAt` debounces the duplicate.
    ///
    /// Keyed on `controlsContainer.alpha` (the VISUAL truth) — NOT the
    /// `controlsVisible` flag, which can disagree with what's on screen and was
    /// the source of the "Menu re-opens the HUD instead of quitting" loop.
    private func handleMenu() {
        // « Quitter la séance ? » is up: the alert owns Menu (its « Annuler »
        // is the cancel action), and a peel firing behind it would reach the
        // bare-video branch below and ask a second time.
        guard leaveConfirmationAlert == nil else { return }
        let now = Date()
        if now.timeIntervalSince(lastMenuHandledAt) < 0.2 { return }
        lastMenuHandledAt = now
        #if os(tvOS)
        if optionPanel != nil {
            endPicker()
            return
        }
        #endif
        if infoPanelVisible {
            setInfoPanelVisible(false)
        } else if episodePanelOpen {
            closeEpisodePanel()
        } else if channelsSurfaceOpen {
            // The « Chaînes » strip peels before the HUD it sits in.
            closeChannelsSurface()
        } else if controlsContainer.alpha > 0 {
            hideControlsWorkItem?.cancel()
            hideControlsImmediately()
        } else {
            closePlayer(.user)
        }
    }

    @objc private func handleInfoPanelSwipe() {
        // HUD up → the focus engine owns down-swipes; a picker up → ignore.
        // The end-of-series card needs its own clause rather than riding the
        // alpha test: it HIDES the HUD on the way in, so `alpha == 0` holds and
        // a swipe would open the panel on top of the card.
        guard !infoPanelVisible, controlsContainer.alpha == 0, !pickerPresented else { return }
        #if os(tvOS)
        guard endOfSeriesCard == nil, optionPanel == nil else { return }
        #endif
        setInfoPanelVisible(true)
    }

    private func setInfoPanelVisible(_ visible: Bool) {
        infoPanelVisible = visible
        if visible {
            infoPanel.isHidden = false
            UIView.animate(withDuration: 0.25) { self.infoPanel.alpha = 1 }
        } else {
            UIView.animate(withDuration: 0.2) { self.infoPanel.alpha = 0 } completion: { _ in
                if !self.infoPanelVisible { self.infoPanel.isHidden = true }
            }
        }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func configureTV(_ b: UIButton, _ symbol: String, _ accessibility: String) {
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .semibold))
        cfg.baseForegroundColor = .white
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 24, bottom: 14, trailing: 24)
        b.configuration = cfg
        b.accessibilityLabel = accessibility
        b.translatesAutoresizingMaskIntoConstraints = false
    }
    #endif

    // MARK: - Chapter strip (shared)

    /// Fetches Jellyfin chapter metadata (name + start time + thumbnail) and
    /// builds the always-on chapter strip. Jellyfin's chapter list is richer
    /// than VLC's embedded titles and exposes thumbnails.
    private func fetchChapters() {
        chapterFetchTask?.cancel()
        chapterThumbTasks.forEach { $0.cancel() }
        chapterThumbTasks = []
        // The parked closure indexes into `chapterStack.arrangedSubviews`, which
        // this method is the only thing that rebuilds — so this is where a stale
        // queue must be dropped, NOT in `beginOpenLoading()`. Only the two
        // media-SWAP paths (`startPlayback`, `navigateToEpisode`) come through
        // here; the error-retry and wake re-resolve paths also call
        // `beginOpenLoading()` but reuse these very chips, so clearing there
        // would strand them on their icon placeholders for the rest of the
        // session with nothing to re-queue the fetch.
        pendingChapterThumbnails = nil
        chapterStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        chapterStartTicks = []
        #if os(iOS)
        chapterTitles = []
        // A new media (episode navigation) may have no chapters: drop the block now.
        if layoutMode == .tabletop { applyLayoutMode(force: true) }
        #endif
        selectedChapterIndex = nil
        #if os(tvOS)
        tvScrub.setChapterMarks([])
        contextArtworkTask?.cancel()
        contextArtwork.image = nil
        contextArtworkWidth?.constant = 0
        contextArtworkGap?.constant = 0
        contextLabel.text = nil
        contextLabel.isHidden = true
        contextLabelGap?.constant = 0
        #endif
        chapterScroll.isHidden = true
        #if os(tvOS)
        refreshChapterGuide()
        #endif
        chapterHeightConstraint?.constant = 0
        trickplay.reset()
        scrubPreview.isHidden = true
        // A channel has no chapters, no trickplay and no series to name.
        guard !isLive else { return }
        let client = apiClient, builder = imageBuilder, uid = userId
        let id = itemId
        let token = info.authToken
        let mediaSourceId = info.mediaSourceId
        chapterFetchTask = Task { @MainActor [weak self] in
            guard let item = try? await client.getItem(userId: uid, itemId: id),
                  !Task.isCancelled, let self else { return }
            // Same fetch feeds the trickplay manifest — no extra API call.
            self.trickplay.configure(item: item, itemId: id, mediaSourceId: mediaSourceId,
                                     token: token, imageBuilder: builder)
            // Reused by `showEndOfSeriesOverlay` so the end-of-series card
            // doesn't re-fetch this item just for its series name.
            self.resolvedSeriesName = item.seriesName ?? item.name
            self.resolvedIsEpisode = item.type == .episode
            #if os(tvOS)
            self.applyHUDContext(item: item, builder: builder, token: token)
            #else
            self.tabletopItemBase = [item.productionYear.map(String.init),
                                     item.runTimeTicks.map { self.loc.runtime(minutes: $0.jellyfinMinutes) }]
                .compactMap { $0 }
            self.refreshTabletopValues()
            #endif
            guard let chapters = item.chapters, chapters.count > 1 else { return }
            self.chapterStartTicks = chapters.map { $0.startPositionTicks ?? 0 }
            #if os(iOS)
            self.chapterTitles = chapters.enumerated().map { index, chapter in
                ChapterChip.chapterTitle(chapter.name, index: index, loc: self.loc)
            }
            #endif
            for (i, ch) in chapters.enumerated() {
                let startSec = Double(ch.startPositionTicks ?? 0) / 10_000_000
                let chip = ChapterChip.make(index: i, title: ChapterChip.chapterTitle(ch.name, index: i, loc: self.loc),
                                            time: PlayerTimeFormat.ms(Int32(startSec * 1000)), loc: self.loc)
                chip.addTarget(self, action: #selector(self.chapterChipTapped(_:)), for: .primaryActionTriggered)
                self.chapterStack.addArrangedSubview(chip)
            }
            #if os(tvOS)
            self.chapterHeightConstraint?.constant = self.chapterPeekHeight
            #else
            // Table mode: the Chapters block appears now.
            if self.layoutMode == .tabletop { self.applyLayoutMode(force: true) }
            self.chapterHeightConstraint?.constant = 150
            #endif
            self.chapterScroll.isHidden = false
            #if os(tvOS)
            self.refreshChapterMarks()
            self.refreshChapterGuide()
            #endif
            self.view.layoutIfNeeded()
            // The strip itself is already on screen with icon placeholders; the
            // thumbnails are pure garnish, so they must NOT compete with the
            // stream's own bytes. `fetchChapters` runs from `startPlayback`, i.e.
            // exactly while libVLC is opening — firing one request per chapter
            // there put ~30 image GETs against the origin during the open window,
            // which on a self-hosted / reverse-proxied server is time-to-first-
            // frame the user waits through. Deferred until a demuxer provably
            // exists (`noteMediaOpened`), or run straight away when chapters
            // resolve after the media already opened.
            let startThumbnails: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                for (i, ch) in chapters.enumerated() {
                    guard let tag = ch.imageTag, !tag.isEmpty else { continue }
                    let url = builder.chapterImageURL(itemId: id, imageIndex: i, tag: tag, maxWidth: 320)
                    let thumbTask = Task { @MainActor [weak self] in
                        guard let data = await Self.loadImage(url: url, token: token),
                              !Task.isCancelled,
                              let img = UIImage(data: data), let self,
                              i < self.chapterStack.arrangedSubviews.count,
                              let chip = self.chapterStack.arrangedSubviews[i] as? ChapterChip else { return }
                        let iv = chip.thumbnailView
                        iv.image = img
                        iv.contentMode = .scaleAspectFill
                    }
                    self.chapterThumbTasks.append(thumbTask)
                }
            }
            if self.mediaConfirmedOpen {
                startThumbnails()
            } else {
                self.pendingChapterThumbnails = startThumbnails
            }
        }
    }

    #if os(tvOS)
    /// Fills the HUD's context line and poster from the item the chapter fetch
    /// resolved. Both halves degrade independently: a movie has no series line
    /// and simply gets none, and a poster that fails to load leaves the title
    /// exactly where it sits with no artwork.
    private func applyHUDContext(item: BaseItemDto, builder: ImageURLBuilder, token: String?) {
        var parts: [String] = []
        if let series = item.seriesName, !series.isEmpty { parts.append(series) }
        if let season = item.parentIndexNumber, let episode = item.indexNumber {
            parts.append("S\(season)E\(episode)")
        }
        let context = parts.joined(separator: " · ")
        contextLabel.text = context
        contextLabel.isHidden = context.isEmpty
        contextLabelGap?.constant = context.isEmpty ? 0 : 4

        // The poster of the SERIES where there is one — an episode's own
        // primary image is its still, which the chapter strip already shows and
        // which says nothing about what is playing.
        let artworkId = item.seriesID ?? item.id
        guard let artworkId else { return }
        let tag = item.seriesID != nil ? item.seriesPrimaryImageTag : item.primaryImageTagValue
        // `posterURL`, like every card: Nuke keys on the URL, so another width
        // would download again a poster the grid has already cached.
        let url = builder.posterURL(itemId: artworkId, tag: tag)
        contextArtworkTask?.cancel()
        contextArtworkTask = Task { @MainActor [weak self] in
            guard let data = await Self.loadImage(url: url, token: token),
                  !Task.isCancelled, let image = UIImage(data: data), let self else { return }
            self.contextArtwork.image = image
            self.contextArtworkWidth?.constant = 84
            self.contextArtworkGap?.constant = 20
            self.view.layoutIfNeeded()
        }
    }

    /// Projects the chapter boundaries onto the scrub bar, once both they and
    /// the runtime are known. A no-op until then, and idempotent — the bar
    /// itself discards an unchanged set.
    private func refreshChapterMarks() {
        guard !chapterStartTicks.isEmpty, lengthMs > 0 else { return }
        let lengthTicks = Double(lengthMs) * 10_000
        tvScrub.setChapterMarks(chapterStartTicks.map { Float(Double($0) / lengthTicks) })
    }
    #endif

    @objc private func chapterChipTapped(_ sender: UIButton) {
        let i = sender.tag
        guard i < chapterStartTicks.count else { return }
        let targetMs = Int32(clamping: chapterStartTicks[i] / 10_000)
        // Coalesces rapid chapter taps too; refused during an opening.
        guard seeks.accumulate(toAbsoluteMs: targetMs) else { return }
        showSkipHUD(PlayerTimeFormat.ms(targetMs))
        scheduleHideControls()
    }

    /// Downloads one chapter thumbnail, token in the Authorization header only:
    /// the image endpoint is anonymous anyway, and a token in the URL only
    /// reached reverse-proxy logs and made the cache key change with it.
    nonisolated private static func loadImage(url: URL, token: String?) async -> Data? {
        let authed = url
        guard let data = await AuthenticatedImageFetch.data(from: authed, token: token) else {
            #if DEBUG
            logger.debug("CINEMAX-CHAPTERIMG ▸ request failed \(redactedURL(authed))")
            #endif
            return nil
        }
        #if DEBUG
        logger.debug("CINEMAX-CHAPTERIMG ▸ ok bytes=\(data.count) \(redactedURL(authed))")
        #endif
        return data
    }

    // MARK: - Center / skip glyph (shared)

    /// Brief native-style center glyph when play/pause toggles.
    private func flashCenterGlyph(playing: Bool) {
        centerGlyphHide?.cancel()
        centerGlyph.image = UIImage(
            systemName: playing ? "play.fill" : "pause.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 52, weight: .bold)
        )
        centerGlyph.alpha = 1
        centerGlyph.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
        UIView.animate(withDuration: 0.2) { self.centerGlyph.transform = .identity }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.35) { self?.centerGlyph.alpha = 0 }
        }
        centerGlyphHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// `duration` defaults to the chapter-jump flash; error feedback passes a
    /// longer dwell so a sentence is actually readable.
    private func showSkipHUD(_ text: String, duration: TimeInterval = 0.9) {
        skipHUDHide?.cancel()
        skipHUD.text = text
        skipHUD.alpha = 1
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.3) { self?.skipHUD.alpha = 0 }
        }
        skipHUDHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// The player's own toast: a glyph, a title and a wrapped sentence, above
    /// the centre, auto-hidden after `duration`. Announced to VoiceOver, since
    /// the view itself is non-interactive and would otherwise never be read.
    private func showNotice(symbol: String, title: String, message: String, duration: TimeInterval = 6) {
        noticeHide?.cancel()
        noticeGlyph.image = UIImage(systemName: symbol)
        noticeTitle.text = title
        noticeMessage.text = message
        UIView.animate(withDuration: 0.2) { self.noticeView.alpha = 1 }
        UIAccessibility.post(notification: .announcement, argument: "\(title). \(message)")
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.3) { self?.noticeView.alpha = 0 }
        }
        noticeHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// Native-style ±N s indicator (N = `PlayerSkipConfig.intervalSeconds`),
    /// briefly flashed with a small bounce.
    private func showSkipGlyph(forward: Bool) {
        skipGlyphHide?.cancel()
        skipGlyph.image = UIImage(
            systemName: forward ? PlayerSkipConfig.forwardSymbol : PlayerSkipConfig.backwardSymbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 64, weight: .semibold)
        )
        skipGlyph.alpha = 1
        skipGlyph.transform = CGAffineTransform(scaleX: 0.82, y: 0.82)
        UIView.animate(withDuration: 0.18) { self.skipGlyph.transform = .identity }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.3) { self?.skipGlyph.alpha = 0 }
        }
        skipGlyphHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
    }

    @objc private func prevEpisodeTapped() {
        if isLive { zapLive(forward: false) } else if let p = previousEpisode { navigateToEpisode(p) }
    }
    @objc private func nextEpisodeTapped() {
        if isLive { zapLive(forward: true) } else if let n = nextEpisode { navigateToEpisode(n) }
    }

    /// Syncs the prev/next episode buttons with the CURRENT neighbours.
    ///
    /// Must be called after every write to `previousEpisode`/`nextEpisode` —
    /// `navigateToEpisode` is the only other one. Visibility rides `isHidden`
    /// rather than stack membership so the buttons can come back: a `UIStackView`
    /// drops a hidden arranged subview from the layout (and, on tvOS, from the
    /// focus chain), which is exactly the wanted behaviour, whereas re-adding a
    /// removed view would also have to re-establish its position in the row.
    private func refreshEpisodeButtons() {
        #if os(iOS)
        prevButton.isHidden = previousEpisode == nil
        nextButton.isHidden = nextEpisode == nil
        // The row just changed how many buttons it carries; re-fit it.
        layoutTransportRow()
        #else
        let prevHidden = previousEpisode == nil
        let nextHidden = nextEpisode == nil
        // Hiding the button the user just clicked drops it out of the focus
        // chain with nothing focused; ask the engine to re-home focus onto a
        // sibling instead of leaving the control bar unreachable.
        let episodesHidden = episodePanelTarget == nil
        let losesFocus = (prevHidden && tvPrevButton.isFocused)
            || (nextHidden && tvNextButton.isFocused)
            || (episodesHidden && tvEpisodesButton.isFocused)
        tvPrevButton.isHidden = prevHidden
        tvNextButton.isHidden = nextHidden
        tvEpisodesButton.isHidden = episodesHidden
        if losesFocus {
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
        #endif
    }

    #if os(iOS)
    /// Fits the transport row inside the safe area, minus a 16 pt margin on
    /// each side — the arithmetic is `TransportRowFit`.
    ///
    /// `transportRow` carries only a centre-X and a bottom constraint, so the
    /// `UIStackView` takes its intrinsic width — and as soon as an episode has
    /// a neighbour on BOTH sides it holds five buttons (61 + 70 + 75 + 70 + 61
    /// pt, measured): 434 pt at the 24 pt spacing, on an iPhone 17's 402, i.e.
    /// ⏮ framed at [-16, 46] and ⏭ at [357, 418], both cut by the screen edges.
    /// Four buttons fit, which is why a film never showed it.
    ///
    /// Spacing yields first, then a uniform scale — never a width constraint,
    /// which could only be met by compressing buttons sized by their glyph,
    /// i.e. by breaking on a narrow window. A transform is honoured by
    /// hit-testing, so a scaled button is tappable exactly where it is drawn.
    /// Re-run on every layout pass: rotation and iPad resizing change the width.
    private func layoutTransportRow() {
        // Table mode: the blocks fix their own widths; PR #281's refit (spacing,
        // then scale) would fight them.
        guard layoutMode == .regular else {
            if transportRow.transform != .identity { transportRow.transform = .identity }
            return
        }
        let widths = transportRow.arrangedSubviews.filter { !$0.isHidden }.map(\.intrinsicContentSize.width)
        let insets = view.safeAreaInsets
        let available = view.bounds.width - insets.left - insets.right - 2 * TransportRowFit.edgeMargin
        let fit = TransportRowFit.fit(buttonWidths: widths, availableWidth: available)
        if transportRow.spacing != fit.spacing { transportRow.spacing = fit.spacing }
        let scale = CGAffineTransform(scaleX: fit.scale, y: fit.scale)
        if transportRow.transform != scale { transportRow.transform = scale }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applySideColumnReach()
        applyWindowControlsInset()
        layoutTransportRow()
        if layoutMode == .tabletop { updateMirror() }
    }

    /// See `SideColumnReach`: on the iPhone Duo closed in landscape, the HUD row
    /// away from the camera runs into the one-sided status column.
    private func applySideColumnReach() {
        guard layoutMode == .regular, let c = sideReachConstraints else { return }
        let insets = view.safeAreaInsets
        let reach = SideColumnReach.reach(leftInset: insets.left, rightInset: insets.right,
                                          isLandscape: view.bounds.width > view.bounds.height)
        let values: [(NSLayoutConstraint, CGFloat)] = [
            (c.closeTrailing, -12 + reach.topTrailing),
            (c.sliderLeading, 24 - reach.bottomLeading),
            (c.timeLeading, 24 - reach.bottomLeading),
            (c.chapterLeading, 16 - reach.bottomLeading),
            (c.chapterTrailing, -16 + reach.topTrailing)
        ]
        for (constraint, value) in values where constraint.constant != value { constraint.constant = value }
    }

    /// How far the iPad's window buttons push the title beyond its usual margin:
    /// the safe area does not count them. Zero on an iPhone, and in full screen,
    /// where the region only clears the screen's rounded corner (9 pt, which
    /// the margin already does).
    private var windowControlsInset: CGFloat {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return 0 }
        let corner = view.directionalEdgeInsets(for: .safeArea(cornerAdaptation: .horizontal)).leading
            - view.directionalEdgeInsets(for: .safeArea()).leading
        return max(0, corner + 8 - Self.titleLeading)
    }

    /// The title clears the window buttons: beside them in a wide window, under
    /// the cluster in a narrow one, which has no room left between the two (A35).
    private func applyWindowControlsInset() {
        let inset = windowControlsInset
        if layoutMode == .regular, let stacked = regularTitleStacked,
           stacked != LiveTitlePlacement.stacksBelowCluster(isLive: isLive, viewWidth: view.bounds.width,
                                                           windowControlsInset: inset) {
            applyLayoutMode(size: view.bounds.size)
        }
        let leading = Self.titleLeading + (regularTitleStacked == true ? 0 : inset)
        if titleLeadingConstraint?.constant != leading { titleLeadingConstraint?.constant = leading }
    }

    // MARK: - Table mode (iPhone Duo half-folded, portrait)

    private func setupTabletopBackdrop() {
        tabletopBackdrop.translatesAutoresizingMaskIntoConstraints = false
        tabletopBackdrop.backgroundColor = .black
        tabletopBackdrop.isHidden = true
        view.insertSubview(tabletopBackdrop, belowSubview: videoView)
        haloVeil.translatesAutoresizingMaskIntoConstraints = false
        haloVeil.isHidden = true
        view.insertSubview(haloVeil, aboveSubview: videoView)   // below the HUD, added later
        subtitleOverlay.translatesAutoresizingMaskIntoConstraints = false
        subtitleOverlay.isUserInteractionEnabled = false
        view.insertSubview(subtitleOverlay, aboveSubview: videoView)
        NSLayoutConstraint.activate([
            subtitleOverlay.leadingAnchor.constraint(equalTo: videoView.leadingAnchor),
            subtitleOverlay.trailingAnchor.constraint(equalTo: videoView.trailingAnchor),
            subtitleOverlay.topAnchor.constraint(equalTo: videoView.topAnchor),
            subtitleOverlay.bottomAnchor.constraint(equalTo: videoView.bottomAnchor),
            tabletopBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabletopBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabletopBackdrop.topAnchor.constraint(equalTo: view.centerYAnchor),
            tabletopBackdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            haloVeil.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            haloVeil.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            haloVeil.topAnchor.constraint(equalTo: view.centerYAnchor),
            haloVeil.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    /// Added LAST in `viewDidLoad`: a first callback carrying a real status
    /// builds the deck's constraints, which need every HUD view in place.
    private func installHingeObserver() {
        #if !NO_HINGE_API
        if #available(iOS 27.1, *) {
            view.addInteraction(UIHingeInteraction { [weak self] _, update in
                self?.hingeChanged(update.hinge.map { HingeReading($0.status) })
            })
        }
        #endif
    }

    private func setupDeckTint() {
        deckTint.translatesAutoresizingMaskIntoConstraints = false
        deckTint.backgroundColor = UIColor.white.withAlphaComponent(0.04)
        deckTint.isUserInteractionEnabled = false
        deckTint.isHidden = true
        controlsContainer.insertSubview(deckTint, at: 0)
        NSLayoutConstraint.activate([
            deckTint.leadingAnchor.constraint(equalTo: controlsContainer.leadingAnchor),
            deckTint.trailingAnchor.constraint(equalTo: controlsContainer.trailingAnchor),
            deckTint.topAnchor.constraint(equalTo: controlsContainer.centerYAnchor),
            deckTint.bottomAnchor.constraint(equalTo: controlsContainer.bottomAnchor)
        ])
    }

    private func hingeChanged(_ update: HingeReading?) {
        hingeReading = PlayerPostureLayout.reading(previous: hingeReading, update: update)
        applyLayoutMode()
    }

    /// The single entry into the two layouts. Idempotent: called by the hinge,
    /// by size transitions (rotation, window resize) with the TARGET size, on
    /// appearance, and with `force` when the deck's contents change.
    private func applyLayoutMode(size: CGSize? = nil, force: Bool = false) {
        // The simulation is an iPhone's: on an iPad it stretched the deck over
        // 1032 pt (recette 2026-10-08, M4-18) — the Réglages row is hidden there too.
        let hinge = PlayerPostureLayout.effectiveHinge(
            hingeReading,
            simulateTabletop: UIDevice.current.userInterfaceIdiom == .phone
                && UserDefaults.standard.bool(forKey: SettingsKey.debugSimulateTabletop))
        let mode = PlayerPostureLayout.mode(hinge: hinge, viewSize: size ?? view.bounds.size)
        // A channel's title moves under the cluster in a narrow window: a
        // rotation inside the regular mode rebuilds the set when that flips.
        let titleFlips = mode == .regular && regularTitleStacked != LiveTitlePlacement.stacksBelowCluster(
            isLive: isLive, viewWidth: (size ?? view.bounds.size).width, windowControlsInset: windowControlsInset)
        guard force || mode != layoutMode || titleFlips else { return }
        // Never under a finger on the slider: the swap moves and resizes it,
        // and re-arming the auto-hide would fade the HUD mid-drag.
        // `scrubberDone` applies it.
        if isScrubbing {
            layoutModePending = true
            return
        }
        layoutModePending = false
        layoutMode = mode
        refreshOpeningLoaderYield()
        // The first open hid the HUD before the mode was known: in table mode
        // the deck shows for its 4 s, as it always did.
        if openingHidHUDBeforeMode {
            openingHidHUDBeforeMode = false
            if !OpeningLoaderPolicy.startsWithHUDHidden(
                withScreen: true, voiceOverRunning: UIAccessibility.isVoiceOverRunning, tableMode: isTableMode) {
                openingHidHUD = false
                showControls()
                scheduleHideControls()
            }
        }
        let tabletop = mode == .tabletop
        NSLayoutConstraint.deactivate(regularHUDConstraints + tabletopHUDConstraints)
        videoAreaBottom?.isActive = false
        let areaBottom = videoArea.bottomAnchor.constraint(equalTo: tabletop ? view.centerYAnchor : view.bottomAnchor)
        areaBottom.isActive = true
        videoAreaBottom = areaBottom
        if tabletop {
            // The hidden title keeps its usual place in table mode.
            titleTopConstraint?.isActive = true
            tabletopHUDConstraints = makeTabletopHUDConstraints()
            NSLayoutConstraint.activate(tabletopHUDConstraints)
        } else {
            regularHUDConstraints = makeRegularHUDConstraints(size: size ?? view.bounds.size)
            NSLayoutConstraint.activate(regularHUDConstraints)
        }
        tabletopBackdrop.isHidden = !tabletop
        deckTint.isHidden = !tabletop
        // Hardware-keyboard shortcuts only outside table mode (see
        // `canBecomeFirstResponder`).
        if tabletop { resignFirstResponder() } else if view.window != nil { becomeFirstResponder() }
        // No 45 % veil over the upper screen's picture: the deck has its own ground.
        controlsContainer.backgroundColor = tabletop ? .clear : .black.withAlphaComponent(0.45)
        applyHUDStyle()
        statsPanel.setTwoColumns(tabletop)
        if statsVisible { refreshStats() }
        clearSkipButton(over: 0)
        placeCornerPrompts(over: 0)
        // An open « Chaînes » panel follows: the deck in table mode, the side
        // or the lower part otherwise.
        placeChannelsPanel(size: size)
        if size == nil { UIView.animate(withDuration: 0.3) { self.view.layoutIfNeeded() } }
        updateMirror()
        if tabletop {
            // First thumbnail once the picture sits in its new frame.
            DispatchQueue.main.async { [weak self] in self?.refreshTabletopThumbnail() }
        }
        if PlayerPostureLayout.revealsOnModeChange(mode: mode, locked: hudLocked, visible: controlsVisible) {
            showControls()
        } else if controlsVisible {
            scheduleHideControls()
        }
    }

    /// The picture's aspect, from the playing video track (nil before it is known).
    private var videoAspect: CGFloat? {
        guard let track = player.videoTracks.first(where: { $0.isSelected }) ?? player.videoTracks.first,
              let width = track.width, let height = track.height, width > 0, height > 0 else { return nil }
        return CGFloat(width) / CGFloat(height)
    }

    /// The halo follows the upper half's size and the track's aspect.
    private func updateMirror() {
        let tabletop = layoutMode == .tabletop
        haloVeil.isHidden = !tabletop
        // Subtitles must never be mirrored (illegible). Lifted out when found;
        // one left inside the mirror (not lifted) switches the mirror off.
        let subtitlesClear = !tabletop || liftSubtitlesOutOfMirror()
        videoView.setMirror(enabled: tabletop && subtitlesClear,
                            pictureHeight: TabletopHalo.pictureHeight(viewSize: videoView.bounds.size,
                                                                      videoAspect: videoAspect),
                            gapBelowFold: 24)
    }

    /// Moves libVLC's subtitle view from inside the mirrored `videoView` to
    /// `subtitleOverlay` (same frame, so its regions land where they did).
    /// Returns false only when one is still inside the mirror. libVLC builds
    /// the view with the video output, after the mode switch: the second tick
    /// retries while in table mode.
    private func liftSubtitlesOutOfMirror() -> Bool {
        guard let subtitles = TabletopHalo.subtitleView(in: videoView) else { return true }
        subtitles.removeFromSuperview()
        subtitles.frame = subtitleOverlay.bounds
        subtitles.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        subtitleOverlay.addSubview(subtitles)
        return TabletopHalo.subtitleView(in: videoView) == nil
    }

    /// Never before the current media has shown a frame (`hasValidTime`): at
    /// an episode change the deck kept the PREVIOUS episode's picture for up to
    /// ≈ 12 s — the layout refresh retook it from the old frame, and the next
    /// periodic retake is 10 ticks away (recette 2026-10-08, M4-13).
    /// `onEngineTimeChanged` takes the first one.
    private func refreshTabletopThumbnail() {
        guard layoutMode == .tabletop, hasValidTime else { return }
        tabletopThumbnail = TabletopHalo.thumbnail(of: videoView, videoAspect: videoAspect)
        refreshTabletopValues()
    }

    /// The deck: lower half, 18 pt margins, rows 10 pt apart — film bar (66) ·
    /// playback (the rest) · scrub (58) · settings (86).
    private func makeTabletopHUDConstraints() -> [NSLayoutConstraint] {
        let safe = view.safeAreaLayoutGuide
        let top = controlsContainer.centerYAnchor
        let lead = safe.leadingAnchor, trail = safe.trailingAnchor
        let hidden = LivePlaybackPolicy.hiddenControls(isLive: isLive)
        liveLayoutBuiltFor = isLive
        // A hidden episode button is collapsed by the stack view itself; its
        // width ratio must yield to that, hence below required. A channel has
        // no −10 / +10 (collapsed too, so nothing may hang from their width):
        // previous, play and next share the row in thirds.
        let widthReference = hidden.contains(.skipBack) ? playPauseButton : skipBackButton
        let neighbourRatio: CGFloat = hidden.contains(.skipBack) ? 1 : 0.55
        let prevWidth = prevButton.widthAnchor.constraint(equalTo: widthReference.widthAnchor, multiplier: neighbourRatio)
        let nextWidth = nextButton.widthAnchor.constraint(equalTo: widthReference.widthAnchor, multiplier: neighbourRatio)
        prevWidth.priority = .defaultHigh
        nextWidth.priority = .defaultHigh
        let playWidth: [NSLayoutConstraint] = hidden.contains(.skipBack) ? [] : [
            skipFwdButton.widthAnchor.constraint(equalTo: skipBackButton.widthAnchor),
            playPauseButton.widthAnchor.constraint(equalTo: skipBackButton.widthAnchor, multiplier: 1.45)
        ]
        // A channel: the badge / « Direct » take the clock's slot at the
        // block's start (the slider starts after them); the programme bar is
        // the film bar's (« number · programme »), hidden here.
        let liveSlot: [NSLayoutConstraint] = isLive
            ? [timeLabel.widthAnchor.constraint(greaterThanOrEqualTo: liveStatusStack.widthAnchor)] : []
        var constraints: [NSLayoutConstraint] = playWidth + liveSlot + liveRowConstraints(
            leading: scrubBlock.leadingAnchor, trailing: scrubBlock.trailingAnchor,
            centerY: scrubBlock.centerYAnchor, inset: 20
        ) + [
            // Film bar
            lockButton.topAnchor.constraint(equalTo: top, constant: 18),
            lockButton.leadingAnchor.constraint(equalTo: lead, constant: 18),
            lockButton.widthAnchor.constraint(equalToConstant: 66),
            lockButton.heightAnchor.constraint(equalToConstant: 66),
            closeButton.topAnchor.constraint(equalTo: lockButton.topAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trail, constant: -18),
            closeButton.widthAnchor.constraint(equalToConstant: 66),
            closeButton.heightAnchor.constraint(equalToConstant: 66),
            titleBlockButton.topAnchor.constraint(equalTo: lockButton.topAnchor),
            titleBlockButton.heightAnchor.constraint(equalToConstant: 66),
            titleBlockButton.leadingAnchor.constraint(equalTo: lockButton.trailingAnchor, constant: 10),
            titleBlockButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -10),
            // Playback: −10 / +10 equal, play 1.45×, episodes 0.55× (hidden when absent)
            transportRow.topAnchor.constraint(equalTo: lockButton.bottomAnchor, constant: 10),
            transportRow.leadingAnchor.constraint(equalTo: lead, constant: 18),
            transportRow.trailingAnchor.constraint(equalTo: trail, constant: -18),
            transportRow.bottomAnchor.constraint(equalTo: scrubBlock.topAnchor, constant: -10),
            prevWidth,
            nextWidth,
            // Scrub
            scrubBlock.leadingAnchor.constraint(equalTo: lead, constant: 18),
            scrubBlock.trailingAnchor.constraint(equalTo: trail, constant: -18),
            scrubBlock.heightAnchor.constraint(equalToConstant: 58),
            scrubBlock.bottomAnchor.constraint(equalTo: subtitleButton.topAnchor, constant: -10),
            timeLabel.leadingAnchor.constraint(equalTo: scrubBlock.leadingAnchor, constant: 20),
            timeLabel.centerYAnchor.constraint(equalTo: scrubBlock.centerYAnchor),
            timeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            durationLabel.trailingAnchor.constraint(equalTo: scrubBlock.trailingAnchor, constant: -20),
            durationLabel.centerYAnchor.constraint(equalTo: scrubBlock.centerYAnchor),
            durationLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            slider.leadingAnchor.constraint(equalTo: timeLabel.trailingAnchor, constant: 16),
            slider.trailingAnchor.constraint(equalTo: durationLabel.leadingAnchor, constant: -16),
            slider.centerYAnchor.constraint(equalTo: scrubBlock.centerYAnchor),
            // The hidden title keeps its usual place: the « Regarder ensemble »
            // strip and the stats panel hang from it, on the upper screen.
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trail, constant: -24),
            programmeLabel.trailingAnchor.constraint(lessThanOrEqualTo: trail, constant: -24),
            // The chapter strip is replaced by the Chapters block (alpha 0).
            chapterScroll.leadingAnchor.constraint(equalTo: lead, constant: 16),
            chapterScroll.trailingAnchor.constraint(equalTo: trail, constant: -16),
            chapterScroll.bottomAnchor.constraint(equalTo: transportRow.topAnchor, constant: -16)
        ]
        // Settings: equal-width blocks; Chapters only when there are chapters;
        // neither Speed nor Chapters on a channel (a hidden block would still
        // hold its slot).
        // « Chaînes » only on a channel with a list: it opens the panel over
        // the deck (`LiveChannelPanelPlacement.lowerHalf`) — a permanent list
        // has no room beside the film bar, transport, programme and settings.
        // The channel's star after « Chaînes » (PiP stays last).
        let settings: [UIButton] = [subtitleButton, audioButton]
            + (offersChannelList ? [channelsButton] : [])
            + (offersFavourite ? [favouriteButton] : [])
            + (hidden.contains(.speed) ? [] : [speedButton])
            + (!hidden.contains(.chapters) && chapterStartTicks.count > 1 ? [chaptersButton] : [])
            + [pipButton]
        var previous: UIButton?
        for block in settings {
            constraints.append(block.heightAnchor.constraint(equalToConstant: 86))
            // 6 pt above the home indicator's inset: the lower screen's spare
            // height goes to the transport row (recette 2026-10-07).
            constraints.append(block.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -6))
            if let previous {
                constraints.append(block.leadingAnchor.constraint(equalTo: previous.trailingAnchor, constant: 10))
                constraints.append(block.widthAnchor.constraint(equalTo: subtitleButton.widthAnchor))
            } else {
                constraints.append(block.leadingAnchor.constraint(equalTo: lead, constant: 18))
            }
            previous = block
        }
        constraints.append(pipButton.trailingAnchor.constraint(equalTo: trail, constant: -18))
        return constraints
    }

    /// Dresses the SAME buttons for the current mode. Regular = the settings
    /// `buildIOSTransport` applies, replayed as they were.
    private func applyHUDStyle() {
        let tabletop = layoutMode == .tabletop
        lockButton.isHidden = !tabletop
        titleBlockButton.isHidden = !tabletop
        chaptersButton.isHidden = !tabletop || chapterStartTicks.count <= 1
        scrubBlock.isHidden = !tabletop
        statsButton.isHidden = tabletop          // moves into the film bar's menu
        chapterScroll.alpha = tabletop ? 0 : 1   // replaced by the Chapters block
        titleLabel.alpha = tabletop ? 0 : 1      // replaced by the film bar; keeps its place
        // A channel's logo and programme go with the title (the film bar shows them).
        channelLogoView.alpha = titleLabel.alpha
        programmeLabel.alpha = titleLabel.alpha
        // Alpha 0 is not hidden for VoiceOver.
        chapterScroll.accessibilityElementsHidden = tabletop
        titleLabel.accessibilityElementsHidden = tabletop
        programmeLabel.accessibilityElementsHidden = tabletop
        transportRow.alignment = tabletop ? .fill : .center
        transportRow.spacing = tabletop ? 10 : 24
        let resizable: [UIButton] = [subtitleButton, audioButton, speedButton, chaptersButton, channelsButton,
                                     favouriteButton, pipButton,
                                     prevButton, skipBackButton, playPauseButton, skipFwdButton, nextButton,
                                     closeButton]
        if tabletop {
            // `configureIOS` pins intrinsic widths (`.required`); the deck sets
            // equal widths, so they must yield. Regular re-pins them below.
            for button in resizable {
                button.setContentHuggingPriority(.defaultLow, for: .horizontal)
                button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            closeButton.configuration = TabletopHUDStyle.block(symbol: "xmark", pointSize: 18)
            prevButton.configuration = TabletopHUDStyle.block(symbol: "backward.end.fill", pointSize: 26)
            nextButton.configuration = TabletopHUDStyle.block(symbol: "forward.end.fill", pointSize: 26)
            skipBackButton.configuration = TabletopHUDStyle.block(symbol: PlayerSkipConfig.backwardSymbol, pointSize: 38)
            skipFwdButton.configuration = TabletopHUDStyle.block(symbol: PlayerSkipConfig.forwardSymbol, pointSize: 38)
            // A short title of its own: « Image dans l'image » was cut to
            // « Image dan… » in a four-block row. VoiceOver keeps the long one.
            pipButton.configuration = TabletopHUDStyle.block(symbol: "pip.enter", pointSize: 22,
                                                             title: loc.localized("player.tabletop.pip"))
            pipButton.accessibilityLabel = loc.localized("player.pip")
        } else {
            var closeConfig = UIButton.Configuration.plain()
            closeConfig.image = UIImage(systemName: "xmark",
                                        withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))
            closeConfig.baseForegroundColor = .white
            closeConfig.background.backgroundColor = UIColor.black.withAlphaComponent(0.45)
            closeConfig.cornerStyle = .capsule
            closeConfig.contentInsets = NSDirectionalEdgeInsets(top: 15, leading: 15, bottom: 15, trailing: 15)
            closeButton.configuration = closeConfig
            closeButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
            closeButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            configureIOS(prevButton, "backward.end.fill", pt: 24, loc.localized("player.previousEpisode"))
            configureIOS(nextButton, "forward.end.fill", pt: 24, loc.localized("player.nextEpisode"))
            configureIOS(skipBackButton, PlayerSkipConfig.backwardSymbol, pt: 30, hudA11y.skipBack)
            configureIOS(skipFwdButton, PlayerSkipConfig.forwardSymbol, pt: 30, hudA11y.skipForward)
            configureIOS(pipButton, "pip.enter", pt: 17, loc.localized("player.pip"), compact: true)
            configureIOS(audioButton, "waveform", pt: 17, loc.localized("player.audio"), compact: true)
            configureIOS(subtitleButton, "captions.bubble", pt: 17, loc.localized("player.subtitles"), compact: true)
            configureIOS(speedButton, "gauge.with.needle", pt: 17, loc.localized("player.speed"), compact: true)
            configureIOS(channelsButton, "list.bullet", pt: 17, hudA11y.channels, compact: true)
            renderFavourite()
            playPauseButton.configuration = {
                var cfg = UIButton.Configuration.plain()
                cfg.baseForegroundColor = .white
                return cfg
            }()
            playPauseButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
            playPauseButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            for button in [subtitleButton, audioButton, speedButton] { button.accessibilityValue = nil }
        }
        // A re-dress keeps the glyph; the first one draws the intent, never the
        // engine: it is still idle at an open, and its `.playing` may never be
        // delivered (Duo, first playback of a launch — the button then showed
        // « Lire » over a playing film, A39).
        setPlayPauseIcon(playing: shownPlayPauseGlyph ?? !pauseIntended)
        // Last: the replays above re-show the chapters block and re-label
        // previous / next as episodes.
        applyLiveVisibility()
        refreshTabletopValues()
    }

    /// What the blocks display (tracks, speed, lock, film bar). Called by each
    /// writer of those values; does nothing in regular.
    private func refreshTabletopValues() {
        guard layoutMode == .tabletop else { return }
        let subtitleValue: String = {
            guard let track = player.selectedSubtitleTrack,
                  let index = player.subtitleTracks.firstIndex(of: track) else {
                return loc.localized("player.subtitles.off")
            }
            return displayLabel(forSubtitleOrdinal: index, track: track)
        }()
        let audioValue: String? = {
            guard let track = player.selectedAudioTrack,
                  let index = player.audioTracks.firstIndex(of: track) else { return nil }
            return displayLabel(forAudioOrdinal: index, track: track)
        }()
        let speedValue = PlayerTimeFormat.speed(playbackRate, languageCode: loc.languageCode)
        subtitleButton.configuration = TabletopHUDStyle.block(symbol: "captions.bubble", pointSize: 22,
                                                              title: loc.localized("player.subtitles"),
                                                              subtitle: subtitleValue)
        subtitleButton.accessibilityValue = subtitleValue
        audioButton.configuration = TabletopHUDStyle.block(symbol: "waveform", pointSize: 22,
                                                           title: loc.localized("player.audio"), subtitle: audioValue)
        audioButton.accessibilityValue = audioValue
        // A short title of its own: « Geschwindigkeit » was cut to « Geschwin… »
        // in an 84 pt block (M4-12).
        speedButton.configuration = TabletopHUDStyle.block(symbol: "gauge.with.needle", pointSize: 22,
                                                           title: loc.localized("player.tabletop.speed"), subtitle: speedValue)
        speedButton.accessibilityValue = speedValue
        chaptersButton.configuration = TabletopHUDStyle.block(symbol: "list.bullet", pointSize: 22,
                                                              title: loc.localized("player.chapters"))
        // Never beside the chapters block: a channel has none.
        channelsButton.configuration = TabletopHUDStyle.block(symbol: "list.bullet", pointSize: 22,
                                                              title: loc.localized("player.live.channels"))
        renderFavourite()
        lockButton.configuration = TabletopHUDStyle.lock(locked: hudLocked, accent: Self.accentColor())
        lockButton.accessibilityLabel = loc.localized(hudLocked ? "player.tabletop.lock.locked"
                                                                : "player.tabletop.lock.unlocked")
        let width = (player.videoTracks.first(where: { $0.isSelected }) ?? player.videoTracks.first)?.width
        let detail = (tabletopItemBase + [width.map(TabletopHalo.qualityLabel(width:))].compactMap { $0 })
            .joined(separator: " · ")
        // `titleLabel` follows episode navigation; `titleText` is the opening title.
        let currentTitle = titleLabel.text ?? titleText
        // A channel: its NAME as the title, « number · programme » beneath
        // (`LiveDeckTitle`) — the « 2 · Ban… » title was cut; its logo as the
        // thumbnail when it has one, else NONE: a frame of the picture (shown
        // just above anyway) took 82 pt from the name and cut it again
        // (« Banc Ci… », simulator 2026-11-27).
        let deck = isLive
            ? LiveDeckTitle.compose(channel: liveChannel(liveHeadingId), programme: liveShownProgramme,
                                    fallbackTitle: currentTitle)
            : nil
        let title = deck?.title ?? currentTitle
        let subtitle = deck.map(\.subtitle) ?? (detail.isEmpty ? nil : detail)
        let thumbnail = isLive ? channelLogoView.image.map(Self.deckLogo) : tabletopThumbnail
        titleBlockButton.accessibilityLabel = [title, isLive ? subtitle : nil].compactMap { $0 }
            .joined(separator: ", ")
        titleBlockButton.configuration = TabletopHUDStyle.titleBlock(title: title,
                                                                     subtitle: subtitle,
                                                                     thumbnail: thumbnail)
        titleBlockButton.menu = UIMenu(children: [
            UIAction(title: loc.localized("player.stats"), image: UIImage(systemName: "chart.xyaxis.line"),
                     state: statsVisible ? .on : .off) { [weak self] _ in self?.toggleStats() }
        ])
    }

    @objc private func toggleHUDLock() {
        hudLocked.toggle()
        UserDefaults.standard.set(hudLocked, forKey: SettingsKey.playerTabletopHUDLocked)
        refreshTabletopValues()
        // VoiceOver does not re-read a focused element whose label changed.
        UIAccessibility.post(notification: .announcement, argument: lockButton.accessibilityLabel)
        if hudLocked { hideControlsWorkItem?.cancel() } else { scheduleHideControls() }
    }

    @objc private func openChapterMenu() {
        let current = PlayerChapterSelection.currentIndex(
            startTicks: chapterStartTicks, positionTicks: Int(currentMs) * 10_000)
        let options: [PickerOption] = chapterTitles.enumerated().compactMap { index, title in
            guard index < chapterStartTicks.count else { return nil }
            let ms = Int32(clamping: chapterStartTicks[index] / 10_000)
            return PickerOption(title: "\(title) — \(PlayerTimeFormat.ms(ms))", selected: index == current) { [weak self] in
                self?.seeks.accumulate(toAbsoluteMs: ms)
            }
        }
        presentPicker(loc.localized("player.chapters"), sourceView: chaptersButton, options: options)
    }

    @objc private func handleDeckTap() {
        if channelsSurfaceOpen {
            closeChannelsSurface()
            return
        }
        if controlsVisible {
            if PlayerPostureLayout.tapHides(mode: layoutMode, locked: hudLocked) { hideControlsImmediately() }
        } else {
            showControls()
            scheduleHideControls()
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { _ in
            self.applyLayoutMode(size: size)
            // A rotation inside one mode moves the panel too (side ⇄ bottom).
            self.placeChannelsPanel(size: size)
        })
    }
    #endif

    #if os(tvOS)
    private func updateScrubBar(progress: Float) {
        tvScrub.setProgress(progress)
        // The spoken value is deliberately NOT written here any more. It used to
        // be `timeLabel.text` — the clock string `12:04`, which VoiceOver reads
        // as a time of day rather than a position. `writeTimeLabels` owns it
        // now: it holds the position in milliseconds, which is what spelling it
        // out requires, and BOTH call sites of this method are preceded by
        // exactly that call with the same position (the tvOS scrub release and
        // `paintPosition`), so nothing is left stale by the move.
    }

    /// Positions + populates the trickplay bubble during a touch-surface scrub.
    private func updateTVScrubPreview(progress: Float, targetMs: Int32) {
        guard trickplay.isAvailable, controlsVisible else { return }
        lastPreviewMs = targetMs
        let trackWidth = tvScrub.bounds.width
        guard trackWidth > 0 else { return }
        let half: CGFloat = 160 // preview width / 2 — keep the bubble on-screen
        let x = min(max(trackWidth * CGFloat(progress), half), trackWidth - half)
        scrubPreviewCenterX?.constant = x
        scrubPreview.isHidden = false
        refreshScrubPreviewImage()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        // FIRST, and it must stay first: the option panel is the topmost layer,
        // and every one of the five pickers is raised from the info-panel strip,
        // so a clause placed below `infoPanelVisible` is dead for all of them —
        // the panel would come up while focus went back to the button that
        // opened it, behind the scrim.
        if let row = optionPanel?.preferredRow, row.window != nil { return [row] }
        // The panel just closed: back to the button that opened it, not to
        // the scrub bar, where the next Left seeks and the next click pauses.
        if let opener = optionPanelOpener, opener.window != nil, !opener.isHidden { return [opener] }
        if infoPanelVisible { return [infoPanelStack] }
        if let card = nextUpCard, !card.isHidden, card.alpha > 0, controlsContainer.alpha == 0 {
            // The HUD going away leaves the viewer on the button they hold.
            return [card.cancelButton.isFocused ? card.cancelButton : card.playButton]
        }
        // The card outranks the transport: while it is up, the HUD is hidden
        // and its Done button is the only thing to reach. Tested on `window`
        // rather than on the field alone, so a future path that removes the
        // card without clearing the field cannot strand focus for good.
        if let done = endOfSeriesCard?.doneButton, done.window != nil { return [done] }
        guard controlsContainer.alpha > 0 else { return [] }
        if episodePanelOpen, let episodePanel { return episodePanel.preferredViews }
        guard isLive else { return [tvScrub] }
        // A channel. Every reveal re-asks this (`showControls` →
        // `updateFocusIfNeeded`), so: keep the control-bar button the viewer
        // stands on (after « Chaîne suivante », the swap's end must not move
        // them onto « précédente »); else its timeshift bar, as a film's (a
        // click there pauses, never zaps); else the audio button; else the
        // bar. The « Chaînes » strip, just asked for, takes the first focus
        // on the CURRENT channel; once there, a card held keeps it.
        if channelStripVisible, channelStripWantsFocus, let card = channelStrip.currentCard { return [card] }
        // `!isHidden`: a button hidden under focus (a neighbour gone after a
        // zap) still reports `isFocused` until the engine moves on.
        if let focused = controlBar.arrangedSubviews.first(where: { $0.isFocused && !$0.isHidden }) { return [focused] }
        if channelStripVisible, let card = channelStrip.focusedCard { return [card] }
        if !tvScrub.isHidden { return [tvScrub] }
        if !tvAudioButton.isHidden { return [tvAudioButton] }
        return [controlBar]
    }
    #endif

    // MARK: - Single-purpose track pickers

    private func presentPicker(_ title: String,
                               sourceView: UIView? = nil,
                               _ options: [(title: String, selected: Bool, action: () -> Void)]) {
        presentPicker(title, sourceView: sourceView,
                      options: options.map { PickerOption(title: $0.title, selected: $0.selected, action: $0.action) })
    }

    private func presentPicker(_ title: String, sourceView: UIView? = nil, options: [PickerOption]) {
        pickerPresented = true
        hideControlsWorkItem?.cancel()
        #if os(tvOS)
        // The panel OWNS the screen, exactly as `presentEndOfSeriesCard` does:
        // a scrim dims the HUD but occludes nothing for the focus engine, and
        // `tvScrub` spans the full safe-area width *behind* the panel — so a
        // Left press from a panel row handed it focus and seeked the film with
        // the picker still open. Interaction off is what actually removes a
        // subtree from the focus map; `endPicker` puts both back.
        // The opener is read first (interaction off moves the focus), and not
        // on a re-render, when the focus is on a row.
        if optionPanel == nil {
            optionPanelOpener = UIFocusSystem.focusSystem(for: view)?.focusedItem as? UIView
        }
        controlsContainer.isUserInteractionEnabled = false
        infoPanel.isUserInteractionEnabled = false
        #else
        showControls()
        #endif
        #if os(tvOS)
        presentOptionPanel(title: title, options: options)
        return
        #else
        let sheet = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        // A sheet's action runs once its dismissal animation ends; a ⏭ pressed
        // in that window has already swapped the media, and the row's track
        // object would then select (and remember for the series) a track of
        // the NEXT episode. Its rows address the episode they were built for.
        let generation = (navGeneration, mediaToken)
        for opt in options {
            sheet.addAction(UIAlertAction(title: opt.title + (opt.selected ? "  ✓" : ""), style: .default) { [weak self] _ in
                if let self, (self.navGeneration, self.mediaToken) == generation { opt.action() }
                self?.endPicker()
            })
        }
        sheet.addAction(UIAlertAction(title: loc.localized("action.cancel"), style: .cancel) { [weak self] _ in
            self?.endPicker()
        })
        if let pop = sheet.popoverPresentationController, let sv = sourceView {
            pop.sourceView = sv
            pop.sourceRect = sv.bounds
        }
        pickerSheet = sheet
        present(sheet, animated: true)
        #endif
    }

    #if os(tvOS)
    /// Builds or re-renders the option panel. Re-rendering an already-visible
    /// panel is the delay-nudge path: the title carries the running value, so
    /// it has to change without the sheet blinking out and back.
    private func presentOptionPanel(title: String, options: [PickerOption]) {
        optionPanelGeneration += 1
        optionPanelActions = options.map { $0.action }

        let panel: TVOptionPanel
        if let existing = optionPanel {
            panel = existing
        } else {
            let scrim = UIView()
            scrim.translatesAutoresizingMaskIntoConstraints = false
            scrim.backgroundColor = UIColor.black.withAlphaComponent(0.4)
            scrim.alpha = 0
            // Decorative. Every overlay added to the player's `view` must say
            // so — the stats panel's dead zone was exactly this omission.
            scrim.isUserInteractionEnabled = false
            view.addSubview(scrim)
            optionPanelScrim = scrim

            panel = TVOptionPanel()
            view.addSubview(panel)
            optionPanel = panel

            NSLayoutConstraint.activate([
                scrim.topAnchor.constraint(equalTo: view.topAnchor),
                scrim.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                scrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),

                // Trailing rather than centred: the picture keeps the left two
                // thirds of the screen, so the user can still see what they are
                // syncing a delay against.
                panel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -64),
                panel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 64),
                panel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -64),
                panel.widthAnchor.constraint(equalToConstant: 620)
            ])

            panel.onSelect = { [weak self] index in
                guard let self, index < self.optionPanelActions.count else { return }
                let before = self.optionPanelGeneration
                self.optionPanelActions[index]()
                // The action re-rendered the panel (a delay nudge): leave it up
                // under the user's thumb. Anything else is a final choice.
                if self.optionPanelGeneration == before { self.endPicker() }
            }
            UIView.animate(withDuration: 0.2) {
                scrim.alpha = 1
                panel.alpha = 1
            }
        }

        panel.render(
            title: title,
            options: options.map {
                TVOptionPanel.Option(title: $0.title, isSelected: $0.selected, badgeSymbol: $0.badge, action: $0.action)
            }
        )
        view.layoutIfNeeded()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func dismissOptionPanel() {
        guard let panel = optionPanel else { return }
        let scrim = optionPanelScrim
        optionPanel = nil
        optionPanelScrim = nil
        optionPanelActions = []
        UIView.animate(withDuration: 0.15) {
            panel.alpha = 0
            scrim?.alpha = 0
        } completion: { _ in
            panel.removeFromSuperview()
            scrim?.removeFromSuperview()
        }
    }
    #endif

    private func endPicker() {
        pickerPresented = false
        #if os(tvOS)
        dismissOptionPanel()
        defer { optionPanelOpener = nil } // once the focus update below has read it
        // Hand the layers behind the panel back to the focus engine.
        controlsContainer.isUserInteractionEnabled = controlsVisible
        infoPanel.isUserInteractionEnabled = true
        if infoPanelVisible {
            // Back to the panel, not the HUD — restore focus to its buttons.
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
            return
        }
        #endif
        showControls()
        scheduleHideControls()
    }

    /// Prefer Jellyfin's DisplayTitle (nicer than libVLC's "Track 1"), mapped
    /// by ordinal within the type; fall back to the SwiftVLC track name.
    private func displayLabel(forAudioOrdinal i: Int, track: Track) -> String {
        if i < info.audioTracks.count { return info.audioTracks[i].label }
        if let lang = track.language, !lang.isEmpty { return "\(track.name) (\(lang))" }
        return track.name
    }

    private func displayLabel(forSubtitleOrdinal i: Int, track: Track) -> String {
        if i < vlcSubtitleTracks.count { return vlcSubtitleTracks[i].label }
        if let lang = track.language, !lang.isEmpty { return "\(track.name) (\(lang))" }
        return track.name
    }

    @objc private func openAudioMenu() {
        var opts: [PickerOption] = []
        for (i, track) in player.audioTracks.enumerated() {
            let selected = player.selectedAudioTrack == track
            // TrueHD is listed like any other track: it plays, regrouped by the
            // engine rate (`TrueHDTempoPolicy`), so it carries no tag any more.
            let label = displayLabel(forAudioOrdinal: i, track: track)
            opts.append(PickerOption(title: label, selected: selected) { [weak self] in
                self?.selectAudioTrack(track)
            })
        }
        opts.append(PickerOption(
            title: "\(loc.localized("player.audioDelay")) — \(Self.formatDelay(audioDelayMsState))",
            selected: false
        ) { [weak self] in
            // Synchronous on tvOS so the generation bumps before `onSelect`
            // decides, which keeps the one panel and re-renders it in place.
            #if os(tvOS)
            self?.openAudioDelayMenu()
            #else
            DispatchQueue.main.async { self?.openAudioDelayMenu() }
            #endif
        })
        presentPicker(loc.localized("player.audio"), sourceView: audioPickerSource, options: opts)
    }

    /// Switches the audio track and re-anchors playback at the switch position.
    ///
    /// Selecting a track alone is not enough on a streamed source. libVLC has
    /// already demuxed `:network-caching` (8 s) worth of the file past the
    /// playhead, and the packets of a track that was NOT selected at demux time
    /// were dropped on the floor — the new decoder only receives data from the
    /// demuxer's current position onward. So the picture kept running for those
    /// seconds with no sound at all, then the new track cut in mid-sentence
    /// (measured on device 2026-09-04: several seconds of silence on every
    /// switch, picture advancing throughout). A seek back to the switch
    /// position makes the demuxer re-deliver BOTH tracks from there: the
    /// picture holds under the seek settle spinner and resumes with sound, from
    /// exactly where the user switched. It goes through `engineSeek`, the
    /// funnel, so the near-end clamp and the settle window both apply.
    ///
    /// Not applied at open (`applyServerTrackDefaultsIfNeeded` runs before a
    /// frame has played, nothing has been demuxed past the playhead yet), and
    /// not when the media has not confirmed open — a seek there would race the
    /// open watchdog for nothing.
    private func selectAudioTrack(_ track: Track) {
        pendingAudioOrdinal = nil // the viewer's pick wins over one still waiting
        // Remembered even when it is already the track playing: re-picking the
        // server's default is the viewer CONFIRMING it over an older choice.
        if let ordinal = player.audioTracks.firstIndex(of: track), ordinal < info.audioTracks.count {
            rememberForTitle { $0.recordAudio(TrackPreferencePolicy.audio(info.audioTracks[ordinal]), userId: $1, titleId: $2) }
        }
        guard player.selectedAudioTrack != track else { return }
        #if os(iOS)
        defer { refreshTabletopValues() }
        #endif
        let anchor = rebuildPositionMs
        // The engine rate goes FIRST: a TrueHD decoder must never feed the
        // output 40-frame blocks (mute), and the re-anchor seek below then
        // flushes whatever the previous track had queued.
        selectEngineAudio(track, reason: "piste choisie")
        // Never a seek on a live channel: there is no position to go back to.
        guard mediaConfirmedOpen, lengthMs > 0, !isLive else { return }
        logger.notice("CINEMAX-AUDIO ▸ changement de piste, réancrage à \(anchor, privacy: .public) ms")
        seeks.engineSeek(anchor)
    }

    /// Switches the subtitle track and re-anchors playback at the switch
    /// position — the same cure as `selectAudioTrack`, for the same cause: the
    /// captions of a track that was not selected at demux time are gone for
    /// the `:network-caching` window, so a freshly enabled track stayed blank
    /// for several seconds before its first line came in. Turning subtitles
    /// OFF re-anchors nothing: there is no data to recover, and a freeze on
    /// the way out would be a cost with no benefit.
    private func selectSubtitleTrack(_ track: Track?) {
        pendingRememberedSubtitleOrdinal = nil // the viewer's pick wins over a remembered one still waiting
        // …and becomes the decision held for this media, never the opening's.
        subtitleCorrections = 0
        if let track {
            heldSubtitle = player.subtitleTracks.firstIndex { $0.id == track.id }.map { .ordinal($0) }
        } else {
            heldSubtitle = .off
        }
        heldSubtitleIsPick = heldSubtitle != nil
        // Remembered even when unchanged, like the audio: a confirmation.
        if let track {
            if let ordinal = player.subtitleTracks.firstIndex(of: track), ordinal < vlcSubtitleTracks.count {
                rememberForTitle {
                    $0.recordSubtitle(TrackPreferencePolicy.subtitle(vlcSubtitleTracks[ordinal]), userId: $1, titleId: $2)
                }
            }
        } else {
            rememberForTitle { $0.recordSubtitle(.off, userId: $1, titleId: $2) }
        }
        guard player.selectedSubtitleTrack != track else { return }
        switchSubtitle(to: track)
    }

    /// The switch itself, shared by a pick and a remembered track listed late.
    private func switchSubtitle(to track: Track?) {
        #if os(iOS)
        defer { refreshTabletopValues() }
        #endif
        let anchor = rebuildPositionMs
        player.selectedSubtitleTrack = track
        // A transcode's subtitles are whole FILES (`LateSubtitles`), read from
        // the playhead at once: nothing was dropped at demux time, and a
        // re-anchor would only stall the picture.
        guard track != nil, mediaConfirmedOpen, lengthMs > 0, info.playMethod != .transcode, !isLive else { return }
        logger.notice("CINEMAX-SUBS ▸ changement de piste, réancrage à \(anchor, privacy: .public) ms")
        seeks.engineSeek(anchor)
    }

    @objc private func openSubtitleMenu() {
        var opts: [(String, Bool, () -> Void)] = []
        opts.append((loc.localized("player.subtitles.off"),
                     player.selectedSubtitleTrack == nil,
                     { [weak self] in self?.selectSubtitleTrack(nil) }))
        for (i, track) in player.subtitleTracks.enumerated() {
            let selected = player.selectedSubtitleTrack == track
            opts.append((displayLabel(forSubtitleOrdinal: i, track: track), selected, { [weak self] in
                self?.selectSubtitleTrack(track)
            }))
        }
        opts.append(("\(loc.localized("player.subtitleDelay")) — \(Self.formatDelay(subtitleDelayMsState))", false, { [weak self] in
            #if os(tvOS)
            self?.openSubtitleDelayMenu()
            #else
            DispatchQueue.main.async { self?.openSubtitleDelayMenu() }
            #endif
        }))
        presentPicker(loc.localized("player.subtitles"), sourceView: subtitlePickerSource, opts)
    }

    // MARK: - Speed / delays / stats

    @objc private func openSpeedMenu() {
        // No speed on a channel (the button is hidden; this keeps it inert).
        guard !isLive else { return }
        var opts: [(String, Bool, () -> Void)] = []
        for rate in Self.speedOptions {
            let label = PlayerTimeFormat.speed(rate, languageCode: loc.languageCode)
            opts.append((label, abs(playbackRate - rate) < 0.01, { [weak self] in
                self?.setPlaybackRate(rate)
            }))
        }
        presentPicker(loc.localized("player.speed"), sourceView: speedPickerSource, opts)
    }

    /// The ONE place the engine's rate is set from the user's speed and the
    /// selected audio track (`TrueHDTempoPolicy`): 48001/48000 for a TrueHD
    /// track at 1×, the user's speed otherwise. Never seeks — a user speed
    /// change re-anchors in `setPlaybackRate`, the TrueHD step must not (it is
    /// inaudible on the clock, and a seek on every track or tick would be a
    /// rebuffer for nothing). `selected` names the track about to be selected
    /// (a hand pick sets the rate BEFORE the selection); otherwise the engine's
    /// current track. Stands aside while hold-to-2× owns the rate.
    private func applyEngineRate(selected: Track? = nil, reason: String) {
        #if os(iOS)
        guard !isHoldBoosting else { return }
        #endif
        // A track the app just asked for decides until the engine reports it,
        // for at most `TrueHDTempoPolicy.requestLifetime` (see there: a request
        // that never lands must not keep a TrueHD track at 1.0, i.e. mute).
        switch TrueHDTempoPolicy.requestState(
            requestedId: requestedAudioTrackId, deadline: requestedAudioTrackDeadline,
            selectedId: player.selectedAudioTrack?.id, now: Date()
        ) {
        case .landed, .expired:
            requestedAudioTrackId = nil
            requestedAudioTrackDeadline = nil
        case .none, .pending:
            break
        }
        let requested = requestedAudioTrackId.flatMap { id in player.audioTracks.first { $0.id == id } }
        let track = selected ?? requested ?? player.selectedAudioTrack
        let codecs = TrueHDTempoPolicy.codecs(
            vlcCodec: track?.codecString,
            ordinal: track.flatMap { player.audioTracks.firstIndex(of: $0) },
            jellyfinCodecs: info.audioTracks.map(\.codec),
            isTranscode: info.playMethod == .transcode
        )
        // A live channel keeps the engine at 1.0 (`isLive`): it is always a
        // forced HLS transcode, whose profile lists no TrueHD to compensate.
        let target = TrueHDTempoPolicy.engineRate(audioCodecs: codecs, userRate: playbackRate, isLive: isLive)
        guard TrueHDTempoPolicy.needsApply(current: player.rate, target: target) else { return }
        // libVLC's `set_rate` always succeeds and `player.rate` follows only
        // once the input thread has taken the change, so the same target can
        // be set more than once (a slow open, two calls in one turn): logged
        // only when the TARGET changes.
        try? player.setPlaybackRate(PlaybackRate(target))
        guard target != lastEngineRateTarget else { return }
        lastEngineRateTarget = target
        logger.notice("CINEMAX-RATE ▸ moteur \(target, privacy: .public) (vitesse \(self.playbackRate, privacy: .public), piste \(codecs.compactMap { $0 }.joined(separator: "/"), privacy: .public), \(reason, privacy: .public))")
    }

    /// Every audio selection the app makes goes through here: the engine rate
    /// for the NEW track first (a TrueHD decoder must never feed the output
    /// 40-frame blocks), then the selection. Callers keep their own re-anchor.
    private func selectEngineAudio(_ track: Track, reason: String) {
        requestedAudioTrackId = track.id
        requestedAudioTrackDeadline = Date().addingTimeInterval(TrueHDTempoPolicy.requestLifetime)
        applyEngineRate(selected: track, reason: reason)
        player.selectedAudioTrack = track
    }

    /// Changes the speed, then re-anchors at the current position — the same
    /// cure as an audio-track switch. libVLC applies the new rate to its clock
    /// at once, but what was already decoded and queued plays out at the old
    /// one: sound and picture drifted apart for many seconds after every change
    /// (measured on iPhone, 2026-10-07: clock at 2.0× within the second, A/V
    /// out of sync until a while back at 1×). Flushing re-syncs both at the
    /// new rate, at the cost of a brief rebuffer.
    private func setPlaybackRate(_ rate: Float) {
        // Re-picking the checked speed re-anchored all the same — a needless
        // ≈ 0.9 s rebuffer (recette 2026-10-08, M4-05).
        guard abs(rate - playbackRate) > 0.01 else { return }
        playbackRate = rate
        // The user's speed, or 48001/48000 when it is 1× on a TrueHD track.
        applyEngineRate(reason: "vitesse")
        #if os(iOS)
        refreshTabletopValues()
        #endif
        guard mediaConfirmedOpen, lengthMs > 0 else { return }
        let anchor = rebuildPositionMs
        logger.notice("CINEMAX-RATE ▸ vitesse \(rate, privacy: .public), réancrage à \(anchor, privacy: .public) ms")
        seeks.engineSeek(anchor)
    }

    @objc private func openAudioDelayMenu() { presentDelayPicker(isAudio: true) }
    @objc private func openSubtitleDelayMenu() { presentDelayPicker(isAudio: false) }

    /// Cumulative ±nudge picker. Each adjustment re-opens the picker (title
    /// shows the running value) so repeated nudges are one tap each — the
    /// usual flow when syncing against what's on screen.
    private func presentDelayPicker(isAudio: Bool) {
        let current = isAudio ? audioDelayMsState : subtitleDelayMsState
        let titleKey = isAudio ? "player.audioDelay" : "player.subtitleDelay"
        let title = "\(loc.localized(titleKey)) — \(Self.formatDelay(current))"
        var opts: [(String, Bool, () -> Void)] = []
        for delta in [-250, -50, 50, 250] {
            opts.append((String(format: "%+d ms", delta), false, { [weak self] in
                self?.setDelay(isAudio: isAudio, ms: current + delta)
                // Re-present so the title carries the running value. On tvOS
                // this re-renders the open panel in place — synchronously, so
                // the generation bump lands before the select handler decides
                // whether the choice was final. On iOS it must still bounce
                // through the run loop: the alert's `pickerPresented` flag is
                // cleared by `endPicker` immediately after this action.
                #if os(tvOS)
                self?.presentDelayPicker(isAudio: isAudio)
                #else
                DispatchQueue.main.async { self?.presentDelayPicker(isAudio: isAudio) }
                #endif
            }))
        }
        opts.append((loc.localized("player.delay.reset"), current == 0, { [weak self] in
            self?.setDelay(isAudio: isAudio, ms: 0)
        }))
        presentPicker(title, sourceView: isAudio ? audioPickerSource : subtitlePickerSource, opts)
    }

    private func setDelay(isAudio: Bool, ms: Int) {
        let clamped = max(-5000, min(5000, ms))
        if isAudio {
            audioDelayMsState = clamped
            try? player.setAudioDelay(.milliseconds(clamped))
        } else {
            subtitleDelayMsState = clamped
            try? player.setSubtitleDelay(.milliseconds(clamped))
        }
    }

    private static func formatDelay(_ ms: Int) -> String {
        ms == 0 ? "0 ms" : String(format: "%+d ms", ms)
    }

    @objc private func toggleStats() {
        setStatsVisible(!statsVisible)
        #if os(iOS)
        refreshTabletopValues()
        #endif
        scheduleHideControls()
    }

    /// Repainted by the 1s tick while visible — transport path, video/audio
    /// track facts, live bitrates, dropped frames.
    private func refreshStats() {
        guard statsVisible else { return }
        let video = player.videoTracks.first(where: { $0.isSelected }) ?? player.videoTracks.first
        let audio = player.selectedAudioTrack ?? player.audioTracks.first
        let lines = PlayerStatsText.lines(.init(
            viaProxy: usingProxy,
            playMethod: info.playMethod.rawValue,
            video: video.map { .init(width: $0.width, height: $0.height, codec: $0.codec, frameRate: $0.frameRate) },
            audio: audio.map { .init(codec: $0.codec, channels: $0.channels, sampleRate: $0.sampleRate) },
            counters: player.statistics.map {
                .init(inputBitrate: $0.inputBitrate, demuxBitrate: $0.demuxBitrate,
                      lostPictures: $0.lostPictures, latePictures: $0.latePictures,
                      lostAudioBuffers: $0.lostAudioBuffers,
                      demuxCorrupted: $0.demuxCorrupted, demuxDiscontinuity: $0.demuxDiscontinuity)
            },
            modules: VLCEngineFacts.shared.summary
        ), localize: { loc.localized($0) })
        #if os(iOS)
        statsPanel.show(lines, inTwoColumns: layoutMode == .tabletop)
        #else
        statsPanel.show(lines, inTwoColumns: false)
        #endif
    }

    /// Re-crops the preview bubble for the last scrub position — called when
    /// the position changes and when an async tile sheet lands.
    private func refreshScrubPreviewImage() {
        guard !scrubPreview.isHidden else { return }
        if let img = trickplay.thumbnail(atMs: lastPreviewMs) {
            scrubPreview.image = img
        }
    }

    /// Apply Jellyfin's negotiated default audio/subtitle (absolute stream
    /// index) onto SwiftVLC tracks by ordinal-within-type. Runs once per media
    /// (on `.tracksChanged`); `selectedSubtitleIndex` nil/-1 ⇒ off.
    private func applyServerTrackDefaultsIfNeeded() {
        guard !didApplyServerTrackDefaults, !player.audioTracks.isEmpty else { return }
        didApplyServerTrackDefaults = true
        pendingAudioOrdinal = nil // the previous media's
        #if os(iOS)
        defer { refreshTabletopValues() }
        #endif

        if let kept = trackRestore {
            trackRestore = nil
            heldSubtitle = kept.subtitle.map { .ordinal($0) } ?? .off
            if let audio = kept.audio { selectOpeningAudio(audio, reason: "restauration") }
            if let subtitle = kept.subtitle {
                // Not listed yet on this `.tracksChanged` (an attached file
                // comes later): selected as soon as it is.
                if subtitle < player.subtitleTracks.count, info.playMethod != .transcode {
                    player.selectedSubtitleTrack = player.subtitleTracks[subtitle]
                } else {
                    // Always on a transcode: its subtitles are added after the
                    // open, and on a rebuild this event still lists the
                    // PREVIOUS media's — selecting one of those selects nothing.
                    pendingRememberedSubtitleOrdinal = subtitle
                }
            } else {
                player.selectedSubtitleTrack = nil
            }
            let audioLabel = kept.audio.map { String($0) } ?? "-"
            let subtitleLabel = kept.subtitle.map { String($0) } ?? "off"
            let waiting = pendingAudioOrdinal == nil ? "" : " (en attente)"
            logger.notice("CINEMAX-AUDIO ▸ réouverture : pistes conservées audio=\(audioLabel, privacy: .public)\(waiting, privacy: .public) sous-titres=\(subtitleLabel, privacy: .public)")
            return
        }

        // The cascade (`TrackDefaultsPolicy`): the choice remembered for this
        // series or film, the account's languages, the app's, the file's
        // default, the first audible track. A forced HLS transcode carries the
        // audio the server picked at negotiation (libVLC sees one track), so it
        // keeps the server's picks — the cascade cannot apply there.
        let isTranscode = info.playMethod == .transcode
        let decision = TrackDefaultsPolicy.decide(.init(
            audioTracks: info.audioTracks,
            subtitleTracks: vlcSubtitleTracks,
            remembered: isTranscode ? nil : titleTracks.preference(userId: userId, titleId: trackMemoryId),
            account: isTranscode ? nil : accountPreferences,
            interfaceLanguage: loc.languageCode,
            serverAudioId: info.selectedAudioIndex,
            serverSubtitleId: info.selectedSubtitleIndex
        ))
        if let ordinal = decision.audio { selectOpeningAudio(ordinal, reason: "ouverture") }
        // Permanent, because this decision is invisible from the outside and a
        // wrong one reaches the user as SILENCE with no other trace. Without it
        // a remote log cannot even answer "did the guard run?" — which is
        // exactly the question a build sent out for testing raises.
        logAudioTrackChoice(applied: decision.audio, reason: isTranscode ? "transcodage — choix du serveur" : decision.audioReason.rawValue)

        heldSubtitle = decision.subtitle
        heldSubtitleIsPick = false
        switch decision.subtitle {
        case .off:
            player.selectedSubtitleTrack = nil
        case .ordinal(let ordinal) where ordinal < player.subtitleTracks.count && !isTranscode:
            player.selectedSubtitleTrack = player.subtitleTracks[ordinal]
        case .ordinal(let ordinal):
            // Not listed yet on this `.tracksChanged`.
            player.selectedSubtitleTrack = nil
            pendingRememberedSubtitleOrdinal = ordinal
        }
        let subtitleSummary: String
        switch decision.subtitle {
        case .off: subtitleSummary = "aucun"
        case .ordinal(let ordinal):
            let track = vlcSubtitleTracks[ordinal]
            subtitleSummary = "[\(ordinal)] \(track.language ?? "?")\(track.isForced ? " forcés" : "")"
        }
        logger.notice("CINEMAX-SUBS ▸ \(subtitleSummary, privacy: .public) (\(decision.subtitleReason.rawValue, privacy: .public))")
    }

    /// The audio track an opening (or a re-open) wants: selected now, or as
    /// soon as libVLC lists it. A transcode carries ONE track, the server's
    /// pick: the ordinal is the file's, and nothing is to be waited for.
    private func selectOpeningAudio(_ ordinal: Int, reason: String) {
        if ordinal < player.audioTracks.count {
            selectEngineAudio(player.audioTracks[ordinal], reason: reason)
        } else if info.playMethod != .transcode {
            pendingAudioOrdinal = ordinal
        }
    }

    /// `pendingAudioOrdinal`, once libVLC lists it — re-anchored like a pick
    /// when the film is already playing (a resume seek still to go out or
    /// settling re-delivers the sound by itself).
    private func applyPendingAudioIfListed() {
        guard let ordinal = pendingAudioOrdinal, ordinal < player.audioTracks.count else { return }
        pendingAudioOrdinal = nil
        selectEngineAudio(player.audioTracks[ordinal], reason: "piste annoncée")
        logger.notice("CINEMAX-AUDIO ▸ piste [\(ordinal, privacy: .public)] annoncée après coup, appliquée")
        guard hasValidTime, lengthMs > 0, !isLive, !startSeekPending, !seeks.isSettling else { return }
        seeks.engineSeek(rebuildPositionMs)
    }

    /// The subtitles libVLC lists, in its order. DirectPlay: the embedded
    /// streams, then the external files `attachExternalSubtitles` attached as
    /// slaves (Jellyfin lists those files FIRST, which shifted every ordinal by
    /// one while libVLC never saw them; a file the server offered no URL for is
    /// left out). A transcode: the files brought in late, alone — its stream
    /// carries no subtitle track, and libVLC lists them as they land.
    private var vlcSubtitleTracks: [MediaTrackInfo] {
        guard info.playMethod != .transcode else { return LateSubtitles.tracks(of: info) }
        return info.subtitleTracks.filter { !$0.isExternal } + externalSubtitles
    }

    /// The external files attached to libVLC AT OPEN — DirectPlay only: on a
    /// transcode a file may sit behind a whole-file extraction, and a slave
    /// given at open holds the first frame back until it answers.
    private var externalSubtitles: [MediaTrackInfo] {
        guard info.playMethod != .transcode else { return [] }
        return info.subtitleTracks.filter { $0.isExternal && $0.deliveryURL != nil }
    }

    /// Brings a transcode's text subtitles in once the picture is up
    /// (`LateSubtitles`): re-adds the files already downloaded to this fresh
    /// media, and starts — once per source — the background download of the
    /// rest, one after the other in the server's order so libVLC's ordinals
    /// are the positions in `vlcSubtitleTracks`. Called on every confirmed
    /// open; a file that fails takes its place as an empty track.
    private func attachLateSubtitles() {
        // A channel's subtitles are in its stream; there is no file to fetch.
        guard !isLive else { return }
        let tracks = LateSubtitles.tracks(of: info)
        // Before anything else, and with no tracks too: a download still
        // running for the PREVIOUS media must not land on this one.
        let key = tracks.isEmpty ? nil : LateSubtitles.cacheKey(of: info, itemId: itemId)
        if lateSubtitleKey != key {
            lateSubtitleTask?.cancel()
            lateSubtitleTask = nil
            lateSubtitleFiles = []
            lateSubtitleKey = key
        }
        guard let key else { return }
        lateSubtitlesAdded = 0
        for (position, file) in lateSubtitleFiles.enumerated() { addLateSubtitle(file, position: position) }
        scheduleLateSubtitleNotice()
        guard lateSubtitleTask == nil, lateSubtitleFiles.count < tracks.count else { return }
        let directory = lateSubtitleDirectory.appendingPathComponent(String(UInt(bitPattern: key.hashValue)), isDirectory: true)
        let started = Date()
        lateSubtitleTask = Task { [weak self] in
            for position in (self?.lateSubtitleFiles.count ?? 0)..<tracks.count {
                guard let url = tracks[position].deliveryURL else { return }
                let downloaded = await LateSubtitles.downloadWithRetries(url, position: position, into: directory)
                guard let self, !Task.isCancelled, !self.isTearingDown, self.lateSubtitleKey == key else { return }
                guard let file = downloaded ?? LateSubtitles.placeholderFile(in: directory) else { return }
                if downloaded == nil {
                    logger.error("CINEMAX-SUBS ▸ sous-titre [\(position, privacy: .public)] non reçu du serveur — piste vide")
                }
                self.lateSubtitleFiles.append(file)
                if self.mediaConfirmedOpen { self.addLateSubtitle(file, position: position) }
            }
            guard let self, !Task.isCancelled, self.lateSubtitleKey == key else { return }
            self.lateSubtitleTask = nil
            let seconds = String(format: "%.1f", Date().timeIntervalSince(started))
            logger.notice("CINEMAX-SUBS ▸ \(tracks.count, privacy: .public) sous-titres reçus après l'ouverture en \(seconds, privacy: .public) s")
        }
    }

    /// Adds one file to the running player — SELECTED when it is the one this
    /// opening wants: libVLC then selects the track it creates for it, with no
    /// ordinal looked up in a track list that may not be this media's yet.
    private func addLateSubtitle(_ file: URL, position: Int) {
        let wanted = pendingRememberedSubtitleOrdinal == position
        do {
            try player.addExternalTrack(from: file, type: .subtitle, select: wanted)
            lateSubtitlesAdded = position + 1
            if wanted {
                pendingRememberedSubtitleOrdinal = nil
                logger.notice("CINEMAX-SUBS ▸ sous-titre [\(position, privacy: .public)] ajouté et sélectionné")
            }
        } catch {
            logger.error("CINEMAX-SUBS ▸ sous-titre reçu mais refusé par le lecteur")
        }
    }

    /// Says so when the subtitle this opening wants is still on its way after
    /// `LateSubtitles.noticeDelay`: without it, a film that starts with no
    /// subtitles reads as subtitles being broken.
    private func scheduleLateSubtitleNotice() {
        lateSubtitleNotice?.cancel()
        lateSubtitleNotice = Task { [weak self] in
            try? await Task.sleep(for: LateSubtitles.noticeDelay)
            guard let self, !Task.isCancelled, !self.isTearingDown,
                  self.pendingRememberedSubtitleOrdinal != nil, self.lateSubtitleTask != nil else { return }
            self.showNotice(symbol: "captions.bubble", title: self.loc.localized("player.subtitles.preparing.title"),
                            message: self.loc.localized("player.subtitles.preparing.message"))
        }
    }

    /// Attaches the external subtitle files to `media` before it plays, through
    /// the loopback proxy when the stream itself goes through it (a pinned or
    /// black-holed host libVLC cannot reach directly). Low priority: the track
    /// SELECTION stays `applyServerTrackDefaultsIfNeeded`'s.
    private func attachExternalSubtitles(to media: Media) {
        for track in externalSubtitles {
            guard let delivery = track.deliveryURL else { continue }
            let url = usingProxy ? (proxiedURLIfUsable(for: delivery, token: info.authToken) ?? delivery) : delivery
            do {
                try media.addSlave(from: url, type: .subtitle, priority: 0)
            } catch {
                logger.error("CINEMAX-SUBS ▸ fichier externe non attaché (\(track.language ?? "?", privacy: .public))")
            }
        }
    }

    /// A remembered subtitle selected once libVLC lists it (see
    /// `pendingRememberedSubtitleOrdinal`), re-anchored like a pick when the media
    /// is already playing.
    private func applyPendingRememberedSubtitleIfListed() {
        guard let ordinal = pendingRememberedSubtitleOrdinal, ordinal < player.subtitleTracks.count else { return }
        // A transcode's wanted file is selected as it is added
        // (`addLateSubtitle`). Here only when it was added BEFORE the choice was
        // made, and only on a list that is this media's: the files given to it,
        // no more — never the previous media's list, still up during a rebuild.
        if info.playMethod == .transcode {
            guard ordinal < lateSubtitlesAdded, player.subtitleTracks.count == lateSubtitlesAdded else { return }
        }
        pendingRememberedSubtitleOrdinal = nil
        let track = player.subtitleTracks[ordinal]
        // While the resume seek is still to go out or settling, the clock reads
        // near 0: a re-anchor there would restart a resumed film from the top.
        // That seek re-delivers the captions anyway.
        if startSeekPending || seeks.isSettling {
            player.selectedSubtitleTrack = track
        } else {
            switchSubtitle(to: track)
        }
    }

    /// Checks the held subtitle decision once a burst of `.tracksChanged` is
    /// over, never inside it. Inside, every reading is transient: SwiftVLC
    /// refreshes its track cache in its OWN event task, so the presenter reads
    /// the state before its last selection, and libVLC itself shows the
    /// default-flagged track for a moment before an explicit selection wins —
    /// acting on those re-selected a remembered track up to 9 times per
    /// opening (bench, 2026-11-30).
    private func scheduleSubtitleHold() {
        subtitleHoldCheck?.cancel()
        subtitleHoldCheck = Task { [weak self] in
            try? await Task.sleep(for: SubtitleHoldPolicy.settleDelay)
            guard let self, !Task.isCancelled, !self.isTearingDown else { return }
            self.holdSubtitleDecision()
        }
    }

    /// Puts the held subtitle decision back when libVLC's selection disagrees
    /// with it (`SubtitleHoldPolicy`): libVLC selects the file's default-flagged
    /// track by itself after the opening decided, so an « off » or a restored
    /// track did not hold. The ONE place that re-asserts it: shortly after a
    /// burst of `.tracksChanged` (`scheduleSubtitleHold`), and every second.
    /// A bare assignment, never a re-anchor: a stale reading can make it
    /// re-select what is already selected.
    private func holdSubtitleDecision() {
        let tracks = player.subtitleTracks
        let selected = tracks.firstIndex(where: \.isSelected)
        let action = SubtitleHoldPolicy.action(
            held: heldSubtitle,
            engine: .init(
                selected: selected,
                listed: tracks.count,
                listIsCurrent: info.playMethod != .transcode || tracks.count == lateSubtitlesAdded,
                awaitingTrack: pendingRememberedSubtitleOrdinal != nil,
                isOpen: mediaConfirmedOpen
            ),
            corrections: subtitleCorrections
        )
        let wanted: String
        switch action {
        case .none:
            return
        case .unselect:
            wanted = "aucun"
            player.selectedSubtitleTrack = nil
        case .select(let ordinal):
            wanted = "[\(ordinal)] \(tracks[ordinal].language ?? "?")"
            player.selectedSubtitleTrack = tracks[ordinal]
        }
        subtitleCorrections += 1
        let engineChoice = selected.map { "[\($0)] \(tracks[$0].language ?? "?")" } ?? "aucun"
        logger.notice("CINEMAX-SUBS ▸ le lecteur avait pris \(engineChoice, privacy: .public), réaffirmé : \(wanted, privacy: .public)")
        if subtitleCorrections == SubtitleHoldPolicy.maxCorrections {
            logger.notice("CINEMAX-SUBS ▸ \(SubtitleHoldPolicy.maxCorrections, privacy: .public) réaffirmations sur ce média : plus aucune jusqu'au prochain choix")
        }
    }

    /// The title a pick is remembered for: the SERIES of an episode (every
    /// episode shares it), else the item itself — a film, resumed later.
    private var trackMemoryId: String { info.seriesId ?? itemId }

    /// Records a pick for the title being played.
    private func rememberForTitle(_ write: (TrackPreferenceStore, String, String) -> Void) {
        // A forced transcode carries ONE audio track (the server's pick) and
        // its own subtitle mapping: a pick there names no track of the file,
        // and must not reach the next episodes.
        guard info.playMethod != .transcode else { return }
        write(titleTracks, userId, trackMemoryId)
        // The account's copy, so the user's other devices get it too.
        TrackPreferenceSync.push(api: apiClient, userId: userId, store: titleTracks)
    }

    /// One line describing which audio track opened and why. Codec and
    /// language only — no URL, no token, nothing user-identifying.
    private func logAudioTrackChoice(applied: Int?, reason: String) {
        let serverDefault = info.selectedAudioIndex
        let catalogue = info.audioTracks.enumerated()
            .map { "[\($0.offset)] id=\($0.element.id) \($0.element.codec ?? "?")/\($0.element.language ?? "?")" }
            .joined(separator: " ")
        var appliedDescription = "aucun (choix du moteur conservé)"
        if let applied, applied < info.audioTracks.count {
            let track = info.audioTracks[applied]
            appliedDescription = "[\(applied)] \(track.codec ?? "?")/\(track.language ?? "?")"
            appliedDescription += " (\(reason))"
            // Not on a transcode: there the ordinal names the FILE's track while
            // libVLC plays the server's re-encoded one. `CINEMAX-RATE` is the
            // witness of what the engine really does.
            if info.playMethod != .transcode, TrueHDTempoPolicy.isTrueHD(track.codec) {
                appliedDescription += " — TrueHD, tempo 48001/48000"
            }
        }
        let summary = "défaut serveur=" + String(describing: serverDefault)
            + (pendingAudioOrdinal == nil ? " appliqué=" : " en attente=") + appliedDescription
            + " pistes=" + catalogue
        logger.notice("CINEMAX-AUDIO ▸ \(summary, privacy: .public)")
    }

    // MARK: - Playback

    /// Containers whose layout forces libVLC into a storm of HTTP range
    /// requests (index/metadata at EOF, not streaming-optimised). Over HTTP/2
    /// that rapid stream open/cancel can trip a reverse proxy (`peer stream
    /// error: Protocol error`) and cascade into app-wide timeouts. We route
    /// these through the loopback proxy, which re-fetches via URLSession with
    /// bounded concurrency — so the origin never sees the storm.
    private static let seekHeavyContainers: Set<String> = [
        "avi", "divx", "wmv", "asf", "flv", "vob", "mpg", "mpeg", "mpe", "m2v"
    ]

    /// The source container (server-reported, DirectPlay/DirectStream only) is
    /// one libVLC tends to flood the server with range requests for.
    private var sourceNeedsProxy: Bool {
        guard let raw = info.sourceContainer?.lowercased() else { return false }
        // `container` can be comma/space-joined ("mov,mp4") — match any token.
        return raw.split(whereSeparator: { $0 == "," || $0 == " " })
            .contains { Self.seekHeavyContainers.contains(String($0)) }
    }

    /// Single decision point for opening a *fresh* stream through the proxy:
    /// a probed black-hole, a prior direct failure this session, a
    /// seek-heavy container that would otherwise flood the server, or a
    /// pinned host:port (the LAN address, a self-signed public server) that
    /// libVLC cannot open direct. The pin is NOT sticky: it is re-read per
    /// open, so the give-up's `noteProxiedPlaybackFailed()` is unaffected.
    private var shouldRouteThroughProxy: Bool {
        #if DEBUG
        // Lets the proxy path be exercised on a network where the direct path
        // works — otherwise it is only reachable on a network that is already
        // broken, i.e. never on a dev machine. Set via
        // `simctl launch --setenv CINEMAX_FORCE_PROXY=1`.
        if ProcessInfo.processInfo.environment["CINEMAX_FORCE_PROXY"] != nil { return true }
        #endif
        return StreamTransportPolicy.shared.shouldStartOnProxy || sourceNeedsProxy
            || VLCStreamPresenter.targetIsPinned(info.url, isPinned: ServerTrustDelegate.shared.isPinned(trustKey:))
    }

    /// The ONE way this presenter obtains a loopback URL. Kept as a single choke
    /// point (fresh open, error retry, wake re-resolve, episode nav) even though
    /// it no longer filters: the proxy now registers the origin *directory*, so
    /// it serves an HLS tree as readily as a single file, and the manifest
    /// refusal that used to live here would defeat the only working path on a
    /// network where `getaddrinfo` fails.
    private func proxiedURLIfUsable(for target: URL, token: String?) -> URL? {
        StreamTransportPolicy.shared.proxiedURL(for: target, token: token)
    }

    /// The URL to open for `info` on all four open paths (fresh open, error
    /// retry, wake re-resolve, episode nav): through the loopback proxy when
    /// `tryProxy` and it can start, else direct. Where the token goes is
    /// `VLCStreamPresenter.streamURL`'s call, keyed on `didRetry` — the flag
    /// that bounds the retry, so the token comes back on exactly the one
    /// attempt that follows a failure, and only `noteMediaOpened()` stands it
    /// down again.
    private func streamOpenURL(for info: PlaybackInfo, tryProxy: Bool) -> (url: URL, viaProxy: Bool) {
        let isRetry = didRetry
        let token = info.authToken
        let opened: (url: URL, viaProxy: Bool)
        if tryProxy,
           let proxied = proxiedURLIfUsable(
               for: VLCStreamPresenter.streamURL(info.url, token: token, isRetry: isRetry, viaProxy: true),
               token: token
           ) {
            opened = (proxied, true)
        } else {
            opened = (VLCStreamPresenter.streamURL(info.url, token: token, isRetry: isRetry, viaProxy: false), false)
        }
        // Where the token went — never the token itself.
        let auth: String
        if opened.viaProxy, token?.isEmpty == false {
            auth = "en-tête"
        } else if VLCStreamPresenter.carriesApiKey(opened.url) {
            auth = "ApiKey dans l'URL"
        } else {
            auth = "aucun"
        }
        openStartedAt = Date()
        logger.notice("CINEMAX-STREAM ▸ ouverture \(isRetry ? "après échec" : "initiale", privacy: .public) voie=\(opened.viaProxy ? "proxy" : "directe", privacy: .public) jeton=\(auth, privacy: .public)")
        return opened
    }

    private func startPlayback() {
        hasValidTime = false
        resetLiveTimeline()
        didApplyServerTrackDefaults = false
        requestedAudioTrackId = nil // a fresh media: its track ids are its own
        requestedAudioTrackDeadline = nil
        lastEngineRateTarget = nil
        trackRestore = nil
        pendingRememberedSubtitleOrdinal = nil
        heldSubtitle = nil
        heldSubtitleIsPick = false
        subtitleCorrections = 0
        seeks.cancelPending()
        beginOpenLoading()
        mediaLengthMs = 0
        firstPlayStart = Date()
        usingProxy = false
        nextUpCancelledForThisItem = false
        resolvedSeriesName = nil
        resolvedIsEpisode = nil
        audioDelayMsState = 0
        subtitleDelayMsState = 0
        // Broken-IPv6 server (decided in the background), direct already
        // failed this session, or a seek-heavy container (AVI…): route via
        // the loopback proxy; fall back to the direct URL if it can't start.
        let (url, viaProxy) = streamOpenURL(for: info, tryProxy: shouldRouteThroughProxy)
        usingProxy = viaProxy
        guard let media = makeMedia(url) else { handlePlaybackError(); return }
        startEventLoop()
        activateSessionThenPlay(media)
        reporter?.reportStart(startTime: startTime)
        startProgressTimer()
        fetchSegments()
        startSleepTimerIfNeeded()
        fetchChapters()
    }

    /// Arms (or re-arms) the open watchdog. Cancelled the moment playback
    /// produces a length or a valid time, or on teardown / error / end.
    private func scheduleOpenWatchdog() {
        openWatchdog?.invalidate()
        // A channel waits for four encoded segments before its first picture
        // (`LivePlaybackPolicy.liveFirstOpenTimeout`).
        let timeout = didRetry
            ? Self.retryOpenTimeout
            : LivePlaybackPolicy.firstOpenTimeout(isLive: isLive, regular: Self.firstOpenTimeout)
        let t = Timer(timeInterval: timeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isTearingDown, !self.hasValidTime, self.lengthMs <= 0 else { return }
                logger.error("VLC open watchdog: media never became ready after \(self.elapsedSincePlay(), privacy: .public) — surfacing error")
                // Reported HERE, not only from the give-up branch: « Lecture
                // impossible » comes a whole retry later (15 s + 30 s), and a
                // viewer facing a spinner leaves before that. 2026-09-14, Apple
                // TV: after « précédent » the spinner never ended, the server
                // saw the episode start and the app go ~30 s later — and no
                // document, so nothing could say why the open hung.
                DiagnosticsUploader.send(reason: "open-timeout", engine: "vlc")
                self.handlePlaybackError()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        openWatchdog = t
    }

    private func cancelOpenWatchdog() {
        openWatchdog?.invalidate()
        openWatchdog = nil
    }

    /// The media libVLC is opening is an HLS playlist (the forced transcode of
    /// a seek-heavy container). Same test the proxy applies to what it forwards.
    private var isAdaptiveStream: Bool {
        CinemaxStreamProxy.isManifest(path: info.url.path)
    }

    /// The engine reports a failure (`.error`, `.encounteredError`, a stop
    /// short of the end). A rebuild already negotiating (stall net, stranded
    /// seek, wake) owns the recovery: the old engine winding down is not a
    /// second failure, and a retry now would race it — two `play(media)`
    /// against one player. If that negotiation fails, its own branch surfaces
    /// the error or arms the watchdog (`engineIsStopped` covers `.error`). The
    /// decision is `ReResolveGate`'s, unit-tested.
    private func handleEngineFailure(_ what: String) {
        guard reResolve.admitsEngineFailure else {
            failureStopPositionMs = nil
            logger.notice("\(what, privacy: .public) ignored — a re-resolve is already recovering this media")
            return
        }
        handlePlaybackError()
    }

    /// Nothing is opening or playing: the engine ended, is ending, or never
    /// started. What `PlaybackEndPolicy` calls `engineStopped` on a recheck.
    private var engineIsStopped: Bool {
        switch player.state {
        case .stopped, .stopping, .error, .idle: return true
        case .opening, .buffering, .playing, .paused: return false
        }
    }

    /// A never-opened HLS stop that landed inside the media-swap window could be
    /// the media we just replaced winding down. Ask the policy again once the
    /// window is over, with the engine's state at that moment: a swap has the
    /// new media opening by then, a failed open is still stopped. Without this,
    /// a fast manifest failure fell through to the open watchdog, which gives
    /// the retry 30 s.
    ///
    /// Tied to the `play()` the stop was measured against: a newer open (the
    /// retry, an episode nav, a wake re-resolve) moves `lastPlayStart`, and the
    /// recheck then does nothing. It never schedules another recheck.
    private func scheduleFailedOpenRecheck(after delay: TimeInterval) {
        guard let attempt = lastPlayStart else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.lastPlayStart == attempt else { return }
            let decision = PlaybackEndPolicy.decide(
                isTearingDown: self.isTearingDown,
                secondsSincePlayStart: Date().timeIntervalSince(attempt),
                currentMs: Int64(self.currentMs), lengthMs: Int64(self.lengthMs),
                mediaConfirmedOpen: self.mediaConfirmedOpen,
                isAdaptiveStream: self.isAdaptiveStream,
                engineStopped: self.engineIsStopped,
                isLive: self.isLive
            )
            guard decision == .failedOpen else { return }
            logger.error("VLC HLS stream of \(self.itemId, privacy: .public) still stopped after the swap window — retrying now")
            self.handlePlaybackError()
        }
    }

    /// When the current open was handed to libVLC — read once by
    /// `noteMediaOpened` for the permanent « ouvert en … s » line.
    private var openStartedAt: Date?

    /// The media is CONFIRMED open — a real length or a moving playhead, the
    /// only two signals libVLC gives that a demuxer actually exists. Stands the
    /// watchdog down, drops a stale error alert, and renews the retry budget so
    /// a later mid-stream drop still gets its one transparent reconnect.
    ///
    /// `didRetry` is renewed HERE and nowhere else on the success path: a bare
    /// `.playing` proves nothing (see `onEngineStateChanged`), and renewing on
    /// it turned "retry once" into an unbounded watchdog loop.
    private func noteMediaOpened() {
        // « La chaîne ne répond plus » is up over a STOPPED engine: a tick or
        // a length still queued from the stream given up on proves nothing,
        // and confirming it would take the alert down over a black screen.
        // Nor one queued from a stream released during a pause.
        guard !(isLive && (errorAlert != nil || liveReleasedWhilePaused)) else { return }
        // A live swap stopped the outgoing engine, but `stop()` is
        // asynchronous: a tick or a length already queued is that closed
        // stream's, and confirming it would take the spinner down for the
        // whole release wait and negotiation. The flag clears before the next
        // `play()`, so the new media confirms normally. An episode change is
        // the same for a film (`mediaSwapAwaitingPlay`).
        guard OpeningLoaderPolicy.acceptsConfirm(liveSwapInFlight: liveSwapInFlight,
                                                 mediaSwapAwaitingPlay: mediaSwapAwaitingPlay) else { return }
        let wasOpen = mediaConfirmedOpen
        // Behind « Lecture impossible »: what this late open may do is decided
        // before anything below treats it as an ordinary one.
        if playbackGaveUp, !wasOpen, !acceptsLateOpen() { return }
        #if os(tvOS)
        // A zap made with the HUD hidden: the picture is up, say which
        // channel it is. `skipHUD` sits on `view` and takes no focus, so the
        // HUD stays hidden and the next up / down still zaps.
        if isLive, let opening = currentOpening, OpeningLoaderPolicy.postsChannelPill(
            hudHidden: controlsContainer.alpha == 0, firstOpenScreenNamedIt: openingHidHUD) {
            showSkipHUD(liveOpeningTitle((opening.id, opening.fallbackName)), duration: 2.5)
        }
        #endif
        // The channel reached, for VoiceOver (« Ouverture de … » was said at the start).
        if isLive, let opening = currentOpening {
            announceLive(liveOpeningTitle((opening.id, opening.fallbackName)))
        }
        endLiveOpening()
        cancelOpenWatchdog()
        // Only an OPEN takes a stale alert down (a stalled handshake that
        // recovered after the watchdog surfaced it). This runs on every time
        // tick: a give-up on a media that is still open — a rebuild net with
        // its budget spent (`giveUpAfterSpentRecovery`) — must not be dismissed
        // by the next tick of a clock that kept running.
        if !wasOpen { recoverFromErrorIfNeeded() }
        // Permanent: « it takes ages to start » is otherwise invisible in an
        // export — the open succeeds, nothing fails, nothing is logged.
        if !wasOpen, let started = openStartedAt {
            openStartedAt = nil
            let seconds = String(format: "%.1f", Date().timeIntervalSince(started))
            logger.notice("CINEMAX-STREAM ▸ ouvert en \(seconds, privacy: .public) s (\(self.info.playMethod == .transcode ? "transcodage" : "direct", privacy: .public))")
        }
        didRetry = false
        // Releases the spinner gate — see `clearLoadingIfOpen()`. The engine
        // state that follows (`.playing` / a time tick) does the actual hiding.
        mediaConfirmedOpen = true
        if !wasOpen {
            attachLateSubtitles()
            // The held subtitle decision is checked only once the media is open.
            scheduleSubtitleHold()
        }
        // A demuxer provably exists now, so the chapter-strip garnish can have
        // the network.
        if let startThumbnails = pendingChapterThumbnails {
            pendingChapterThumbnails = nil
            startThumbnails()
        }
        // The `.playing` that a group would normally answer with `Ready` fires
        // BEFORE this point and is refused there (the playhead isn't real yet),
        // so without a report here nothing would ever leave `Waiting` on a
        // group that starts from zero — no settle window is armed in that case.
        // A group opening at a resume offset is still settling and stays
        // silent; its own settle reports.
        if !wasOpen {
            announceSyncPlayReadyIfPositionIsReal(isPlaying: player.state == .playing, opened: true)
            if let started = onPlaybackStarted {
                onPlaybackStarted = nil
                started()
            }
        }
    }

    /// Called by `RemoteCommandController` when the Siri Remote / Lock Screen /
    /// CarPlay play-pause command fires. Reveals the HUD on tvOS so the user
    /// gets visual feedback (HUD often hidden when the press lands here —
    /// that's exactly when `pressesBegan` doesn't reach the controller).
    private func handleRemotePlayPause() {
        playPauseTapped()
        #if os(tvOS)
        // Not behind the info panel (`TVPressRouting.playPauseUnderInfoPanel`).
        if !infoPanelVisible { revealControls() }
        #endif
    }

    @objc private func playPauseTapped() {
        // `pauseIntended` first: a pause queued behind a blocked input leaves
        // the state `.playing`, and a second tap must then mean « play ».
        let willPlay = pauseIntended || !enginePlaying
        // In a SyncPlay group the tap is a request to the server, not a local
        // action: emit it and let the echoed command move every participant's
        // playhead together. The center glyph + icon still flip for immediate
        // feedback; the engine follows when the echo lands.
        if syncPlay.isInGroup {
            if willPlay { syncPlay.userDidPlay() } else { syncPlay.userDidPause() }
        } else {
            if willPlay { enginePlay() } else { enginePause() }
        }
        flashCenterGlyph(playing: willPlay)
        #if os(iOS)
        setPlayPauseIcon(playing: willPlay)
        #endif
        scheduleHideControls()
    }

    // MARK: - Remote control (inbound Playstate, #176)

    /// Applies a transport command another Jellyfin session sent this device.
    /// `RemotePlaystateRouter` has already refused it while a Watch Together
    /// group owns the playhead, which is why nothing here goes through
    /// `syncPlay`. Returns whether the command was applied (for the router's
    /// `CINEMAX-REMOTE` log line).
    private func applyRemotePlaystate(_ command: RemotePlaystateCommand) -> Bool {
        guard !isTearingDown else { return false }
        switch command.kind {
        case .pause:
            return setPlayingFromRemote(false)
        case .unpause:
            return setPlayingFromRemote(true)
        case .playPause:
            return setPlayingFromRemote(!enginePlaying)
        case .seek:
            // A channel seeks inside its timeshift window once it has one
            // (the funnel restarts its session at the clamped target) — never
            // behind « La chaîne ne répond plus », where nothing plays.
            guard !isLive || (liveTimeline != nil && errorAlert == nil) else { return false }
            // Through `engineSeek`, the funnel every seek path shares: the
            // near-end clamp (libVLC refuses a seek to `lengthMs` and never
            // recovers) and the settle window that holds the spinner. Refused
            // before the demuxer exists — the resume seek owns that window,
            // and libVLC would drop a seek into a media not yet open.
            // Nor during an opening (`OpeningLoaderPolicy.acceptsUserSeek`),
            // checked before `cancelPending`, which would drop the resume
            // seek's settle.
            guard let ticks = command.seekPositionTicks, mediaConfirmedOpen,
                  OpeningLoaderPolicy.acceptsUserSeek(screenUp: openingLoader.isOnScreen,
                                                      startSeekPending: startSeekPending) else { return false }
            // A local ±N burst still waiting to commit must not land after it.
            seeks.cancelPending()
            // A seek the viewer asked for, from another device: a refusal
            // rebuilds like a local scrub would (`handleStrandedSeek`).
            seeks.engineSeek(Int32(clamping: ticks / 10_000), byUser: true)
            refreshTimeUISoon()
            return true
        case .stop:
            // The close button's exit, so `viewWillDisappear` owns the stop
            // report + teardown as for any dismissal. Asked of the PRESENTING
            // controller: an alert or picker stacked on top of the player would
            // otherwise absorb the dismissal and leave the player standing.
            (presentingViewController ?? self).dismiss(animated: true)
            return true
        case .nextTrack:
            if isLive { return zapLive(forward: true) }
            guard episodeNavigator != nil, let next = nextEpisode else { return false }
            navigateToEpisode(next)
            return true
        case .previousTrack:
            if isLive { return zapLive(forward: false) }
            guard episodeNavigator != nil, let previous = previousEpisode else { return false }
            navigateToEpisode(previous)
            return true
        }
    }

    /// Same visible feedback as a local press (`playPauseTapped`), minus its
    /// SyncPlay branch — a remote command never reaches here in a group.
    private func setPlayingFromRemote(_ play: Bool) -> Bool {
        if play { enginePlay() } else { enginePause() }
        flashCenterGlyph(playing: play)
        #if os(iOS)
        setPlayPauseIcon(playing: play)
        #endif
        return true
    }

    // MARK: - SyncPlay ("Watch Together")

    /// Binds this presenter to the shared SyncPlay controller — **always**, not
    /// only when a group already exists.
    ///
    /// It used to be `bindSyncPlayIfNeeded`, guarded on `isInGroup` and run once
    /// at open, which meant a player already running when the user joined a
    /// group never received the bridge: the group formed server-side, the
    /// transport stayed local, nothing synchronised, and nothing reported an
    /// error. Binding unconditionally and letting the controller's own
    /// `isInGroup` guards be the no-op is what makes joining mid-playback work
    /// at all — and it is the only ordering that has no wrong moment.
    private func bindSyncPlay() {
        syncPlay.bindPlayback(SyncPlayController.PlaybackBridge(
            play: { [weak self] in self?.enginePlay() },
            pause: { [weak self] in self?.enginePause() },
            seekMs: { [weak self] ms in self?.seekForGroup(ms) },
            positionMs: { [weak self] in Int(self?.currentMs ?? 0) },
            stop: { [weak self] in self?.enginePause() }, // v1: pause on server Stop
            headingMs: { [weak self] in
                guard let self else { return 0 }
                if self.startSeekPending { return Int((self.startTime ?? 0) * 1000) }
                return Int(self.seeks.pendingTargetMs ?? self.seeks.settlingTargetMs ?? self.currentMs)
            },
            itemId: { [weak self] in self?.episodeOnItsWay ?? self?.itemId ?? "" }
        ), openedAt: syncPlayTitleCount)
        syncPlay.onSessionChanged = { [weak self] in self?.refreshSyncPlayHUD() }
        refreshSyncPlayHUD()
    }

    /// The group moved. Before the film has a clock, or its start seek left,
    /// that IS where it starts: a seek sent to the engine then was lost, or
    /// undone by the start seek.
    private func seekForGroup(_ ms: Int) {
        // The engine still holds the episode left.
        guard episodeOnItsWay == nil else { return }
        guard SyncPlayJoinStart.movesTheStart(hasTicked: hasValidTime, startSeekPending: startSeekPending) else {
            seeks.engineSeek(Int32(clamping: ms))
            return
        }
        startTime = ms > 0 ? Double(ms) / 1000 : nil
        didSeekToStart = startTime == nil
    }

    /// Tells the group we are ready — but only from a position the engine has
    /// actually reached. See `SyncPlayReadyPolicy`, which carries the measured
    /// reasoning: a `Ready` sent off libVLC's first `.playing` reported `0`
    /// while the group sat at 1:36, and the server rebuilt the group's clock
    /// 96 s into the future around it, leaving every transport button dead.
    ///
    /// `seeks.isSettling` is the "a seek is still settling" test; the
    /// settle closes with its own report (`reportSeekSettled`), which knows the
    /// arrival position. `startSeekPending` covers the window BEFORE that, where
    /// the media is open and nothing is settling only because the resume seek
    /// has not been emitted yet — `onEngineTimeChanged` waits for `lengthMs`.
    private func announceSyncPlayReadyIfPositionIsReal(isPlaying: Bool, opened: Bool = false) {
        guard syncPlay.isInGroup else { return }
        guard SyncPlayReadyPolicy.shouldAnnounceReady(
            mediaConfirmedOpen: mediaConfirmedOpen,
            startSeekPending: startSeekPending,
            isSeekSettling: seeks.isSettling
        ) else { return }
        syncPlay.reportReady(isPlaying: isPlaying, opened: opened)
    }

    /// A resume position was asked for and the engine has not been sent there
    /// yet. Deliberately not `!didSeekToStart` on its own: that flag is only
    /// ever set from the seek branch, so on a start with no resume offset
    /// (`startTime == nil`) it stays false for the whole session — and a group
    /// beginning at zero would then never announce itself at all.
    private var startSeekPending: Bool {
        !didSeekToStart && (startTime ?? 0) > 0
    }

    /// The position every report must carry instead of the engine's (see
    /// `PlaybackReporter.heldPositionSeconds`, which holds the rule and its
    /// measured reasons). The resume seek counts as pending until it is sent —
    /// initial open, wake re-resolve, or a mid-film retry once it has re-armed
    /// `startTime`. The clock is unreliable before a re-open has produced a
    /// demuxer (between `beginOpenLoading()` and the retry's own `startTime`
    /// write the dead engine reads 0) and while a rebuild negotiates (the old
    /// media winding down reads 0 with `mediaConfirmedOpen` still true), nor
    /// once playback gave up (`playbackGaveUp`: same open flag, clock at 0). An
    /// episode swap zeroes `lastKnownPositionMs`, so a new episode reports its
    /// own playhead. A resume seek GIVEN UP (`givenUpResumeSeconds`) is held
    /// like a pending one, the film then playing from 0.
    private var pendingResumeSecondsForReport: Double? {
        heldPositionSeconds(holdingGivenUpResume: true)
    }

    /// `holdingGivenUpResume: false` is where the viewer really is — what a
    /// recovery re-opens at: a rebuild must not jump a viewer watching from
    /// 0:20 to a given-up resume at 2:10 (the reports still hold it).
    private func heldPositionSeconds(holdingGivenUpResume: Bool) -> Double? {
        PlaybackReporter.heldPositionSeconds(
            endedAtMs: endedAtMs,
            pendingResumeSeconds: PlaybackReporter.heldResumeSeconds(
                pending: startSeekPending ? startTime : nil,
                givenUp: holdingGivenUpResume ? givenUpResumeSeconds : nil
            ),
            settlingTargetMs: seeks.uncommittedTargetMs ?? seeks.heldTargetMs,
            engineClockReliable: PlaybackReporter.engineClockReliable(
                mediaConfirmedOpen: mediaConfirmedOpen,
                rebuildNegotiating: reResolve.isNegotiating,
                gaveUp: playbackGaveUp
            ),
            lastKnownMs: lastKnownPositionMs
        )
    }

    /// Where a rebuild net, a feed re-anchor, a track or speed change and the
    /// wake path take the viewer back to, and what the HUD shows — the reports'
    /// held position, never the raw clock (see
    /// `PlaybackRetryPolicy.netRebuildFromMs`) — less a given-up resume.
    private var rebuildPositionMs: Int32 {
        PlaybackRetryPolicy.netRebuildFromMs(
            heldSeconds: heldPositionSeconds(holdingGivenUpResume: false),
            clockMs: currentMs
        )
    }

    /// Repaints presence, the waiting overlay and any arrival/departure line.
    /// Driven by the controller's `onSessionChanged`, so it covers joining and
    /// leaving mid-playback as well as the initial state.
    private func refreshSyncPlayHUD() {
        let inGroup = syncPlay.isInGroup
        let participants = syncPlay.participants

        syncPlayPresence.isHidden = !inGroup
        if inGroup {
            syncPlayPresence.update(
                participants: participants,
                state: syncPlay.groupState,
                you: syncPlay.currentUserName,
                youLabel: loc.localized("syncplay.you"),
                accent: Self.accentColor()
            )
        }

        // Name arrivals and departures against the previous render — the
        // controller reports the list, not the delta.
        if inGroup, !syncPlayLastParticipants.isEmpty {
            let before = Set(syncPlayLastParticipants), after = Set(participants)
            if let joined = after.subtracting(before).sorted().first {
                syncPlayEvents.flash(loc.localized("syncplay.event.joined", joined))
            } else if let left = before.subtracting(after).sorted().first {
                syncPlayEvents.flash(loc.localized("syncplay.event.left", left))
            }
        }
        syncPlayLastParticipants = inGroup ? participants : []

        // The group is held while somebody buffers. Saying so is the difference
        // between a wait and what reads as a frozen player.
        // Delayed on the way IN, immediate on the way out — the same shape as
        // `SeekMachine.spinnerDelay`, and for the same reason: a group re-enters
        // `Waiting` on every synced seek while participants re-buffer, which for
        // a healthy group is routine and sub-second, so showing it at once
        // makes ordinary seeking flash a full-screen scrim over the picture.
        syncPlayWaitingWork?.cancel()
        syncPlayWaitingWork = nil
        if syncPlay.isWaitingForParticipants {
            syncPlayWaiting.configure(
                title: loc.localized("syncplay.waiting.title"),
                subtitle: loc.localized("syncplay.waiting.subtitle")
            )
            let work = DispatchWorkItem { [weak self] in self?.showSyncPlayWaiting(true) }
            syncPlayWaitingWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.syncPlayWaitingDelay, execute: work)
        } else {
            showSyncPlayWaiting(false)
        }
        if !inGroup { syncPlayEvents.cancel() }
    }

    private func showSyncPlayWaiting(_ visible: Bool) {
        syncPlayWaiting.setVisible(visible)
        refreshSpinnerVisibility()
    }

    /// The player is a fixed dark surface with no `ThemeManager` in reach, so
    /// the accent is read straight from its stored key. Rainbow resolves to its
    /// static stand-in — a UIKit HUD has no hue phase to follow.
    private static func accentColor() -> UIColor {
        let raw = UserDefaults.standard.string(forKey: SettingsKey.accentColor)
            ?? SettingsKey.Default.accentColor
        let option = AccentOption(rawValue: raw) ?? .green
        return .cinemaHex(option.palette.accentDark)
    }

    // MARK: - Closing while in a group (#175)

    /// The one way this presenter closes itself. `origin` says who asked, which
    /// is what decides whether a Watch Together member is asked first — see
    /// `SyncPlayLeaveConfirmation`. The interactive swipe keeps its own
    /// `dismiss(animated: false)` (the slide IS the exit animation) and asks
    /// through `askBeforeLeavingGroupIfNeeded` directly.
    private func closePlayer(_ origin: SyncPlayLeaveConfirmation.CloseOrigin) {
        if askBeforeLeavingGroupIfNeeded(origin) { return }
        dismiss(animated: true)
    }

    /// Raises « Quitter la séance ? » when this close would leave a group the
    /// viewer never said to leave. Returns `true` when the close became that
    /// question — the caller must then NOT dismiss.
    ///
    /// The alert only ever presents over the player. It is a separate
    /// presentation whose own dismissal is its own (`isBeingDismissed` is true
    /// on the ALERT, never on this controller), and presenting it does not
    /// take the player's view out of the hierarchy, so `viewWillDisappear`'s
    /// teardown — and with it `playerDidClose` → `leaveGroup` — runs only
    /// when « Quitter la séance » calls the same `dismiss` as before. That
    /// handler runs after the alert has gone, which is what lets `dismiss`
    /// target this controller rather than the alert (the error and sleep
    /// alerts already rely on it). « Annuler » changes nothing: playback is not
    /// paused and the group is not touched.
    @discardableResult
    private func askBeforeLeavingGroupIfNeeded(_ origin: SyncPlayLeaveConfirmation.CloseOrigin) -> Bool {
        guard SyncPlayLeaveConfirmation.mustConfirm(isInGroup: syncPlay.isInGroup, origin: origin) else {
            return false
        }
        // Already asking: a second request (✕ tapped twice, Menu mashed) is the
        // same question, never a second alert stacked on the first.
        if leaveConfirmationAlert != nil { return true }
        syncPlay.trace("fermeture du lecteur : confirmation demandée")
        let alert = UIAlertController(
            title: loc.localized("syncplay.leaveConfirm.title"),
            message: loc.localized("syncplay.leaveConfirm.message"),
            preferredStyle: .alert
        )
        // `.cancel`: that is the action the tvOS Menu button maps to.
        alert.addAction(UIAlertAction(title: loc.localized("action.cancel"), style: .cancel) { [weak self] _ in
            guard let self else { return }
            self.leaveConfirmationAlert = nil
            // The Menu press that cancelled must not also reach the peel.
            self.lastMenuHandledAt = Date()
            self.syncPlay.trace("fermeture du lecteur : annulée — la séance continue")
        })
        alert.addAction(UIAlertAction(title: loc.localized("syncplay.leaveConfirm.leave"), style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.leaveConfirmationAlert = nil
            self.syncPlay.trace("fermeture du lecteur : séance quittée")
            self.dismiss(animated: true)
        })
        leaveConfirmationAlert = alert
        present(alert, animated: true)
        return true
    }

    /// Detaches from the controller and, since v1 ties the group's lifetime to
    /// the player, leaves the group — unless the group moved to another title,
    /// whose player takes over. Called from `teardown`, i.e. on EVERY
    /// close — a user close has been confirmed upstream by `closePlayer`.
    private func unbindSyncPlay() {
        syncPlay.onSessionChanged = nil
        syncPlayWaitingWork?.cancel()
        syncPlayWaitingWork = nil
        syncPlayWaiting.setVisible(false, animated: false)
        syncPlayEvents.cancel()
        syncPlayLastParticipants = []
        syncPlay.playerDidClose(openedAt: syncPlayTitleCount)
    }

    /// A user-initiated seek. In a group it becomes a server Seek request (the
    /// echo does the actual engine seek); otherwise it seeks locally.
    ///
    /// `byUser: false` is the auto-skip, which routes like a user seek (so a
    /// group follows it) but is the app's own decision — it must not arm the
    /// stranded-seek rebuild (`handleStrandedSeek`).
    private func userEngineSeek(ms: Int32, byUser: Bool = true) {
        if syncPlay.isInGroup {
            syncPlay.userDidSeek(toMs: Int(max(0, ms)))
        } else {
            seeks.engineSeek(ms, byUser: byUser)
        }
    }

    // MARK: - Episode navigation

    /// `isAutoplay` marks the next episode starting BY ITSELF: the end of the
    /// one before (`handlePlaybackEnded`) or its credits skipped automatically
    /// (`updateSkipButton`). It selects the recovery surface used when the
    /// negotiation fails (see `handleFailedEpisodeNav`) and keeps the sleep
    /// timer counting (`SleepTimerPolicy`). Every other caller is a choice.
    ///
    /// `around`: the previous / next to follow from there on when the player's
    /// own does not know the episode (`EpisodePanelPick`). Taken up with the
    /// episode, so an opening that fails leaves the navigation as it was.
    ///
    /// `startSeconds`: a pick's resume point. Every other caller opens at 0.
    private func navigateToEpisode(
        _ ref: EpisodeRef, isAutoplay: Bool = false,
        around newNavigator: EpisodeNavigator? = nil, startSeconds: Double? = nil
    ) {
        // Only navigable when the episode-nav graph is present.
        guard let navigator = newNavigator ?? episodeNavigator else { return }
        // No zap behind « La chaîne ne répond plus » (an inbound next /
        // previous, the lock screen): its open would take the alert down and
        // play behind it. « Réessayer » or « Fermer » first.
        if info.isLive, errorAlert != nil { return }
        // The menu's rows address the outgoing episode's tracks.
        closeOptionPanelForMediaChange()
        navGeneration += 1
        episodeNavTarget = (ref.id, navGeneration)
        // A retry in flight is abandoned by this nav; if the nav then fails,
        // nothing is playing and nothing would end the retry's spinner.
        let abandonedRetry = pendingRetryToken != nil
        pendingRetryToken = nil // a retry of the media being replaced is moot
        let gen = navGeneration
        // Leaving a LIVE channel: its stream is released (ONE close at once,
        // beside the stop report — the reporter's) BEFORE the next one is negotiated, so a
        // tuner-limited server has the tuner back when it is asked for the
        // next channel. Armed synchronously, before the first await: the
        // outgoing stream dies once closed, and `beginOpenLoading` is what
        // makes the end gate ignore its stop (`lastPlayStart = nil`) — the
        // error retry arms it before its await for the same reason.
        // The SWAP MECHANICS (engine stopped, open loading armed, the release
        // awaited before negotiating, swaps chained) key on the stream being
        // a channel's too: a channel whose source forgot `isInfiniteStream`
        // has its stream closed by that same stop (the reporter's release is
        // `isLive || isChannel`), and on the film branch the old engine ran
        // on a closed stream and nothing was awaited. The HUD's MODE stays
        // `isLive`'s (`applyLiveMode`).
        let leavingLive = LivePlaybackPolicy.leavesThroughLiveSwap(isLive: info.isLive, isChannel: info.isChannel)
        let release: Task<Void, Never>?
        var releaseTimeout = PlaybackReporter.liveReleaseTimeout
        // The swap this zap overtakes, if any: its negotiation may still be
        // open on the server (see `liveSwapTask`).
        let previousSwap = leavingLive ? liveSwapTask?.task : nil
        if leavingLive {
            // Another channel: its own one re-negotiation.
            liveDidRenegotiate = false
            let swapRelease = beginLiveSwap(gen: gen)
            release = swapRelease.release
            releaseTimeout = swapRelease.timeout
            // The HUD moves to the target now, so the next press counts from it.
            headLiveZap(to: ref, navigator: navigator)
        } else {
            release = reporter?.reportStop(reason: .episodeSwap)
            progressTimer?.invalidate()
        }
        let swap = Task { [weak self] in
            guard let self else { return }
            // Every exit of this zap ends its live swap — only if it is still
            // the current one (`endLiveSwap` checks), so a zap overtaken by a
            // newer one never clears the newer one's flag. A hand-off to the
            // error path clears it FIRST (below): with the flag up,
            // `failureAction` would answer `.ignore` and the spinner turn on.
            defer { if leavingLive { self.endLiveSwap(gen) } }
            if leavingLive {
                // Chained: the overtaken swap's open is released (awaited in
                // its own Task) before this one negotiates — a one-stream
                // tuner would refuse the next channel otherwise.
                await Self.awaitBounded(previousSwap, seconds: Self.liveSwapChainTimeout)
                // Overtaken while waiting: skip the negotiation altogether,
                // so there is nothing of ours to release.
                guard !self.isTearingDown, gen == self.navGeneration else { return }
                await self.reporter?.awaitLiveRelease(release, timeout: releaseTimeout)
                // Closed meanwhile, or another zap took over: that one owns
                // the screen (and its own release) — nothing to undo here.
                guard !self.isTearingDown, gen == self.navGeneration else { return }
            }
            // Navigator yields the new prev/next graph synchronously (pure index
            // lookups, no network) — this presenter owns the negotiation, with
            // the VLC device profile.
            let nav = navigator(ref.id)
            let vlcInfo: PlaybackInfo
            do {
                vlcInfo = try await self.apiClient.getPlaybackInfo(
                    itemId: ref.id, userId: self.userId, maxBitrate: self.maxBitrate,
                    mediaSourceId: CardPlayTargetResolver.sourceToOpen(
                        itemId: ref.id, explicitSourceId: nil, startTime: startSeconds
                    )
                )
            } catch {
                logger.error("VLC episode nav: failed to negotiate \(ref.id, privacy: .public)")
                // This zap's network work is over: a re-open started from the
                // failure below must not wait on it (it would wait on itself).
                if leavingLive { self.endLiveSwap(gen) }
                self.handleFailedEpisodeNav(
                    gen: gen, isAutoplay: isAutoplay, abandonedRetry: abandonedRetry,
                    restricted: { if case JellyfinError.contentRestricted = error { return true } else { return false } }(),
                    targetTitle: ref.title
                )
                return
            }
            // Dismissed mid-nav, or a newer nav superseded this one: applying
            // would resurrect playback / interleave two episodes' state.
            guard !self.isTearingDown, gen == self.navGeneration else {
                // Nobody has seen this negotiation (`info` still names the
                // channel left): a live stream it opened would never be closed.
                // Awaited, inside this Task: the swap chained behind this one
                // negotiates only once it is closed.
                // A channel whose source forgot `isInfiniteStream` holds a
                // live stream too (`isChannel`).
                if vlcInfo.isLive || vlcInfo.isChannel { await self.releaseUnseenSession(vlcInfo) }
                return
            }
            // Again: a menu or « Épisodes » opened DURING the negotiation (the
            // second press of a double-click lands on the button the panel
            // handed the focus back to) was built on the outgoing episode (A23).
            self.closeOptionPanelForMediaChange()
            self.itemId = ref.id
            self.episodeNavTarget = nil
            self.onScreenTitle = ref.title
            // The heading channel is the one on screen from here on.
            self.liveZapTarget = nil
            self.info = vlcInfo
            self.mediaToken += 1
            self.startTime = startSeconds
            self.givenUpResumeSeconds = nil // the outgoing episode's
            self.didSeekToStart = (startSeconds == nil)
            self.pauseIntended = false // a paused episode does not open the next one paused
            self.dismissSleepPrompt()
            self.hasValidTime = false
            self.lastKnownPositionMs = 0 // don't resume a retry at the old episode's position
            #if os(iOS)
            self.tabletopThumbnail = nil // the old episode's picture (M4-13)
            #endif
            self.seeks.cancelPending() // a queued skip must not seek the new episode
            self.didRetry = false
            self.retryLoop = RetryLoopGuard() // another film, another count
            self.didReportEnd = false
            self.didApplyServerTrackDefaults = false
            self.requestedAudioTrackId = nil // a fresh media: its track ids are its own
            self.requestedAudioTrackDeadline = nil
            self.lastEngineRateTarget = nil
            // Another episode: the server's defaults, unless the viewer picked
            // tracks by hand earlier in the series (`TrackPreference`).
            self.trackRestore = nil
            self.pendingRememberedSubtitleOrdinal = nil
            self.heldSubtitle = nil
            self.heldSubtitleIsPick = false
            self.subtitleCorrections = 0
            self.mediaLengthMs = 0
            // Per-file state: the countdown card baked in the old "next" title,
            // and delays compensate per-file mux drift. Speed persists.
            self.tearDownNextUpCard()
            self.resolvedSeriesName = nil // fetchChapters re-resolves for the new episode
            self.resolvedIsEpisode = nil
            self.audioDelayMsState = 0
            self.subtitleDelayMsState = 0
            // Only a pick's: a channel's may have been rebuilt meanwhile (its star).
            if let newNavigator { self.episodeNavigator = newNavigator }
            self.previousEpisode = nav?.0
            self.nextEpisode = nav?.1
            self.refreshEpisodeButtons()
            self.titleLabel.text = ref.title
            // Carry the proxy across episodes when the server needs it.
            let (url, viaProxy) = self.streamOpenURL(
                for: vlcInfo, tryProxy: self.usingProxy || self.shouldRouteThroughProxy
            )
            self.usingProxy = viaProxy
            guard let media = self.makeMedia(url) else {
                if leavingLive { self.endLiveSwap(gen) }
                self.handlePlaybackError()
                return
            }
            // Again even when leaving a live channel (armed at entry, and its
            // engine stopped there — `stop()` is asynchronous, so a late event
            // of the old channel is still possible until this point).
            self.beginOpenLoading()
            // A film's / an episode's next open (previous / next, Next Up)
            // shows its screen, built from the new negotiation's item.
            if !leavingLive {
                self.mediaSwapAwaitingPlay = true
                self.showMediaOpening(.episodeChange, title: ref.title)
            }
            // The episode we're leaving can have died during a device sleep, which
            // also deactivated the session — re-assert it before opening the next
            // one, or libVLC's aout loops on `CannotStartPlaying` and the autoplay
            // lands on a black frame. No pre-hop guard needed: everything from the
            // `isTearingDown` check above to here is one main-actor slice, so a
            // teardown's `deactivate()` can't be enqueued ahead of this activation.
            await PlaybackAudioSession.activate()
            // No release here, even for a live `vlcInfo`: it is `self.info`
            // since above, so whatever superseded this zap owns its release
            // — a newer zap's or `reopenLive`'s `reportStop` (a live info's
            // re-resolve IS a `reopenLive`), the teardown's `reportStop`. A
            // release here would be a second close of the same open.
            guard !self.isTearingDown, gen == self.navGeneration else { return }
            if leavingLive {
                // From the `play()` on, a failure is the new channel's own.
                self.endLiveSwap(gen)
                self.livePausedAt = nil
                if self.releaseSwapIfBackgrounded() { return }
            }
            self.lastPlayStart = Date()
            self.mediaSwapAwaitingPlay = false
            try? self.player.play(media)
            self.scheduleOpenWatchdog()
            self.refreshTimeUISoon()
            self.reporter?.resetTicking()
            self.reporter?.reportStart(startTime: startSeconds)
            self.startProgressTimer()
            self.fetchSegments()
            // A zap, and an episode that starts by itself, are not a new
            // viewing session: the timer keeps counting.
            if SleepTimerPolicy.rearmsOnItemChange(
                isAutomatic: isAutoplay, leavingLive: leavingLive, isRunning: self.sleepActive
            ) {
                self.startSleepTimerIfNeeded()
            }
            self.fetchChapters()
            self.applyLiveMode()
            self.refreshLiveProgramme()
            self.remoteCommands.attach(
                previous: self.previousEpisode, next: self.nextEpisode,
                hasNavigator: true
            )
            self.nowPlaying.attach(
                itemId: ref.id, title: ref.title,
                subtitle: vlcInfo.isLive ? self.liveShownProgramme : nil,
                durationSeconds: nil, isLive: vlcInfo.isLive
            )
            // tvOS: a channel zapped with the HUD hidden keeps it hidden — with
            // the HUD up, up / down move focus instead of zapping, so raising
            // it here would turn the viewer's next up / down into a dead press.
            // The zap said where it went with « Ouverture de … » meanwhile.
            #if os(tvOS)
            let keepHUDHidden = vlcInfo.isLive && self.controlsContainer.alpha == 0
            #else
            let keepHUDHidden = false
            #endif
            if !keepHUDHidden {
                self.showControls()
                self.scheduleHideControls()
            }
        }
        // Assigned before the Task's first slice runs (same main-actor turn).
        if leavingLive { liveSwapTask = (gen: gen, task: swap) }
    }

    /// Negotiation for the target episode failed (offline blip, server hiccup).
    /// `navigateToEpisode` has already closed the server session
    /// (`reporter?.reportStop()`) and killed the 1 s heartbeat at entry, so
    /// without this the player is left in a half-dead state: frozen resume
    /// position, no sleep-timer / skip-segment / now-playing ticks, and — on the
    /// manual path — a Next button that just looks broken.
    ///
    /// - manual nav: the current episode is still playing, so recovery is
    ///   deliberately NON-terminal — re-open the session at the live position,
    ///   restart the heartbeat, and flash the transient centre HUD.
    /// - autoplay at end of episode: nothing is playing any more, so there is no
    ///   session to restore. Surface a terminal alert with a single dismiss
    ///   action, mirroring `showEndOfSeriesOverlay`'s end-of-playback precedent.
    private func handleFailedEpisodeNav(
        gen: Int, isAutoplay: Bool, abandonedRetry: Bool, restricted: Bool = false, targetTitle: String
    ) {
        // A teardown, or a newer nav that already re-armed the timers, owns the
        // session now — recovering here would double-arm / resurrect state.
        guard !isTearingDown, gen == navGeneration else { return }
        episodeNavTarget = nil
        // Refused by the age cap (`getPlaybackInfo`): in a Watch Together group
        // this participant can never follow the group onto that episode, and
        // the group would wait for its `Ready` for ever — leave, as the fiche
        // does for a restricted join.
        if restricted, syncPlay.isInGroup { syncPlay.leaveGroup() }
        // A failed ZAP: « the one on screen keeps playing » does not hold — the
        // channel left was stopped and its stream closed at the zap's entry, so
        // no `reportStart` on it (that would re-arm a closed session, and the
        // next stop would close the stream a second time). Say which channel
        // failed, then re-open the one that was playing, ONCE: `reopenLive`'s
        // own failure ends on « La chaîne ne répond plus », never back here.
        // `info` / `itemId` still name the channel left (the zap failed before
        // assigning them); previous / next and the title, moved to the target
        // at the press (`headLiveZap`), come back to it in `reopenLive`.
        // A channel whose source forgot `isInfiniteStream` (`isChannel`,
        // regular HUD) too: its swap stop closed its stream (the reporter's
        // release), so re-arming it here would close it a second time.
        if isLive || info.isChannel {
            let failure = restricted ? loc.localized("detail.restricted.title") : loc.localized("player.live.zapFailed", targetTitle)
            showSkipHUD(failure, duration: 2.5)
            announceLive(failure)
            reopenLive(reason: restricted ? "zap refused by the age cap" : "zap failed")
            return
        }
        guard !isAutoplay else {
            // The engine already stopped; re-latch the end guard so a stray
            // `.stopped` can't stack a second alert behind this one.
            didReportEnd = true
            let alert = UIAlertController(
                title: loc.localized(restricted ? "detail.restricted.title" : "player.episodeNav.failed"),
                message: loc.localized(restricted ? "detail.restricted.subtitle" : "player.episodeNav.failed.message"),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: loc.localized("playback.error.close"), style: .runByMenu(iOS: .default)) { [weak self] _ in
                self?.closePlayer(.system)
            })
            presentPlayerAlert(alert, isWanted: { [weak self] in gen == self?.navGeneration })
            return
        }
        // "The episode on screen keeps playing" does not hold when this nav
        // abandoned an error retry: the retry's watchdog was cancelled and its
        // token just cleared, so nothing could ever end its spinner. That retry
        // was the one allowed attempt, so the error path surfaces the alert —
        // before any session is re-armed under it. Deliberately scoped to that
        // case: an initial open still in flight keeps its own watchdog, and a
        // finished episode must not be reopened.
        guard !abandonedRetry else {
            handlePlaybackError()
            return
        }
        reporter?.resetTicking()
        reporter?.reportStart(startTime: pendingResumeSecondsForReport ?? Double(currentMs) / 1000.0)
        startProgressTimer()
        showSkipHUD(loc.localized(restricted ? "detail.restricted.title" : "player.episodeNav.failed"), duration: 1.8)
    }

    #if os(tvOS)
    // MARK: - « Épisodes » (Apple TV)

    /// nil: no button. An episode, with the navigation previous / next need —
    /// a pick opens through the same path.
    private var episodePanelTarget: EpisodePanelTarget? {
        guard episodeNavigator != nil else { return nil }
        return EpisodePanelTarget(item: info.item, isLive: info.isLive || info.isChannel)
    }

    private func configureEpisodesButton() {
        TVEpisodePanel.styleCapsule(tvEpisodesButton, title: loc.localized("player.episodes"), symbol: "rectangle.stack")
        tvEpisodesButton.translatesAutoresizingMaskIntoConstraints = false
        tvEpisodesButton.addTarget(self, action: #selector(episodesTapped), for: .primaryActionTriggered)
    }

    @objc private func episodesTapped() {
        guard !episodePanelOpen, !isTearingDown, let target = episodePanelTarget else { return }
        hideControlsWorkItem?.cancel()
        let panel = episodePanel ?? makeEpisodePanel()
        setEpisodePanelShown(true, animated: true)
        // The corner it covers; both come back by themselves (`updateSkipButton`).
        activeSegmentType = nil
        setSkipButtonVisible(false, change: .segmentLeft)
        nextUpCard?.hide()
        episodeLoader.open(target)
        panel.revealCurrent()
        panel.wantsCardFocus = true
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func makeEpisodePanel() -> TVEpisodePanel {
        // The page margin of the bar and of the title.
        let panel = TVEpisodePanel(margin: view.safeAreaInsets.left + 64)
        panel.alpha = 0
        panel.isHidden = true
        panel.onPickEpisode = { [weak self] in self?.pickEpisode($0) }
        panel.onPickSeason = { [weak self] in self?.episodeLoader.select(seasonId: $0) }
        panel.onRetry = { [weak self] in self?.episodeLoader.retry() }
        controlsContainer.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: controlsContainer.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: controlsContainer.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: controlsContainer.bottomAnchor),
            panel.heightAnchor.constraint(equalToConstant: TVEpisodePanel.height)
        ])
        controlsContainer.layoutIfNeeded()
        episodePanel = panel
        return panel
    }

    /// Menu, the episode on screen picked, or the media changing underneath:
    /// back to the button that opened it, the HUD on its timer again.
    private func closeEpisodePanel() {
        guard episodePanelOpen else { return }
        setEpisodePanelShown(false, animated: true)
        optionPanelOpener = tvEpisodesButton
        defer { optionPanelOpener = nil } // once the focus update has read it
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        scheduleHideControls()
    }

    /// The bar, buttons and chapters step aside for the panel, and come back:
    /// faded and out of the focus map, their layout untouched.
    private func setEpisodePanelShown(_ shown: Bool, animated: Bool) {
        guard shown != episodePanelOpen, let panel = episodePanel else { return }
        episodePanelOpen = shown
        if !shown { episodeLoader.cancel() }
        let transport: [UIView] = [tvTransportScrim, tvScrub, timeLabel, durationLabel, controlBar, chapterScroll]
        scrubPreview.isHidden = true
        for view in [tvScrub, controlBar, chapterScroll] { view.isUserInteractionEnabled = !shown }
        refreshChapterGuide()
        panel.isUserInteractionEnabled = shown
        panel.isHidden = false
        let offstage = MotionEffects.isEnabledNow
            ? CGAffineTransform(translationX: 0, y: CinemaMotion.overlaySlideDistance) : .identity
        if shown { panel.transform = offstage }
        let changes = {
            transport.forEach { $0.alpha = shown ? 0 : 1 }
            panel.alpha = shown ? 1 : 0
            panel.transform = shown ? .identity : offstage
        }
        let done: (Bool) -> Void = { [weak self] _ in
            if self?.episodePanelOpen == false { panel.isHidden = true }
        }
        guard animated else {
            changes()
            done(true)
            return
        }
        UIView.animate(withDuration: shown ? CinemaMotion.overlaySlide : CinemaMotion.overlaySlideOut, delay: 0,
                       options: [shown ? .curveEaseOut : .curveEaseIn, .beginFromCurrentState],
                       animations: changes, completion: done)
    }

    private var episodePanelRows: [EpisodePanelRow] {
        episodeLoader.rows(playhead: lengthMs > 0 ? Double(currentMs) / Double(lengthMs) : nil)
    }

    private func renderEpisodePanel() {
        guard episodePanelOpen, !isTearingDown, let panel = episodePanel else { return }
        let rows = episodePanelRows
        let raw = UserDefaults.standard.string(forKey: SettingsKey.accentColor) ?? SettingsKey.Default.accentColor
        // Off by default, so an absent key reads right.
        let hidesSpoilers = UserDefaults.standard.bool(forKey: SettingsKey.detailHideSpoilers)
        let palette = (AccentOption(rawValue: raw) ?? .green).palette
        let onFill = AccentLabelContrast.prefersDarkLabel(hex: palette.containerDark) ? AccentLabelContrast.darkLabel : 0xFFFFFF
        panel.render(EpisodePanelContent(
            seasons: episodeLoader.seasons, selectedSeasonId: episodeLoader.selectedSeasonId,
            rows: rows, phase: episodeLoader.phase,
            strings: EpisodePanelStrings(
                title: loc.localized("player.episodes"), current: loc.localized("player.episodes.current"),
                watched: loc.localized("accessibility.episode.watched"),
                loading: loc.localized("player.episodes.loading"), empty: loc.localized("player.episodes.empty"),
                failed: loc.localized("player.episodes.failed"), retry: loc.localized("action.retry"),
                unnamedEpisode: loc.localized("detail.episode"), unnamedSeason: loc.localized("detail.season")
            ),
            colors: EpisodePanelColors(accent: Self.accentColor(), fill: .cinemaHex(palette.containerDark), onFill: .cinemaHex(onFill)),
            detail: { [loc] detail in
                switch detail {
                case .current: loc.localized("player.episodes.current")
                case .remaining(let minutes): loc.remainingTime(minutes: minutes)
                case .runtime(let minutes): loc.localized("detail.runtime.min", minutes)
                }
            },
            images: Dictionary(rows.compactMap { row in
                row.imageURL(imageBuilder, hidesSpoilers: hidesSpoilers).map { (row.id, $0) }
            }, uniquingKeysWith: { first, _ in first }),
            imageToken: info.authToken
        ))
        // The cards (or « Réessayer ») just landed: the focus was waiting.
        if panel.wantsCardFocus {
            panel.layoutIfNeeded()
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
    }

    private func pickEpisode(_ id: String) {
        let rows = episodePanelRows
        guard episodePanelOpen, let row = rows.first(where: { $0.id == id }) else { return }
        let pick = EpisodePanelPick.decide(
            row, current: episodeNavigator, series: episodeLoader.seriesRefs,
            season: rows.map { EpisodeReference(id: $0.id, name: $0.title) }
        )
        closeEpisodePanel()
        guard case .play(let ref, let navigator, let startSeconds) = pick else { return }
        // A Watch Together group has its own position: a pick follows previous
        // / next there, from 0.
        navigateToEpisode(ref, around: navigator, startSeconds: syncPlay.isInGroup ? nil : startSeconds)
    }
    #endif

    // MARK: - Live TV: zapping and the programme

    /// Previous / next on a live channel (HUD, lock screen, inbound command):
    /// the neighbour of the channel the player is HEADING to, so quick
    /// presses advance one channel each — the chained swaps then skip the
    /// overtaken ones — instead of all aiming at the neighbour of the channel
    /// still on screen.
    @discardableResult
    private func zapLive(forward: Bool) -> Bool {
        // Refused behind the give-up alert (`navigateToEpisode`): an inbound
        // command reports that nothing happened.
        guard errorAlert == nil, let navigator = episodeNavigator,
              let target = LiveChannelNavigation.zapTarget(from: liveHeadingId, forward: forward, navigator: navigator)
        else { return false }
        navigateToEpisode(target)
        return true
    }

    /// A channel picked in the « Chaînes » panel / strip: the SAME entry as
    /// previous / next (`navigateToEpisode` → the chained live swap, one close
    /// per open), so quick picks behave like quick presses. Picking the
    /// channel already headed to does nothing.
    private func zapLive(to channel: LiveChannel) {
        guard isLive, case .zap(let ref) = LiveChannelPick.decide(channel, headingId: liveHeadingId) else { return }
        navigateToEpisode(ref)
    }

    /// A zap starts (`navigateToEpisode`, leaving a channel): previous / next,
    /// the title, the lock-screen buttons and the programme describe the
    /// target from the press on. `returnLiveHeadingToScreen` undoes it.
    private func headLiveZap(to ref: EpisodeRef, navigator: EpisodeNavigator) {
        liveZapTarget = ref
        #if os(iOS)
        // The film bar must not show the channel left while the next opens.
        tabletopThumbnail = nil
        #endif
        let around = navigator(ref.id)
        showLiveNavigation(title: ref.title, previous: around?.0, next: around?.1)
        showLiveOpening(of: ref.id, fallbackName: ref.title)
        renderLiveProgramme()
        refreshLiveProgramme()
    }

    /// The zap in flight is abandoned (its negotiation failed, a re-open took
    /// over): back to the channel `itemId` names — the one that re-opens.
    private func returnLiveHeadingToScreen() {
        guard liveZapTarget != nil else { return }
        liveZapTarget = nil
        let around = episodeNavigator?(itemId)
        showLiveNavigation(title: onScreenTitle, previous: around?.0, next: around?.1)
        renderLiveProgramme()
        refreshLiveProgramme()
    }

    private func showLiveNavigation(title: String, previous: EpisodeRef?, next: EpisodeRef?) {
        previousEpisode = previous
        nextEpisode = next
        refreshEpisodeButtons()
        titleLabel.text = title
        liveNavigationTitle = title
        // The lock-screen buttons capture their destination: re-armed, or
        // they keep aiming at the neighbour of the channel left.
        remoteCommands.attach(previous: previous, next: next, hasNavigator: true)
        #if os(iOS)
        refreshTabletopValues()
        #endif
    }

    /// `openingLoader` shows the open of `channelId` (zap, re-open, first open).
    private func showLiveOpening(of channelId: String, fallbackName: String) {
        // Said once per wait: the watchdog's silent re-negotiation of the
        // channel already waited for does not say « Ouverture de … » again.
        let announces = OpeningLoaderPolicy.announcesOpening(of: channelId, waiting: openingWait)
        currentOpening = OpeningRequest(kind: .channel, id: channelId, fallbackName: fallbackName)
        endOpeningHold()
        renderOpeningLoader()
        // The screen is not an element anyone swipes to: say it.
        if announces {
            announceLive(loc.localized("player.live.opening", liveOpeningTitle((channelId, fallbackName))))
        }
    }

    /// « En pause » over a stopped engine (`OpeningLoaderPolicy.showsLivePause`).
    private var showsLivePause: Bool {
        !isTearingDown && OpeningLoaderPolicy.showsLivePause(
            isLive: isLive, released: liveReleasedWhilePaused, pauseIntended: pauseIntended,
            alertShowing: errorAlert != nil)
    }

    /// The stream was released during a pause: the opening screen, saying
    /// « En pause », instead of the black a stopped engine leaves. It keeps
    /// the request of an open, so the play press (or a zap) goes on to
    /// « Ouverture… » on the same screen; every path that clears
    /// `liveReleasedWhilePaused` takes it down through `updateOpeningLoader`.
    private func showLivePause() {
        guard showsLivePause else { return }
        currentOpening = OpeningRequest(kind: .channel, id: itemId, fallbackName: onScreenTitle)
        endOpeningHold()
        renderOpeningLoader()
        sayLivePause()
    }

    /// Said once per release, when the app is in front: a release made on the
    /// way to the background is said on the way back.
    private func sayLivePause() {
        guard showsLivePause, !livePauseSaid, UIApplication.shared.applicationState == .active,
              let words = openingLoader.accessibilityLabel else { return }
        livePauseSaid = true
        announceLive(words)
    }

    /// The channel an open announces, « number · name » as everywhere else
    /// (`LiveChannelNavigation.title`); the zap's own title while the list
    /// does not know it.
    private func liveOpeningTitle(_ opening: (id: String, fallbackName: String)) -> String {
        // The same source as the screen's own title (`liveOpeningChannel`):
        // what is said and what is shown never name two channels.
        OpeningLoaderPolicy.content(channelId: opening.id, fallbackTitle: opening.fallbackName,
                                        channel: liveOpeningChannel(opening.id), now: Date()).title
    }

    /// A live announcement for VoiceOver, QUEUED behind the one being
    /// spoken: « Impossible d'ouvrir … » is followed in the same run-loop turn
    /// by the re-open's « Ouverture de … », and a fast open by the channel's
    /// name — a plain announcement cut the previous one off at once.
    private func announceLive(_ text: String) {
        UIAccessibility.post(notification: .announcement, argument: NSAttributedString(
            string: text, attributes: [.accessibilitySpeechQueueAnnouncement: true]))
    }

    /// An open has shown its media: nothing left to announce — the opening
    /// screen fades out over the picture.
    private func endLiveOpening() {
        guard currentOpening != nil else { return }
        currentOpening = nil
        openingHidHUD = false
        cancelOpeningArtwork()
        // The confirm can come up to 1 s before the first frame: the screen
        // stays until a picture is really up (or a bounded fallback).
        if openingLoader.isOnScreen {
            holdOpeningScreenUntilPicture(resuming: !isLive && (startTime ?? 0) > 0)
        }
        updateOpeningLoader(loading: loadingIndicator.isAnimating)
    }

    private func liveChannel(_ id: String) -> LiveChannel? {
        liveChannelList.first { $0.id == id }
    }

    /// Keeps the screen up from the confirm until libVLC has DISPLAYED a
    /// picture of this media at its start position (`OpeningPictureHold`:
    /// the counter grown past its value at the confirm, or at a resume's
    /// settle), polled every 50 ms; `voutChanged` was tried first and let the
    /// screen go one black frame early with Reduce Motion (no fade to hide
    /// it). Bounded by `pictureFallback` from the settle (an audio-only item)
    /// and `resumeFallback` while a resume seek has not settled; a user pause
    /// lets it go at once. The release reason is logged.
    private func holdOpeningScreenUntilPicture(resuming: Bool) {
        let confirmedAt = Date()
        openingConfirmedAt = confirmedAt
        openingHoldTask?.cancel()
        var hold = OpeningPictureHold(confirmedAt: confirmedAt, resuming: resuming,
                                      counterNow: player.statistics?.displayedPictures ?? 0)
        openingHoldTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !self.isTearingDown, self.openingConfirmedAt == confirmedAt else { return }
                // A resume has settled once its start seek has been sent and
                // the playhead moves again (`SeekMachine`).
                let settled = !self.startSeekPending && !self.seeks.isSettling
                if let release = hold.sample(settled: settled, counter: self.player.statistics?.displayedPictures ?? 0,
                                             paused: self.pauseIntended && !self.pauseAwaitsPicture, now: Date()) {
                    let elapsed = String(format: "%.2f", Date().timeIntervalSince(confirmedAt))
                    logger.info("opening screen let go: \(String(describing: release), privacy: .public) after \(elapsed, privacy: .public) s (resume \(resuming, privacy: .public))")
                    self.endOpeningHold()
                    self.updateOpeningLoader(loading: self.loadingIndicator.isAnimating)
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func endOpeningHold() {
        openingConfirmedAt = nil
        openingHoldTask?.cancel()
        openingHoldTask = nil
    }

    /// The channel an open shows: the player's own list, else — a first
    /// open, before that list's read lands — the « TV » store's, already in
    /// memory. Never a request.
    private func liveOpeningChannel(_ id: String) -> LiveChannel? {
        liveChannel(id) ?? liveFavourites?.store.channels.first { $0.id == id }
    }

    // MARK: - Live TV: the channel's favourite star

    /// A channel opened with its list and the favourites' owner: the star
    /// exists (iOS cluster / deck block, tvOS info-panel row). Fixed for the
    /// player's life but for `isLive` — `applyLiveMode` re-applies it.
    private var offersFavourite: Bool { isLive && liveChannels != nil && liveFavourites != nil }

    /// The star the channel headed to shows: the tap not yet answered, else
    /// the owner's flag (`LiveTvStore.favourites`) on the last list read.
    /// `nil` while the list does not name that channel (the star is then
    /// disabled — there is nothing to toggle yet).
    private var shownFavourite: Bool? {
        let id = liveHeadingId
        if let pending = favouritePending, pending.channelId == id { return pending.value }
        guard let favourites = liveFavourites, let channel = liveChannel(id) else { return nil }
        return favourites.isFavorite(channel)
    }

    /// Dresses the star for the mode and the state — the ONE writer of its
    /// glyph and labels. Called by every list read and zap
    /// (`renderLiveProgramme`), each layout re-dress, and each tap.
    private func renderFavourite() {
        let shown = shownFavourite
        let isFavourite = shown ?? false
        let symbol = isFavourite ? "star.fill" : "star"
        #if os(iOS)
        if layoutMode == .tabletop {
            favouriteButton.configuration = TabletopHUDStyle.block(
                symbol: symbol, pointSize: 22, title: loc.localized("liveTv.filter.favourites"))
        } else {
            configureIOS(favouriteButton, symbol, pt: 17, "", compact: true)
        }
        favouriteButton.accessibilityLabel = isFavourite ? hudA11y.removeFavourite : hudA11y.addFavourite
        favouriteButton.isEnabled = shown != nil
        #else
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: symbol,
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold))
        cfg.title = loc.localized(isFavourite ? "detail.favorite.remove" : "detail.favorite.add")
        cfg.imagePadding = 10
        cfg.baseForegroundColor = .white
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20)
        infoPanelFavouriteButton.configuration = cfg
        // A short label when the row is wider than the screen (it scrolls
        // then, `infoPanelScroll`): « Favoris », the star's fill saying which;
        // VoiceOver keeps the whole action.
        if !infoPanelFavouriteButton.isHidden, view.bounds.width > 0,
           infoPanelStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width
            > view.bounds.width - 2 * Self.infoPanelSideMargin {
            cfg.title = loc.localized("liveTv.filter.favourites")
            infoPanelFavouriteButton.configuration = cfg
        }
        infoPanelFavouriteButton.accessibilityLabel = isFavourite ? hudA11y.removeFavourite : hudA11y.addFavourite
        infoPanelFavouriteButton.isEnabled = shown != nil
        #endif
    }

    /// The star: written through the ONE owner (the page and the list see the
    /// same flag), shown at once; a failure is put back by the owner, which
    /// toasts it. Once the toggle returns, the zapping follows the new order
    /// and the glyph is the fresh list's.
    @objc private func favouriteTapped() {
        guard offersFavourite, let favourites = liveFavourites,
              let channel = liveChannel(liveHeadingId), let current = shownFavourite else { return }
        favouriteTapCount &+= 1
        let tap = favouriteTapCount
        favouritePending = FavouritePending(channelId: channel.id, value: !current, tap: tap)
        renderFavourite()
        Task { [weak self] in
            await favourites.toggle(channel)
            guard let self, !isTearingDown else { return }
            reorderAfterFavourite(tap: tap)
        }
    }

    /// After a star: previous / next — and the lock-screen buttons and the
    /// panel — follow the FRESH list (favourites first: the ONE order), or a
    /// zap would go one way while the panel shows the other. Re-reads the
    /// provider (the write dropped its cache; the owner's re-read filled it);
    /// only the last read started applies, against the channel headed to
    /// when it lands. A list without that channel keeps the zapping as it is.
    /// The tap's pending glyph is let go only then: the owner's own flag has
    /// already given way to ITS re-read, and the player's list is the one the
    /// glyph is read on. Nothing else is touched: no restart, release or
    /// timeline here.
    private func reorderAfterFavourite(tap: Int) {
        guard isLive, let provider = liveChannels else {
            if favouritePending?.tap == tap { favouritePending = nil }
            renderFavourite()
            return
        }
        favouriteReadGeneration &+= 1
        let generation = favouriteReadGeneration
        Task { [weak self] in
            let fresh = await provider()
            guard let self, !isTearingDown, favouriteReadGeneration == generation else { return }
            if favouritePending?.tap == tap { favouritePending = nil }
            if isLive, let rebuilt = LiveChannelNavigation.rebuiltAfterStar(heading: liveHeadingId, fresh: fresh),
               let navigator = rebuilt.navigator {
                episodeNavigator = navigator
                previousEpisode = rebuilt.previous
                nextEpisode = rebuilt.next
                refreshEpisodeButtons()
                // The lock-screen buttons capture their destination.
                remoteCommands.attach(previous: rebuilt.previous, next: rebuilt.next, hasNavigator: true)
            }
            // The panel / strip, the programme and the star: the same list
            // (renders the star; an empty answer keeps the list shown).
            _ = applyLiveChannelList(fresh, readFor: liveHeadingId)
            renderFavourite()
        }
    }

    // MARK: - Live TV: the « Chaînes » panel (iOS) and strip (tvOS)

    private lazy var channelsPanelStrings = LiveChannelPanelStrings { [self] key in loc.localized(key) }

    /// A channel the player can list AND zap from: the « Chaînes » button
    /// (iOS) and the strip (tvOS) exist for it only. The navigator too — a
    /// pick goes through `navigateToEpisode`, which does nothing without one
    /// (a channel missing from the list its caller built the navigation on).
    private var offersChannelList: Bool { isLive && liveChannels != nil && episodeNavigator != nil }

    #if os(iOS)
    private var channelsSurfaceOpen: Bool { channelsPanelHost != nil }
    #else
    private var channelsSurfaceOpen: Bool { channelStripVisible }
    #endif

    private var channelsPanelPhase: LiveChannelPanelPhase {
        .phase(channelCount: liveChannelList.count, hasLoaded: liveChannelListLoaded)
    }

    /// The logo the HUD itself shows (same width, same tag: one cache entry).
    private func channelLogoURL(_ channel: LiveChannel) -> URL? {
        channel.logoTag.map { imageBuilder.imageURL(itemId: channel.id, imageType: .primary, maxWidth: 120, tag: $0) }
    }

    /// Re-renders an open panel / strip from the list and the heading — called
    /// by `renderLiveProgramme`, i.e. on every read that lands and every zap.
    private func refreshChannelsPanel() {
        guard channelsSurfaceOpen else { return }
        #if os(iOS)
        channelsPanelHost?.rootView = makeChannelsPanel()
        #else
        renderChannelStrip()
        #endif
    }

    /// A row picked: the panel closes, the channel opens (`LiveChannelPick`).
    /// VoiceOver is not moved back to the button: the opening is announced.
    private func pickChannel(_ channel: LiveChannel) {
        closeChannelsSurface(returnFocus: false)
        zapLive(to: channel)
    }

    /// Closes the panel / strip and hands the HUD back to its timer.
    private func closeChannelsSurface(returnFocus: Bool = true) {
        guard channelsSurfaceOpen else { return }
        #if os(iOS)
        dismissChannelsPanel(returnFocus: returnFocus)
        #else
        hideChannelStrip()
        #endif
        if controlsVisible { scheduleHideControls() }
    }

    #if os(iOS)
    private func makeChannelsPanel() -> LiveChannelPanel {
        LiveChannelPanel(
            channels: liveChannelList,
            currentId: liveHeadingId,
            onPick: { [weak self] channel in self?.pickChannel(channel) },
            hasLoaded: liveChannelListLoaded,
            accent: Color(uiColor: Self.accentColor()),
            strings: channelsPanelStrings,
            logoURL: { [weak self] channel in self?.channelLogoURL(channel) },
            onClose: { [weak self] in self?.closeChannelsSurface() }
        )
    }

    @objc private func channelsTapped() {
        if channelsSurfaceOpen { closeChannelsSurface() } else { openChannelsPanel() }
    }

    /// Hosts the panel over the picture. The HUD stays up behind it and does
    /// not auto-hide while it is open (`scheduleHideControls`); a pick, its ✕,
    /// the button again or a tap on the picture closes it.
    private func openChannelsPanel() {
        guard offersChannelList, !channelsSurfaceOpen, !isTearingDown else { return }
        hideControlsWorkItem?.cancel()
        let host = UIHostingController(rootView: makeChannelsPanel())
        host.view.backgroundColor = .clear
        host.overrideUserInterfaceStyle = .dark
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        channelsPanelHost = host
        // Modal for VoiceOver: the HUD behind it is out of reach while it is up.
        host.view.accessibilityViewIsModal = true
        placeChannelsPanel()
        view.layoutIfNeeded()
        host.view.alpha = 0
        if MotionEffects.isEnabledNow { host.view.transform = channelsPanelOffstage() }
        UIView.animate(withDuration: CinemaMotion.overlaySlide, delay: 0, options: [.curveEaseOut]) {
            host.view.alpha = 1
            host.view.transform = .identity
        }
        // A fresh read at each opening — the client's 60 s cache makes it
        // cheap — while the list already held shows at once.
        refreshLiveProgramme()
        UIAccessibility.post(notification: .screenChanged, argument: host.view)
    }

    private func dismissChannelsPanel(returnFocus: Bool = true) {
        guard let host = channelsPanelHost else { return }
        let offstage = MotionEffects.isEnabledNow ? channelsPanelOffstage() : .identity
        channelsPanelHost = nil
        // The constraints leave with the view, after the fade.
        channelsPanelConstraints = []
        host.willMove(toParent: nil)
        UIView.animate(withDuration: CinemaMotion.overlaySlideOut, delay: 0, options: [.curveEaseIn]) {
            host.view.alpha = 0
            host.view.transform = offstage
        } completion: { _ in
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        if returnFocus, !channelsButton.isHidden, controlsVisible {
            UIAccessibility.post(notification: .screenChanged, argument: channelsButton)
        }
    }

    private func channelsPanelPlacement(size: CGSize) -> LiveChannelPanelPlacement {
        .placement(tabletop: layoutMode == .tabletop,
                   regularWidth: traitCollection.horizontalSizeClass == .regular,
                   viewSize: size)
    }

    /// Where the panel slides in from: its own side.
    private func channelsPanelOffstage() -> CGAffineTransform {
        let distance = CinemaMotion.overlaySlideDistance
        switch channelsPanelPlacement(size: view.bounds.size) {
        case .trailing: return CGAffineTransform(translationX: distance, y: 0)
        case .bottomSheet, .lowerHalf: return CGAffineTransform(translationX: 0, y: distance)
        }
    }

    /// The panel's rect for the current layout: the right side (landscape,
    /// iPad), the lower part (iPhone portrait), the deck (table mode).
    /// Re-run on every layout switch and size transition while it is open.
    private func placeChannelsPanel(size: CGSize? = nil) {
        guard let panel = channelsPanelHost?.view else { return }
        NSLayoutConstraint.deactivate(channelsPanelConstraints)
        let size = size ?? view.bounds.size
        let safe = view.safeAreaLayoutGuide
        switch channelsPanelPlacement(size: size) {
        case .trailing:
            // 40 %, 360 at most — and never past the centre + 48 pt, so
            // play / pause (centred) stays clear of it: on a landscape iPhone
            // 350 pt still covered half of its glyph (simulator, 2026-11-27);
            // the bound gives ≈ 320 pt there, 360 on an iPad.
            let width = panel.widthAnchor.constraint(equalToConstant: min(360, size.width * 0.40))
            width.priority = .defaultHigh
            channelsPanelConstraints = [
                panel.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
                panel.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
                panel.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
                width,
                panel.leadingAnchor.constraint(greaterThanOrEqualTo: view.centerXAnchor, constant: 48)
            ]
        case .bottomSheet:
            channelsPanelConstraints = [
                panel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
                panel.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
                panel.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
                panel.heightAnchor.constraint(equalToConstant: size.height * 0.55)
            ]
        case .lowerHalf:
            // The deck's own margins (`makeTabletopHUDConstraints`).
            channelsPanelConstraints = [
                panel.topAnchor.constraint(equalTo: view.centerYAnchor, constant: 18),
                panel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 18),
                panel.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -18),
                panel.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -6)
            ]
        }
        NSLayoutConstraint.activate(channelsPanelConstraints)
    }
    #else
    private func renderChannelStrip() {
        let now = Date()
        let current = liveHeadingId
        let rows = liveChannelList.map { LiveChannelRow(channel: $0, currentId: current, now: now) }
        let token = info.authToken
        let logos = Dictionary(liveChannelList.compactMap { channel in
            channelLogoURL(channel).map { (channel.id, (url: $0, token: token)) }
        }, uniquingKeysWith: { first, _ in first })
        channelStrip.render(rows: rows, phase: channelsPanelPhase, strings: channelsPanelStrings,
                            accent: Self.accentColor(), logos: logos)
        // The cards may have just landed (the list was loading): focus goes
        // to the current channel, once.
        if channelStripWantsFocus, controlsContainer.alpha > 0 {
            controlsContainer.layoutIfNeeded()
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
    }

    /// The strip's entry point: `.revealWithChannels` (select on a channel,
    /// HUD hidden) calls this BEFORE revealing the HUD, so the reveal's focus
    /// pass lands on the current channel rather than on the control bar.
    private func showLiveChannels() {
        guard offersChannelList else { return }
        channelStripVisible = true
        channelStripWantsFocus = true
        channelStrip.isHidden = false
        channelStripGuide.isEnabled = true
        renderChannelStrip()
        renderOpeningLoader()
        controlsContainer.layoutIfNeeded()
        // A fresh read at each opening (60 s client cache), the list held
        // meanwhile on screen.
        refreshLiveProgramme()
    }

    private func hideChannelStrip() {
        guard channelStripVisible else { return }
        channelStripVisible = false
        channelStripWantsFocus = false
        channelStrip.isHidden = true
        channelStripGuide.isEnabled = false
        renderOpeningLoader()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }
    #endif

    /// The programme title last rendered (nil: none shown).
    private var liveShownProgramme: String?
    /// The title the zap (or the open) gave the channel headed to — « 2 · Banc
    /// Ciné » — while the list does not know it (`LiveDeckTitle`'s fallback).
    private var liveNavigationTitle: String?

    /// The ONE place `LivePlaybackPolicy.hiddenControls` reaches the views.
    /// Called at open and after every swap (zap or re-open), and — for the
    /// view half — by `applyHUDStyle`, which re-dresses the same buttons on
    /// every layout switch. With `isLive` false it puts the regular HUD back:
    /// the same player instance can be reused, and a film must never keep
    /// live furniture. A flip of liveness rebuilds the active constraint set
    /// (the settings row and the transport widths depend on it).
    private func applyLiveMode() {
        #if os(iOS)
        if let built = liveLayoutBuiltFor, built != isLive { applyLayoutMode(force: true) }
        #endif
        applyLiveVisibility()
        renderLiveProgramme()
    }

    /// Re-reads the channel list (`liveChannels`) for the channel headed to,
    /// renders it, then sleeps until the next read: just after the
    /// programme's end, shortly again while the list — cached 60 s by the
    /// client, which this provider cannot bypass — still answers with the
    /// ended one, every minute without a guide (`programmeRefreshDelay`). One
    /// read at a time: a newer call (a zap, a re-open) cancels it.
    private func refreshLiveProgramme() {
        liveProgrammeTask?.cancel()
        liveProgrammeTask = nil
        guard isLive, let provider = liveChannels else { return }
        let channelId = liveHeadingId
        // Weak all along: a programme an hour long must not keep a closed
        // player alive through its sleep.
        liveProgrammeTask = Task { [weak self] in
            let channels = await provider()
            guard !Task.isCancelled,
                  let delay = self?.applyLiveChannelList(channels, readFor: channelId) else { return }
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.refreshLiveProgramme()
        }
    }

    /// A read landed: keep it, render, and say when to read again — nil when
    /// another channel is headed to by now (that zap reads its own).
    private func applyLiveChannelList(_ channels: [LiveChannel], readFor channelId: String) -> TimeInterval? {
        guard !isTearingDown, isLive else { return nil }
        if !channels.isEmpty { liveChannelList = channels }
        liveChannelListLoaded = true
        renderLiveProgramme()
        guard liveHeadingId == channelId else { return nil }
        return LivePlaybackPolicy.programmeRefreshDelay(programEnd: liveChannel(channelId)?.programEnd, now: Date())
    }

    /// Puts the channel headed to on screen — programme line, bar and times,
    /// logo, film bar — and the programme on Now Playing's artist line.
    private func renderLiveProgramme(now: Date = Date()) {
        guard isLive else { return }
        let channel = liveChannel(liveHeadingId)
        let programme = LivePlaybackPolicy.programmeTitle(channel?.programTitle, end: channel?.programEnd, now: now)
        liveShownProgramme = programme
        // Now Playing names the channel on screen, not one still opening.
        if liveZapTarget == nil { nowPlaying.updateSubtitle(programme) }
        renderLiveProgrammeViews(channel: channel, programme: programme, now: now)
        // The panel / strip follow the same reads and the same heading.
        refreshChannelsPanel()
        renderFavourite()
    }

    /// The 1 s heartbeat: the bar moves on, and a programme whose end has
    /// passed leaves the screen now, not at the next read.
    private func tickLiveProgramme() {
        let now = Date()
        let channel = liveChannel(liveHeadingId)
        let programme = LivePlaybackPolicy.programmeTitle(channel?.programTitle, end: channel?.programEnd, now: now)
        guard programme == liveShownProgramme else {
            renderLiveProgramme(now: now)
            return
        }
        if programme != nil, let progress = LivePlaybackPolicy.programProgress(
            start: channel?.programStart, end: channel?.programEnd, now: now) {
            liveProgress.setProgress(Float(progress), animated: false)
        }
    }

    #if os(tvOS)
    private static let channelLogoSide: CGFloat = 64
    #else
    private static let channelLogoSide: CGFloat = 34
    #endif

    private func renderLiveProgrammeViews(channel: LiveChannel?, programme: String?, now: Date) {
        #if os(iOS)
        // The short form on iOS, as the film bar (`LiveDeckTitle`): the
        // channel's NAME as the title, « number · programme » beneath — the
        // cluster left « 1 · Ba… / Mire e… » in portrait.
        let lines = LiveDeckTitle.compose(channel: channel, programme: programme,
                                          fallbackTitle: liveNavigationTitle ?? titleText)
        titleLabel.text = lines.title
        programmeLabel.text = lines.subtitle
        setProgrammeLineVisible(lines.subtitle != nil)
        #else
        programmeLabel.text = programme
        setProgrammeLineVisible(programme != nil)
        #endif
        let progress = programme == nil ? nil
            : LivePlaybackPolicy.programProgress(start: channel?.programStart, end: channel?.programEnd, now: now)
        if let progress, let start = channel?.programStart, let end = channel?.programEnd {
            // The app's language, the device's region (`loc.locale`).
            let style = Date.FormatStyle(date: .omitted, time: .shortened).locale(loc.locale)
            let startText = start.formatted(style)
            let endText = end.formatted(style)
            liveProgress.setProgress(Float(progress), animated: false)
            liveStartLabel.text = startText
            liveEndLabel.text = endText
            liveProgress.accessibilityLabel = hudA11y.programme(start: startText, end: endText)
        }
        liveProgrammeBarHasProgress = progress != nil
        applyLiveProgrammeBarVisibility()
        updateChannelLogo(for: channel)
        renderOpeningLoader()
        #if os(iOS)
        refreshTabletopValues()
        #endif
    }

    /// The programme bar shows when the guide gives a progress — never in
    /// table mode, where the timeshift slider fills the scrub block and the
    /// film bar already reads « number · programme ».
    private var liveProgrammeBarHasProgress = false
    private func applyLiveProgrammeBarVisibility() {
        var shown = isLive && liveProgrammeBarHasProgress
        #if os(iOS)
        shown = shown && layoutMode != .tabletop
        #endif
        for view in [liveProgress, liveStartLabel, liveEndLabel] as [UIView] { view.isHidden = !shown }
    }

    private func setProgrammeLineVisible(_ visible: Bool) {
        programmeLabel.isHidden = !visible
        programmeCollapse?.isActive = !visible
        #if os(tvOS)
        programmeGap?.constant = visible ? 4 : 0 // `contextLabelGap`'s
        #else
        programmeGap?.constant = visible ? 2 : 0
        #endif
    }

    /// The channel's Primary image (its logo) before the title, through the
    /// shared authenticated fetch, tagged; the name alone when it has none.
    private func updateChannelLogo(for channel: LiveChannel?) {
        let key = channel.flatMap { channel in channel.logoTag.map { "\(channel.id)|\($0)" } }
        guard key != channelLogoKey else { return }
        channelLogoKey = key
        channelLogoTask?.cancel()
        channelLogoTask = nil
        setChannelLogo(nil)
        guard let channel, let tag = channel.logoTag else { return }
        let url = imageBuilder.imageURL(itemId: channel.id, imageType: .primary, maxWidth: 120, tag: tag)
        let token = info.authToken
        channelLogoTask = Task { [weak self] in
            guard let data = await AuthenticatedImageFetch.data(from: url, token: token),
                  let image = UIImage(data: data), !Task.isCancelled,
                  let self, self.channelLogoKey == key else { return }
            self.setChannelLogo(image)
        }
    }

    private func setChannelLogo(_ image: UIImage?) {
        channelLogoView.image = image
        channelLogoView.isHidden = image == nil
        channelLogoWidth?.constant = image == nil ? 0 : Self.channelLogoSide
        #if os(tvOS)
        // The poster's gap (`contextArtworkGap`'s 20 pt).
        channelLogoGap?.constant = image == nil ? 0 : 20
        #else
        channelLogoGap?.constant = image == nil ? 0 : 10
        refreshTabletopValues()
        #endif
    }

    #if os(iOS)
    /// The logo as the film bar's thumbnail: fitted into its 82 × 46 frame
    /// (`TabletopHUDStyle.titleBlock` fills that frame, which would stretch a
    /// square logo).
    private static func deckLogo(_ logo: UIImage) -> UIImage {
        let size = CGSize(width: 82, height: 46)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let scale = min(size.width / max(logo.size.width, 1), size.height / max(logo.size.height, 1))
            let fitted = CGSize(width: logo.size.width * scale, height: logo.size.height * scale)
            logo.draw(in: CGRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2,
                                 width: fitted.width, height: fitted.height))
        }
    }
    #endif

    /// Fills the opening screen for the channel being opened from what the
    /// player holds (`liveOpeningChannel`), then starts — un-awaited, off the
    /// open's path — its logo and its programme image. Re-run when a list
    /// read lands (a first open learns its programme then).
    private func renderOpeningLoader() {
        if let opening = currentOpening {
            let now = Date()
            let content = opening.kind == .channel
                ? OpeningLoaderPolicy.content(channelId: opening.id, fallbackTitle: opening.fallbackName,
                                              channel: liveOpeningChannel(opening.id), now: now)
                : OpeningLoaderPolicy.mediaContent(itemId: opening.id, item: info.item,
                                                   fallbackTitle: opening.fallbackName, startSeconds: startTime)
            openingContent = content
            openingLoader.apply(content: content, texts: openingTexts(for: content, now: now))
            loadOpeningLogo(content)
            loadOpeningImage(content)
        }
        updateOpeningLoader(loading: loadingIndicator.isAnimating)
    }

    private func openingTexts(for content: OpeningContent, now: Date) -> OpeningLoaderTexts {
        if let media = content.media { return mediaOpeningTexts(media, content: content) }
        if showsLivePause { return livePauseTexts(content) }
        // The app's language, the device's region (`loc.locale`).
        let style = Date.FormatStyle(date: .omitted, time: .shortened).locale(loc.locale)
        let time: (Date) -> String = { $0.formatted(style) }
        let programme = content.programme
        let slot = programme.flatMap { OpeningLoaderPolicy.slot($0, time: time) }
        return OpeningLoaderTexts(
            eyebrow: "\(loc.localized("player.live.badge")) · \(content.title)",
            posterTitle: programme?.title,
            programmeLine: programme.map { [$0.title, slot].compactMap { $0 }.joined(separator: " · ") },
            timesLine: programme.flatMap {
                OpeningLoaderPolicy.timesLine($0, now: now, time: time, remaining: { [loc] in loc.remainingTime(minutes: $0) })
            },
            opening: loc.localized("player.live.loader.opening"),
            slow: loc.localized(OpeningLoaderPolicy.slowMessageKey(.channel)),
            accessibilityLabel: loc.localized("player.live.opening", content.title)
        )
    }

    /// The channel's name without « EN DIRECT » (the HUD hides that badge
    /// too), and no programme title: it may have ended during the pause.
    private func livePauseTexts(_ content: OpeningContent) -> OpeningLoaderTexts {
        let title = loc.localized("player.live.paused.title"), hint = loc.localized("player.live.paused.hint")
        return OpeningLoaderTexts(
            eyebrow: content.title, posterTitle: title, programmeLine: content.title, timesLine: nil,
            opening: hint, slow: hint, accessibilityLabel: "\(title). \(hint)", isPaused: true)
    }

    /// A film's / an episode's words — the app's existing wording only: the
    /// series and « S02:E05 » (the rails' code), a film's year (the fiche's
    /// meta line), the runtime (`loc.runtime`) or what is left from the
    /// resume point (`loc.remainingTime`, « Reprendre »'s own line).
    private func mediaOpeningTexts(_ media: OpeningMedia, content: OpeningContent) -> OpeningLoaderTexts {
        let eyebrow: String? = {
            if let series = media.seriesName, !series.isEmpty {
                return [series, media.seasonEpisode].compactMap { $0 }.joined(separator: " · ")
            }
            return media.seasonEpisode ?? media.year.map(String.init)
        }()
        let times = media.resumeMinutesLeft.map { loc.remainingTime(minutes: $0) }
            ?? media.runtimeMinutes.flatMap { $0 > 0 ? loc.runtime(minutes: $0) : nil }
        return OpeningLoaderTexts(
            eyebrow: eyebrow,
            posterTitle: media.title,
            programmeLine: { () -> String? in
                let line = [eyebrow, times].compactMap { $0 }.joined(separator: " · ")
                return line.isEmpty ? nil : line
            }(),
            timesLine: times,
            opening: loc.localized("player.live.loader.opening"),
            slow: loc.localized(OpeningLoaderPolicy.slowMessageKey(.media)),
            accessibilityLabel: loc.localized("player.live.opening", content.title)
        )
    }

    /// A film's or an episode's screen (`OpeningLoaderPolicy.showsMediaScreen`):
    /// the first open, an episode change. Said once per wait, as a channel's.
    private func showMediaOpening(_ trigger: OpeningLoaderPolicy.OpeningTrigger, title: String) {
        guard !isLive, !info.isChannel,
              OpeningLoaderPolicy.showsMediaScreen(trigger, inSyncPlayGroup: syncPlay.isInGroup) else { return }
        let announces = OpeningLoaderPolicy.announcesOpening(of: itemId, waiting: openingWait)
        currentOpening = OpeningRequest(kind: .media, id: itemId, fallbackName: title)
        endOpeningHold()
        renderOpeningLoader()
        if announces, let content = openingContent {
            announceLive(loc.localized("player.live.opening", content.title))
        }
    }

    /// Up exactly while an announced open is pending (a channel's, a film's):
    /// the spinner on, nothing shown yet,
    /// no alert — or while a paused channel has no stream (`showsLivePause`).
    /// Derived where the spinner is driven (`setLoading`), so no
    /// path that takes the spinner down — the give-up, the paused release,
    /// the teardown — can leave the screen behind; the timeshift restart
    /// (`currentOpening` nil) keeps the bare spinner, as a film does.
    private func updateOpeningLoader(loading: Bool) {
        // No screen announced, none drawn, none held: nothing to do on the
        // ~4 ticks a second of a film's playback.
        guard currentOpening != nil || openingLoader.isOnScreen || openingWait != nil
                || openingConfirmedAt != nil else { return }
        let waiting = OpeningLoaderPolicy.isWaiting(
            loading: loading, mediaConfirmedOpen: mediaConfirmedOpen,
            openingId: currentOpening?.id, alertShowing: errorAlert != nil)
        let now = Date()
        // The « Chaînes » strip lives in the HUD: under it the words yield
        // like under the rest of the HUD — the screen is never taken down
        // and put back (it popped back at full alpha, its zoom from 1.0).
        // The picture hold (`holdOpeningScreenUntilPicture`, the one place
        // that asks `OpeningPictureHold`) keeps the screen while it runs.
        let visible = waiting || showsLivePause || (errorAlert == nil && openingConfirmedAt != nil)
        let wait = OpeningLoaderPolicy.waitStart(previous: openingWait, waiting: waiting,
                                                     openingId: currentOpening?.id, now: now)
        if wait != openingWait {
            openingWait = wait
            openingSlowAnnounced = false
            scheduleOpeningSlowCheck()
        }
        let slow = OpeningLoaderPolicy.isSlow(waitingSince: wait?.since, now: now, alertShowing: errorAlert != nil)
        openingLoader.setSlow(slow)
        if slow, visible, !openingSlowAnnounced {
            openingSlowAnnounced = true
            logger.notice("open of \(self.currentOpening?.id ?? "?", privacy: .public) slow — « connexion lente » shown")
            if let words = openingLoader.slowText { announceLive(words) }
        }
        if visible { refreshOpeningLoaderYield() }
        openingLoader.setShown(visible)
        refreshSpinnerVisibility()
    }

    /// The opening screen's words step aside under the OVERLAY HUD (its
    /// transport row and bars ran over the card and the poster's block); the
    /// table mode's deck sits below the picture's zone and covers nothing.
    /// iOS table mode (iPhone Duo half-folded); never on tvOS.
    private var isTableMode: Bool {
        #if os(iOS)
        layoutMode == .tabletop
        #else
        false
        #endif
    }

    private func refreshOpeningLoaderYield() {
        var overlayHUD = controlsVisible
        #if os(iOS)
        overlayHUD = overlayHUD && layoutMode != .tabletop
        #endif
        openingLoader.setYieldsToHUD(overlayHUD)
        refreshSpinnerVisibility()
    }

    /// The spinner hides exactly while the screen's WORDS are drawn (their
    /// line is the sign then); yielded to the HUD, or gone, the spinner is.
    /// And under « En attente d'un participant », whose own bar is the sign
    /// (it turned on top of the sentence, 2027-01-01).
    private func refreshSpinnerVisibility() {
        let hidden = OpeningLoaderPolicy.coversSpinner(drawn: openingLoader.isOnScreen,
                                                           yieldsToHUD: openingLoader.wordsYielded)
            || syncPlayWaiting.alpha > 0
        let alpha: CGFloat = hidden ? 0 : 1
        if loadingIndicator.alpha != alpha { loadingIndicator.alpha = alpha }
    }

    /// Re-reads the wait when it turns slow (one timer per wait).
    private func scheduleOpeningSlowCheck() {
        openingSlowTask?.cancel()
        openingSlowTask = nil
        guard let delay = OpeningLoaderPolicy.slowCheckDelay(waitingSince: openingWait?.since, now: Date()) else { return }
        openingSlowTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay + 0.05))
            guard !Task.isCancelled, let self, !self.isTearingDown else { return }
            self.updateOpeningLoader(loading: self.loadingIndicator.isAnimating)
        }
    }

    /// B's image: the airing programme's Primary, at the TV hero's size (so a
    /// programme the « TV » page showed comes from Nuke's disk cache). Started
    /// un-awaited; a landing is applied only if it is still this open's
    /// (`OpeningLoaderPolicy.acceptsImage`) — an overtaken zap's is
    /// dropped whatever the cancellation did.
    private func loadOpeningImage(_ content: OpeningContent) {
        let key = OpeningLoaderPolicy.imageKey(content)
        guard OpeningLoaderPolicy.requestsImage(
            key, shown: openingLoader.shownPosterKey, inFlight: openingImageInFlight,
            openPending: openingWantsImage, alertShowing: errorAlert != nil),
              let key else { return }
        openingImageTask?.cancel()
        openingImageInFlight = key
        // A programme's Primary at the TV hero's size, or a film's backdrop
        // at the fiche's — byte for byte, so Nuke's disk cache serves it.
        let url = imageBuilder.imageURL(itemId: key.imageItemId, imageType: key.isBackdrop ? .backdrop : .primary,
                                        maxWidth: ImageURLBuilder.backdropPixelWidth, tag: key.tag.isEmpty ? nil : key.tag)
        let token = info.authToken
        openingImageTask = Task { [weak self] in
            let image = await Self.loadOpeningArtwork(url: url, token: token)
            guard let self else { return }
            // Landed or failed: a failure is asked for again at the next render.
            if self.openingImageInFlight == key { self.openingImageInFlight = nil }
            guard let image else { return }
            guard OpeningLoaderPolicy.acceptsImage(key, current: self.openingContent,
                                                   openPending: self.openingWantsImage) else {
                logger.info("opening image of \(key.ownerId, privacy: .public) dropped — not this open's any more")
                return
            }
            logger.info("opening image of \(key.ownerId, privacy: .public) shown")
            self.openingLoader.showPoster(image, key: key)
        }
    }

    /// The open is pending, or a released pause has its screen up.
    private var openingWantsImage: Bool { showsLivePause || (currentOpening != nil && !mediaConfirmedOpen) }

    /// The channel's logo for the card and the chip (or its initials).
    private func loadOpeningLogo(_ content: OpeningContent) {
        let key = content.logoTag.map { "\(content.id)|\($0)" }
        guard key != openingLogoKey else { return }
        openingLogoKey = key
        openingLogoTask?.cancel()
        openingLogoTask = nil
        openingLoader.setLogo(nil)
        guard let key, let tag = content.logoTag else { return }
        // The HUD's own logo URL (`updateChannelLogo`), byte for byte: one
        // request for both, the second from Nuke's cache.
        let url = imageBuilder.imageURL(itemId: content.id, imageType: .primary, maxWidth: 120, tag: tag)
        let token = info.authToken
        openingLogoTask = Task { [weak self] in
            let image = await Self.loadOpeningArtwork(url: url, token: token)
            guard let self, let image, self.openingLogoKey == key else { return }
            self.openingLoader.setLogo(image)
        }
    }

    /// Fetched through Nuke's disk cache and DECODED off the main actor
    /// (`TrickplayController.loadTile`'s pattern).
    nonisolated private static func loadOpeningArtwork(url: URL, token: String?) async -> UIImage? {
        guard let data = await AuthenticatedImageFetch.data(from: url, token: token),
              let image = UIImage(data: data) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    /// The open is over (picture, film, teardown): its artwork work stops.
    /// The logo key is kept — the next open of the same channel reuses it.
    private func cancelOpeningArtwork() {
        openingImageTask?.cancel()
        openingImageTask = nil
        openingImageInFlight = nil
    }

    /// The view half of `applyLiveMode`. Chapters, « Passer » and the next-up
    /// card have owners of their own that show them for a film (each one
    /// `!isLive`-gated); a channel takes them down here and they never come
    /// back. Everything else is shown back for a film.
    private func applyLiveVisibility() {
        let hidden = LivePlaybackPolicy.hiddenControls(isLive: isLive)
        #if os(iOS)
        slider.isHidden = hidden.contains(.scrub)
        skipBackButton.isHidden = hidden.contains(.skipBack)
        skipFwdButton.isHidden = hidden.contains(.skipForward)
        speedButton.isHidden = hidden.contains(.speed)
        if hidden.contains(.chapters) { chaptersButton.isHidden = true }
        channelsButton.isHidden = !offersChannelList
        favouriteButton.isHidden = !offersFavourite
        #else
        // A channel keeps the bar (its timeshift window; the programme bar
        // sits on the time labels' row above it); hidden, the bar leaves the
        // focus chain (`preferredFocusEnvironments` then names the control
        // bar). The tvOS ±N skips have no button: the bar's clickpad skips
        // inside the window; the hidden-HUD left / right only reveal.
        let scrubLosesFocus = hidden.contains(.scrub) && tvScrub.isFocused
        tvScrub.isHidden = hidden.contains(.scrub)
        if hidden.contains(.scrub) { isScrubbing = false }
        // Speed only: the two delays stay (on the info panel and in the audio
        // and subtitle pickers) — they shift libVLC's output clocks and never
        // seek, so they work on a live stream like on a film.
        tvSpeedButton.isHidden = hidden.contains(.speed)
        infoPanelSpeedButton?.isHidden = hidden.contains(.speed)
        infoPanelFavouriteButton.isHidden = !offersFavourite
        if hidden.contains(.chapters) { chapterHeightConstraint?.constant = 0 }
        #endif
        if hidden.contains(.scrub) { scrubPreview.isHidden = true }
        timeLabel.isHidden = hidden.contains(.time)
        durationLabel.isHidden = hidden.contains(.time)
        if hidden.contains(.chapters) { chapterScroll.isHidden = true }
        if hidden.contains(.skipSegment), !skipButton.isHidden { setSkipButtonVisible(false, change: .itemReset) }
        if hidden.contains(.nextUp), nextUpCard != nil { tearDownNextUpCard() }
        let live = isLive
        liveBadge.isHidden = !live
        #if os(iOS)
        liveStatusStack.isHidden = !live
        applyLiveProgrammeBarVisibility()
        #endif
        // « Direct » is the position painter's (`paintLiveState`); a film
        // never shows it, and a channel repaints it at once.
        if !live { liveReturnButton.isHidden = true }
        lastLiveBarProgress = -1
        if live { paintLiveState(position: livePositionMs) }
        #if os(tvOS)
        // A channel's name is read from the sofa: the title block grows on a
        // channel only, and a film opened after one gets its 18 pt back.
        titleLabel.font = .systemFont(ofSize: live ? Self.tvLiveTitleFontSize : Self.tvTitleFontSize, weight: .semibold)
        let scale = live ? Self.tvLiveTitleFontSize / Self.tvTitleFontSize : 1
        liveBadge.font = .monospacedDigitSystemFont(ofSize: (Self.tvLiveBadgeBaseFontSize * scale).rounded(), weight: .bold)
        programmeLabel.font = .systemFont(ofSize: (Self.tvProgrammeBaseFontSize * scale).rounded(), weight: .medium)
        #endif
        if !live {
            // A film never keeps the « Chaînes » panel / strip.
            closeChannelsSurface()
            // A channel's opening goes with the channel; a film's is its own.
            if currentOpening?.kind == .channel {
                currentOpening = nil
                cancelOpeningArtwork()
                endOpeningHold()
                openingLoader.hideAtOnce()
                refreshSpinnerVisibility()
            }
            liveProgrammeBarHasProgress = false
            for view in [liveProgress, liveStartLabel, liveEndLabel] as [UIView] { view.isHidden = true }
            programmeLabel.text = nil
            setProgrammeLineVisible(false)
            channelLogoTask?.cancel()
            channelLogoTask = nil
            channelLogoKey = nil
            setChannelLogo(nil)
        }
        #if os(iOS)
        prevButton.accessibilityLabel = live ? hudA11y.previousChannel : hudA11y.previousEpisode
        nextButton.accessibilityLabel = live ? hudA11y.nextChannel : hudA11y.nextEpisode
        layoutTransportRow()
        #else
        // Previous / next already zap on a channel (`prevEpisodeTapped`).
        tvPrevButton.accessibilityLabel = live ? hudA11y.previousChannel : hudA11y.previousEpisode
        tvNextButton.accessibilityLabel = live ? hudA11y.nextChannel : hudA11y.nextEpisode
        if live { NSLayoutConstraint.activate(tvLiveBadgeConstraints) } else { NSLayoutConstraint.deactivate(tvLiveBadgeConstraints) }
        if scrubLosesFocus {
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
        #endif
    }

    /// The programme line's look, beneath the title on both platforms.
    private func styleProgrammeLabel() {
        programmeLabel.translatesAutoresizingMaskIntoConstraints = false
        // The HUD's raw sizes (see `titleLabel`), truncated, never clipped.
        #if os(tvOS)
        programmeLabel.font = .systemFont(ofSize: Self.tvProgrammeBaseFontSize, weight: .medium) // `contextLabel`'s
        #else
        programmeLabel.font = .systemFont(ofSize: 13, weight: .medium)
        #endif
        programmeLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        programmeLabel.lineBreakMode = .byTruncatingTail
        programmeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        programmeLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        programmeLabel.isHidden = true
        controlsContainer.addSubview(programmeLabel)
    }

    private func styleChannelLogo() {
        channelLogoView.translatesAutoresizingMaskIntoConstraints = false
        channelLogoView.contentMode = .scaleAspectFit
        channelLogoView.clipsToBounds = true
        channelLogoView.layer.cornerRadius = 6
        channelLogoView.isHidden = true
        // Decorative: the title beside it names the channel.
        channelLogoView.isAccessibilityElement = false
        controlsContainer.addSubview(channelLogoView)
    }

    /// The programme line under the title, collapsed while hidden (an empty
    /// label still reports a line height).
    private func programmeLineConstraints(safe: UILayoutGuide) -> [NSLayoutConstraint] {
        let gap = programmeLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 0)
        let collapse = programmeLabel.heightAnchor.constraint(equalToConstant: 0)
        programmeGap = gap
        programmeCollapse = collapse
        return [
            gap, collapse,
            programmeLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            programmeLabel.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -24)
        ]
    }

    #if os(iOS)
    /// The logo before the title, and the programme line beneath it.
    private func setupLiveTitleViews(safe: UILayoutGuide, leading: CGFloat) {
        styleChannelLogo()
        styleProgrammeLabel()
        let logoWidth = channelLogoView.widthAnchor.constraint(equalToConstant: 0)
        let logoGap = titleLabel.leadingAnchor.constraint(equalTo: channelLogoView.trailingAnchor, constant: 0)
        channelLogoWidth = logoWidth
        channelLogoGap = logoGap
        let blockLeading = channelLogoView.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: leading)
        titleLeadingConstraint = blockLeading
        NSLayoutConstraint.activate([
            blockLeading,
            channelLogoView.topAnchor.constraint(equalTo: titleLabel.topAnchor),
            channelLogoView.heightAnchor.constraint(equalToConstant: Self.channelLogoSide),
            logoWidth, logoGap
        ] + programmeLineConstraints(safe: safe))
    }
    #else
    /// The logo where the series poster would stand — square, zero wide
    /// until one lands — and the programme line beneath the title. Returns
    /// the poster slot's leading constraint, which now follows the logo (so
    /// with no logo, the poster and the title sit exactly where they did).
    private func setupTVLiveTitleViews(safe: UILayoutGuide, leading: CGFloat, top: CGFloat) -> NSLayoutConstraint {
        styleChannelLogo()
        styleProgrammeLabel()
        let logoWidth = channelLogoView.widthAnchor.constraint(equalToConstant: 0)
        let logoGap = contextArtwork.leadingAnchor.constraint(equalTo: channelLogoView.trailingAnchor, constant: 0)
        channelLogoWidth = logoWidth
        channelLogoGap = logoGap
        NSLayoutConstraint.activate([
            channelLogoView.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: leading),
            channelLogoView.topAnchor.constraint(equalTo: safe.topAnchor, constant: top),
            channelLogoView.heightAnchor.constraint(equalTo: channelLogoView.widthAnchor),
            logoWidth
        ] + programmeLineConstraints(safe: safe))
        return logoGap
    }
    #endif

    /// A channel's opening screen covers `videoArea` (the picture's zone in
    /// every layout — table mode's upper half included), right above the
    /// video and below the HUD, which stays usable over it. Inert to touch
    /// and focus: an overlay on `view` must never be a dead zone for the HUD
    /// tap, the pan, or the tvOS up / down zap and Menu.
    private func setupOpeningLoader() {
        openingLoader.translatesAutoresizingMaskIntoConstraints = false
        openingLoader.onHidden = { [weak self] in self?.refreshSpinnerVisibility() }
        view.insertSubview(openingLoader, aboveSubview: videoView)
        NSLayoutConstraint.activate([
            openingLoader.leadingAnchor.constraint(equalTo: videoArea.leadingAnchor),
            openingLoader.trailingAnchor.constraint(equalTo: videoArea.trailingAnchor),
            openingLoader.topAnchor.constraint(equalTo: videoArea.topAnchor),
            openingLoader.bottomAnchor.constraint(equalTo: videoArea.bottomAnchor)
        ])
    }

    /// The badge, « Direct », the programme bar and its two times (iOS: the
    /// time labels' row above the timeshift slider; tvOS: the badge after the
    /// title, « Direct » in the control bar, the programme on the time
    /// labels' row).
    private func setupLiveRow() {
        #if os(tvOS)
        let badgeFont: CGFloat = Self.tvLiveBadgeBaseFontSize
        let timeFont: CGFloat = 26 // `timeLabel`'s
        #else
        let badgeFont: CGFloat = 12
        let timeFont: CGFloat = 14
        #endif
        liveBadge.text = loc.localized("player.live.badge")
        liveBadge.accessibilityLabel = hudA11y.liveBadge
        // Monospaced digits: « −1:24 » must not jitter as it counts.
        liveBadge.font = .monospacedDigitSystemFont(ofSize: badgeFont, weight: .bold)
        liveBadge.textColor = Self.accentColor()
        liveBadge.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        liveBadge.clipsToBounds = true
        liveBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        liveBadge.setContentHuggingPriority(.required, for: .horizontal)
        configureLiveReturnButton()
        liveProgress.progressTintColor = .white
        // Chrome, not a control: a tap on it toggles the HUD like the empty
        // area around it (`PassthroughView` lets only non-hit views through);
        // on tvOS, never a focus target.
        liveProgress.isUserInteractionEnabled = false
        liveProgress.trackTintColor = UIColor.white.withAlphaComponent(0.3)
        for label in [liveStartLabel, liveEndLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: timeFont, weight: .semibold)
            label.textColor = .white
            // The bar reads the window (« Programme, de 20:30 à 22:05 »).
            label.isAccessibilityElement = false
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.setContentHuggingPriority(.required, for: .horizontal)
        }
        #if os(iOS)
        liveStatusStack.axis = .horizontal
        liveStatusStack.alignment = .center
        liveStatusStack.spacing = 8
        liveStatusStack.addArrangedSubview(liveBadge)
        liveStatusStack.addArrangedSubview(liveReturnButton)
        let rowViews: [UIView] = [liveStatusStack, liveStartLabel, liveProgress, liveEndLabel]
        #else
        let rowViews: [UIView] = [liveBadge, liveStartLabel, liveProgress, liveEndLabel]
        #endif
        for view in rowViews {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isHidden = true
            controlsContainer.addSubview(view)
        }
    }

    /// « Direct »: a short label that is never truncated, the accent on a
    /// dark capsule like the badge (no grey button), its VoiceOver label the
    /// whole action (« Revenir au direct »). Hidden until the viewer is behind.
    private func configureLiveReturnButton() {
        var cfg = UIButton.Configuration.plain()
        #if os(tvOS)
        let pointSize: CGFloat = 26
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 24, bottom: 14, trailing: 24)
        #else
        let pointSize: CGFloat = 13
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        cfg.background.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        cfg.cornerStyle = .capsule
        #endif
        cfg.image = UIImage(systemName: "arrow.right.to.line",
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .bold))
        cfg.imagePadding = 6
        var title = AttributedString(loc.localized("player.live.return"))
        title.uiKit.font = .systemFont(ofSize: pointSize, weight: .bold)
        cfg.attributedTitle = title
        cfg.baseForegroundColor = Self.accentColor()
        cfg.titleLineBreakMode = .byClipping
        liveReturnButton.configuration = cfg
        liveReturnButton.accessibilityLabel = hudA11y.returnToLive
        liveReturnButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        liveReturnButton.setContentHuggingPriority(.required, for: .horizontal)
        liveReturnButton.translatesAutoresizingMaskIntoConstraints = false
        #if os(tvOS)
        liveReturnButton.addTarget(self, action: #selector(liveReturnTapped), for: .primaryActionTriggered)
        // Its focus must read from the sofa: the white platter of the control
        // bar's other buttons (a titled button drew none on the simulator).
        let accent = Self.accentColor()
        liveReturnButton.configurationUpdateHandler = { button in
            guard var config = button.configuration else { return }
            config.background.backgroundColor = button.isFocused ? .white : .clear
            config.baseForegroundColor = button.isFocused ? .black : accent
            config.cornerStyle = .capsule
            button.configuration = config
        }
        #else
        liveReturnButton.addTarget(self, action: #selector(liveReturnTapped), for: .touchUpInside)
        #endif
        liveReturnButton.isHidden = true
    }

    #if os(iOS)
    /// The live row between `leading` and `trailing`, on `centerY` — in each
    /// constraint set, so neither layout loses it.
    private func liveRowConstraints(leading: NSLayoutXAxisAnchor, trailing: NSLayoutXAxisAnchor,
                                    centerY: NSLayoutYAxisAnchor, inset: CGFloat) -> [NSLayoutConstraint] {
        [
            liveStatusStack.leadingAnchor.constraint(equalTo: leading, constant: inset),
            liveStatusStack.centerYAnchor.constraint(equalTo: centerY),
            liveStartLabel.leadingAnchor.constraint(equalTo: liveStatusStack.trailingAnchor, constant: 12),
            liveStartLabel.centerYAnchor.constraint(equalTo: centerY),
            liveProgress.leadingAnchor.constraint(equalTo: liveStartLabel.trailingAnchor, constant: 12),
            liveProgress.trailingAnchor.constraint(equalTo: liveEndLabel.leadingAnchor, constant: -12),
            liveProgress.centerYAnchor.constraint(equalTo: centerY),
            liveEndLabel.trailingAnchor.constraint(equalTo: trailing, constant: -inset),
            liveEndLabel.centerYAnchor.constraint(equalTo: centerY)
        ]
    }
    #endif

    // MARK: - Live TV: swaps, re-open, give-up

    /// Starts a live swap — a zap away from a channel or a `reopenLive` — on
    /// the outgoing stream, synchronously, before any await: spinner up and
    /// end gate silenced (`beginOpenLoading`, `lastPlayStart = nil`), the
    /// engine STOPPED, then the stop report, whose live release is the ONE
    /// close of that stream (latched per play session by the reporter).
    ///
    /// The engine is stopped because its stream is about to be closed, and
    /// until the next `play()` it would otherwise keep running on it: its
    /// time ticks re-confirmed the old media (`noteMediaOpened`), an
    /// `.encounteredError` sent `handlePlaybackError` into a retry of the OLD
    /// info, a stall net rebuilt it — bumping `navGeneration` (dropping the
    /// zap) and closing the old stream a second time. Its trailing `.stopped`
    /// is ignored: `lastPlayStart` is nil (`PlaybackEndPolicy.decide`).
    /// Returns the release, for `awaitLiveRelease`.
    private func beginLiveSwap(gen: Int) -> (release: Task<Void, Never>?, timeout: TimeInterval) {
        // A release still settling (a play press right after a wake): its
        // stop waits for the settle, as the release's own delayed stop does
        // (the reporter's latch keeps the two to one close). `info` is still
        // this session's then — the swap negotiates only once it is awaited.
        let settleWait = LivePlaybackPolicy.releaseSettleWait(
            settlesAt: liveReleaseSettle?.at, releasedSession: liveReleaseSettle?.session,
            leavingSession: info.playSessionId, now: Date())
        liveSwapGeneration = gen
        livePausedAt = nil
        liveReleasedWhilePaused = false // this swap opens a fresh stream
        // A new session: its window starts at its own tune-in.
        resetLiveTimeline()
        liveHealthySeconds = 0
        beginOpenLoading()
        // The outgoing media's own watchdog is moot; the next open arms its own.
        cancelOpenWatchdog()
        player.stop()
        progressTimer?.invalidate()
        guard settleWait > 0 else {
            return (reporter?.reportStop(reason: .episodeSwap), PlaybackReporter.liveReleaseTimeout)
        }
        logger.notice("live swap waits \(String(format: "%.1f", settleWait), privacy: .public) s for the release to settle")
        let release = Task { [weak self] in
            try? await Task.sleep(for: .seconds(settleWait))
            guard let self, !self.isTearingDown else { return }
            await self.reporter?.awaitLiveRelease(self.reporter?.reportStop(reason: .episodeSwap))
        }
        return (release, settleWait + PlaybackReporter.liveReleaseTimeout)
    }

    /// Ends the live swap of generation `gen` — only if it is still the one
    /// in flight. Safe to call on every exit path.
    private func endLiveSwap(_ gen: Int) {
        if liveSwapGeneration == gen { liveSwapGeneration = nil }
        // Its network work is over too: nothing later need wait on it.
        if liveSwapTask?.gen == gen { liveSwapTask = nil }
    }

    /// Hands back a negotiation nobody has seen — `releaseServerSession`'s
    /// pair (close, then `stopEncoding`), but AWAITED, so a swap chained
    /// behind the caller's Task negotiates only once the tuner is free.
    private func releaseUnseenSession(_ stale: PlaybackInfo) async {
        if let liveStreamId = stale.liveStreamId {
            await apiClient.closeLiveStream(liveStreamId: liveStreamId)
        }
        if let playSessionId = stale.playSessionId {
            await apiClient.stopEncoding(playSessionId: playSessionId)
        }
    }

    /// Waits for `task` for at most `seconds`, then returns whatever it is
    /// doing (it keeps running). A race rather than a task group, whose
    /// `cancelAll` would still wait for the un-cancellable `task.value` —
    /// `PlaybackReporter.awaitLiveRelease`'s shape.
    private static func awaitBounded(_ task: Task<Void, Never>?, seconds: TimeInterval) async {
        guard let task else { return }
        let (finished, signal) = AsyncStream<Void>.makeStream()
        Task {
            await task.value
            signal.yield()
        }
        let deadline = Task {
            try? await Task.sleep(for: .seconds(seconds))
            signal.yield()
        }
        for await _ in finished { break }
        signal.finish()
        deadline.cancel()
    }

    /// The viewer has the channel PAUSED and something wants it re-opened (a
    /// wake, a dead engine, a stop or an error during the pause). A paused
    /// channel never starts playing by itself, and it must not hold a tuner
    /// stream it will have to re-open anyway: the stream is released ONCE,
    /// through the reporter's stop (latched — silent if it was released
    /// already), the engine stopped, and the pause kept. The next play press
    /// re-opens at the live edge (`enginePlay`, `liveReleasedWhilePaused`).
    ///
    /// `settles: false` (the app going to the background): the stop goes out
    /// AT ONCE — a job still running is stopped as a zap stops it, and a
    /// delayed stop would only leave when the suspended app wakes.
    private func releasePausedLiveChannel(_ why: String, settles: Bool = true) {
        guard !liveReleasedWhilePaused else { return }
        logger.notice("live channel \(self.itemId, privacy: .public) paused: \(why, privacy: .public) — stream released, re-opened on play")
        liveReleasedWhilePaused = true
        livePauseSaid = false
        // The session is closed: no window left to seek in, no restart on
        // its way (`restartLive`, `seeksAllowed`); the next play re-opens.
        resetLiveTimeline()
        cancelOpenWatchdog()
        seeks.endSettle()
        progressTimer?.invalidate()
        // Its stop is not a failure.
        lastPlayStart = nil
        // The engine first, the server's stop and close only once it has
        // SETTLED (`liveReleaseSettleDelay`): a paused libVLC re-requests the
        // playlist on its own at a wake, the server restarts the session's
        // job for it, and a stop landing in that second sent Jellyfin's « q »
        // to an ffmpeg not yet running — it lived on, unknown to the server,
        // for 34 min (bench, 29/11). Every release goes through here: the
        // hold limit, a seek in an untrusted pause, the tvOS wake rebuild, a
        // failure during the pause, a failed restart. A re-open or a close
        // meanwhile stops this session itself (the reporter's latch keeps it
        // to one close); the delayed stop then names a session that is no
        // longer `info`'s and is skipped.
        player.stop()
        showLivePause()
        setLoading(false)
        let session = info.playSessionId
        paintLiveState(position: livePositionMs) // the badge goes
        let delay = settles ? Self.liveReleaseSettleDelay : 0
        liveReleaseSettle = settles ? (session, Date().addingTimeInterval(delay)) : nil
        // The stop must leave even if the app is suspended meanwhile (Home
        // pressed inside the settle, or the background release itself): held
        // under a background assertion until it has gone out (bounded by
        // `liveReleaseTimeout`, then the system's own allowance).
        let hold = LiveStopAssertion()
        Task { [weak self] in
            defer { hold.end() }
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !self.isTearingDown, self.info.playSessionId == session else { return }
            await self.reporter?.awaitLiveRelease(self.reporter?.reportStop(reason: .episodeSwap))
        }
    }

    /// tvOS: a zap or a re-open about to `play()` while the app is in the
    /// background — in flight when Home was pressed, or a remote command
    /// received after it — releases its fresh stream instead: played, its job
    /// wrote on while the app was suspended (bench 29/11, before this: still
    /// writing 100 s later). The wake re-opens the channel on screen.
    private func releaseSwapIfBackgrounded() -> Bool {
        #if os(tvOS)
        guard UIApplication.shared.applicationState == .background else { return false }
        didBackgroundWhilePlaying = true
        releasePausedLiveChannel("app in the background during a zap / re-open", settles: false)
        return true
        #else
        return false
        #endif
    }

    /// How long a released stream waits, engine stopped, before its stop and
    /// close go out — long past any playlist request the engine had in flight.
    private static let liveReleaseSettleDelay: TimeInterval = 5
    /// The last release's session and the moment its stop goes out — a swap
    /// leaving that session waits for it (`beginLiveSwap`).
    private var liveReleaseSettle: (session: String?, at: Date)?

    /// Re-opens the CURRENT channel at the live edge: a fresh negotiation,
    /// hence a new play session and a new live stream. The ordered zap of
    /// `navigateToEpisode` (stop, ONE close, await the release, negotiate,
    /// open), keeping previous / next as they are. Every « re-open » of a
    /// channel lands here: a failure's one re-negotiation, « Réessayer », a
    /// resume after a pause, a failed zap, the wake and the stall nets (through
    /// `reResolveAndResume`).
    ///
    /// Supersedable like a zap: it bumps `navGeneration`, so a newer zap or
    /// re-open wins, and a negotiation nobody will ever see is released here.
    /// When the negotiation throws — the likely answer of a dead source — it
    /// goes straight to « La chaîne ne répond plus » (or, refused by the age
    /// cap, to the restricted alert): `beginOpenLoading` has silenced the end
    /// gate and no watchdog is armed, so nothing else would end the spinner.
    private func reopenLive(reason: String) {
        guard !isTearingDown else { return }
        // The menu's rows address the outgoing stream's tracks.
        closeOptionPanelForMediaChange()
        navGeneration += 1
        pendingRetryToken = nil
        let gen = navGeneration
        // The re-open plays — unless a pause is pressed while it is in flight:
        // cleared HERE, at the entry, so such a pause survives to the open
        // (`pauseOnOpen` below), where it used to be reset after the
        // negotiation and lost.
        pauseIntended = false
        // A zap it overtakes (its failure re-opens through here): the HUD
        // goes back to the channel that re-opens.
        returnLiveHeadingToScreen()
        let channelId = itemId
        logger.notice("live re-open of \(channelId, privacy: .public) — \(reason, privacy: .public)")
        let previousSwap = liveSwapTask?.task
        let (release, releaseTimeout) = beginLiveSwap(gen: gen)
        showLiveOpening(of: channelId, fallbackName: onScreenTitle)
        let swap = Task { [weak self] in
            guard let self else { return }
            defer { self.endLiveSwap(gen) }
            // Chained behind a swap it overtook, as a zap is.
            await Self.awaitBounded(previousSwap, seconds: Self.liveSwapChainTimeout)
            guard !self.isTearingDown, gen == self.navGeneration else { return }
            await self.reporter?.awaitLiveRelease(release, timeout: releaseTimeout)
            // A newer zap / re-open, or the teardown, owns the screen now.
            guard !self.isTearingDown, gen == self.navGeneration else { return }
            await ServerRouteController.shared.awaitPendingProbe()
            guard !self.isTearingDown, gen == self.navGeneration else { return }
            // Going through the proxy: make sure its listener still takes a
            // connection — one that died unseen refused every open (the
            // dead-listener RULE), as the film retry does. Before the
            // negotiation, so no negotiated stream is held across this wait.
            if self.usingProxy || self.shouldRouteThroughProxy {
                await StreamTransportPolicy.shared.prepareProxyForRetry()
                guard !self.isTearingDown, gen == self.navGeneration else { return }
            }
            let fresh: PlaybackInfo
            do {
                fresh = try await self.apiClient.getPlaybackInfo(
                    itemId: channelId, userId: self.userId, maxBitrate: self.maxBitrate
                )
            } catch {
                guard !self.isTearingDown, gen == self.navGeneration else { return }
                logger.error("live re-open of \(channelId, privacy: .public): negotiation failed")
                self.endLiveSwap(gen)
                if case JellyfinError.contentRestricted = error {
                    self.giveUpOnLiveChannel("refused by the age cap", restricted: true)
                } else {
                    self.giveUpOnLiveChannel("re-open negotiation failed")
                }
                return
            }
            // Superseded during the negotiation: `info` still names the stream
            // closed above, so nobody else can ever close this one. Awaited:
            // the swap chained behind this one negotiates once it is closed.
            guard !self.isTearingDown, gen == self.navGeneration else {
                await self.releaseUnseenSession(fresh)
                return
            }
            self.info = fresh
            self.mediaToken += 1
            self.startTime = nil
            self.givenUpResumeSeconds = nil
            self.didSeekToStart = true
            self.hasValidTime = false
            self.lastKnownPositionMs = 0
            self.seeks.cancelPending()
            self.didRetry = false
            self.didReportEnd = false
            self.didApplyServerTrackDefaults = false
            self.requestedAudioTrackId = nil // a fresh media: its track ids are its own
            self.requestedAudioTrackDeadline = nil
            self.lastEngineRateTarget = nil
            self.trackRestore = nil
            self.pendingRememberedSubtitleOrdinal = nil
            // A fresh session: the cascade decides again, and the hold gets
            // its whole budget back (as at a zap, `navigateToEpisode`).
            self.heldSubtitle = nil
            self.heldSubtitleIsPick = false
            self.subtitleCorrections = 0
            self.mediaLengthMs = 0
            self.recoverFromErrorIfNeeded()
            let (url, viaProxy) = self.streamOpenURL(
                for: fresh, tryProxy: self.usingProxy || self.shouldRouteThroughProxy
            )
            self.usingProxy = viaProxy
            // `fresh` is `info` now: the give-up's stop releases it.
            guard let media = self.makeMedia(url) else {
                self.endLiveSwap(gen)
                self.giveUpOnLiveChannel("re-open: no media for the stream URL")
                return
            }
            self.beginOpenLoading()
            await PlaybackAudioSession.activate()
            // No release here: `fresh` is `self.info`, so whatever superseded
            // this re-open owns it — a newer swap's stop or the teardown's.
            guard !self.isTearingDown, gen == self.navGeneration else { return }
            self.endLiveSwap(gen)
            self.livePausedAt = nil
            if self.releaseSwapIfBackgrounded() { return }
            // Paused while it was in flight: the stream opens, then pauses on
            // its first time tick (stamped, so the next play re-opens at the
            // live edge). Nothing extra is released.
            self.pauseOnOpen = self.pauseIntended
            self.lastPlayStart = Date()
            try? self.player.play(media)
            self.scheduleOpenWatchdog()
            self.refreshTimeUISoon()
            self.reporter?.resetTicking()
            // A new play session: this also clears the reporter's live latch,
            // so the NEXT stop closes `fresh` — once.
            self.reporter?.reportStart(startTime: nil)
            self.startProgressTimer()
            self.applyLiveMode()
            self.refreshLiveProgramme()
        }
        // Assigned before the Task's first slice runs (same main-actor turn).
        liveSwapTask = (gen: gen, task: swap)
    }

    /// A live failure with nothing left to try (`failureAction` → `.giveUp`,
    /// or `reopenLive`'s own negotiation failing): « La chaîne ne répond
    /// plus » with « Réessayer » / « Fermer » — never « Lecture impossible »,
    /// no diagnostics upload. Refused by the age cap: the restricted alert,
    /// « Fermer » alone (a retry would be refused again).
    ///
    /// The stream is released through the reporter's stop ONLY, never
    /// `releaseServerSession`: when the stream was already closed (by the
    /// swap that failed), that stop is latched and sends nothing; otherwise it
    /// is the ONE close — and its latch then keeps « Fermer »'s own stop
    /// (`viewWillDisappear`) silent.
    private func giveUpOnLiveChannel(_ why: String, restricted: Bool = false) {
        logger.error("live channel \(self.itemId, privacy: .public): \(why, privacy: .public) — giving up")
        // The session is closed: no window, no restart on its way.
        resetLiveTimeline()
        cancelOpenWatchdog()
        seeks.endSettle()
        progressTimer?.invalidate()
        // Nothing more is wanted from this stream; its stop is not a failure.
        lastPlayStart = nil
        player.stop()
        reporter?.reportStop()
        if restricted, syncPlay.isInGroup { syncPlay.leaveGroup() }
        setLoading(false) // the alert owns the screen now
        let alert = UIAlertController(
            title: loc.localized(restricted ? "detail.restricted.title" : "player.live.unresponsive.title"),
            message: restricted ? loc.localized("detail.restricted.subtitle") : nil,
            preferredStyle: .alert
        )
        var retryAction: UIAlertAction?
        if !restricted {
            let retry = UIAlertAction(title: loc.localized("player.live.retry"), style: .default) { [weak self] _ in
                guard let self else { return }
                self.errorAlert = nil
                self.liveDidRenegotiate = false
                // No close first: the stream is closed already, and the
                // reporter's latch makes the re-open's own stop silent.
                self.reopenLive(reason: "« Réessayer »")
            }
            alert.addAction(retry)
            retryAction = retry
        }
        alert.addAction(UIAlertAction(title: loc.localized("player.live.close"), style: .cancel) { [weak self] _ in
            guard let self else { return }
            self.errorAlert = nil
            self.closePlayer(.system)
        })
        // « Réessayer » is the way forward: the prominent button, not a
        // second grey one beside « Fermer ».
        alert.preferredAction = retryAction
        presentLiveAlert(alert)
    }

    /// A live give-up: `errorAlert` is set only once the alert is really
    /// presented (`presentPlayerAlert`), so a zap is never refused behind an
    /// alert nobody can see; a zap that lands before it is on screen wins.
    private func presentLiveAlert(_ alert: UIAlertController) {
        let gen = navGeneration
        presentPlayerAlert(
            alert, isWanted: { [weak self] in gen == self?.navGeneration },
            onShown: { [weak self] in self?.errorAlert = alert }
        )
    }

    /// The ONE door for an alert the player raises by itself (failure, sleep
    /// prompt, end of the series, failed autoplay). UIKit refuses a `present`
    /// while the player already presents something — the iOS menu, « Quitter
    /// la séance ? » — and nothing retried: the message was lost for good, on
    /// a paused or black player (A10). That controller is dismissed first (not
    /// animated; its actions do not run — a picker is ended by hand).
    ///
    /// A controller already being dismissed is waited for (its transition's
    /// completion), never presented over mid-flight (review M-3). `isWanted`
    /// is asked before presenting AND once presented: an alert that landed
    /// behind a zap or a recovery is taken back down. `onShown` runs
    /// synchronously when UIKit accepts at once, else in the completion. Only
    /// the player's OWN presentations are dismissed: anything else — the tvOS
    /// coordinator's « Lecture impossible » for a newer request — is kept, and
    /// the alert goes over it (review M-4).
    private func presentPlayerAlert(
        _ alert: UIAlertController, isWanted: @escaping () -> Bool = { true }, onShown: @escaping () -> Void = {}
    ) {
        let show = { [weak self] (host: UIViewController) in
            guard let self, !self.isTearingDown, isWanted() else { return }
            host.present(alert, animated: true) {
                guard alert.presentingViewController != nil else { return }
                guard isWanted() else { alert.dismiss(animated: false); return }
                onShown()
            }
            if alert.presentingViewController != nil { onShown() }
        }
        guard let presented = presentedViewController else { show(self); return }
        if presented.isBeingDismissed {
            if let coordinator = presented.transitionCoordinator,
               coordinator.animate(alongsideTransition: nil, completion: { [weak self] _ in
                   MainActor.assumeIsolated { if let self { show(self) } }
               }) { return }
            show(self)
            return
        }
        let endsPicker = presented === pickerSheet
        guard endsPicker || presented === leaveConfirmationAlert else {
            show(presented)
            return
        }
        logger.notice("player alert: dismissing \(String(describing: type(of: presented)), privacy: .public) first")
        dismiss(animated: false) { [weak self] in
            guard let self else { return }
            if endsPicker { self.endPicker() }
            show(self)
        }
    }

    /// `handlePlaybackError` for a live channel: one fresh negotiation, then
    /// the give-up — never `PlaybackRetryPolicy`'s retry of the same URL (a
    /// channel's stream is session-bound) nor its « Lecture impossible ».
    /// Decided first, before any side effect, so an `.ignore` (a swap in
    /// flight, the alert up) changes nothing. A net with its rebuild budget
    /// spent (`recoveryExhausted`) gives up at once, as on a film (PL-01).
    private func handleLivePlaybackFailure(recoveryExhausted: Bool) {
        let action = LivePlaybackPolicy.failureAction(
            didRenegotiate: liveDidRenegotiate || recoveryExhausted,
            reopenInFlight: liveSwapInFlight,
            alertShowing: errorAlert != nil,
            restartInFlight: liveRestartTargetMs != nil
        )
        if action == .abandonRestart {
            liveRestartTargetMs = nil
            liveRestartWatchdog?.cancel()
            liveRestartWatchdog = nil
            abandonLiveRestart("restart failed before its first tick")
            return
        }
        // Failed while paused: nothing is lost by waiting for the play press,
        // which re-opens at the live edge — the one re-negotiation is not
        // spent here, and no alert interrupts a pause.
        if action != .ignore, pauseIntended {
            releasePausedLiveChannel("stream failed during the pause")
            return
        }
        switch action {
        case .ignore:
            logger.notice("live failure of \(self.itemId, privacy: .public) ignored — a swap or the alert owns it")
        case .renegotiate:
            liveDidRenegotiate = true
            // A DIRECT open that never showed a picture may be the route (a
            // black-holed IPv6, a resolver libVLC cannot use), as for a film:
            // pin the proxy, so the re-open goes through it. Never for a
            // stream that had opened — a mid-stream stop is the source dying.
            // Read before `reopenLive`, whose swap clears `mediaConfirmedOpen`.
            if !usingProxy, !mediaConfirmedOpen { StreamTransportPolicy.shared.noteDirectPlaybackFailed() }
            reopenLive(reason: "stream failure")
        case .abandonRestart:
            break // handled above
        case .giveUp:
            // The last attempt failed THROUGH the proxy: release the sticky
            // pin, as the film give-up does (`noteProxiedPlaybackFailed`).
            if usingProxy { StreamTransportPolicy.shared.noteProxiedPlaybackFailed() }
            giveUpOnLiveChannel(recoveryExhausted ? "recovery budget spent" : "failed again after its re-negotiation")
        }
    }

    #if os(iOS)
    @objc private func closeTapped() {
        closePlayer(.user)
    }

    /// Native Picture-in-Picture via SwiftVLC's libVLC pixel-buffer →
    /// `AVPictureInPictureController` pipeline (works for all content incl.
    /// MKV/Dolby-Vision — no AVPlayer handoff needed).
    @objc private func pipTapped() {
        guard let pip = pipController else { return }
        pip.toggle()
    }

    /// Single tap → toggle HUD (deferred ~0.28 s so a double tap can pre-empt
    /// it). Double tap → seek ∓10 s by screen half; a hidden HUD stays hidden
    /// (skip glyph is the only feedback), a visible HUD just gets its timer
    /// reset.
    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        let now = CACurrentMediaTime()
        let x = g.location(in: view).x
        if now - lastTapTime < 0.30 {
            // Second tap inside the window → double tap (seek).
            pendingTapWork?.cancel()
            pendingTapWork = nil
            lastTapTime = 0
            // A channel seeks inside its window — none before it exists, and
            // nothing during an opening (`userSeeksAllowed`, no glyph then).
            let forward = x >= view.bounds.width / 2
            guard seeks.skip(
                bySeconds: forward ? PlayerSkipConfig.intervalSeconds : -PlayerSkipConfig.intervalSeconds
            ) else { return }
            showSkipGlyph(forward: forward)
            if controlsVisible { scheduleHideControls() }
            return
        }
        lastTapTime = now
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lastTapTime = 0
            self.pendingTapWork = nil
            // A tap on the picture beside the « Chaînes » panel closes it,
            // and only it: the HUD stays, back on its timer.
            if self.channelsSurfaceOpen {
                self.closeChannelsSurface()
                return
            }
            if self.controlsVisible {
                // Table mode, deck locked: a tap never hides it (only the lock decides).
                if PlayerPostureLayout.tapHides(mode: self.layoutMode, locked: self.hudLocked) {
                    self.hideControlsImmediately()
                }
            } else { self.showControls(); self.scheduleHideControls() }
        }
        pendingTapWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
    }

    /// Interactive swipe-down dismissal. The presented view tracks the finger
    /// (translation + slight fade + corner rounding); past 25% of the screen
    /// height or on a downward flick the player slides off and dismisses —
    /// `.overFullScreen` keeps the underlying screen in the hierarchy, so the
    /// app is revealed live behind the drag. Otherwise it springs back.
    @objc private func handleDismissPan(_ g: UIPanGestureRecognizer) {
        let height = max(view.bounds.height, 1)
        let ty = max(0, g.translation(in: view).y)
        switch g.state {
        case .began:
            view.clipsToBounds = true
            dismissPastThreshold = false
            dismissHaptic.prepare()
        case .changed:
            view.transform = CGAffineTransform(translationX: 0, y: ty)
            view.alpha = 1 - 0.35 * min(1, ty / height)
            view.layer.cornerRadius = min(24, ty * 0.2)
            // One haptic tick per threshold crossing — "release here closes".
            let past = ty > height * 0.25
            if past != dismissPastThreshold {
                dismissPastThreshold = past
                if past { dismissHaptic.impactOccurred() }
            }
        case .ended, .cancelled:
            let flick = g.velocity(in: view).y > 900
            if g.state == .ended, ty > height * 0.25 || flick {
                // In a Watch Together group the release is a question, not a
                // close: the surface springs back under « Quitter la séance ? »
                // and only the alert's destructive action dismisses — with an
                // ordinary animated dismiss, since the slide has been undone.
                if askBeforeLeavingGroupIfNeeded(.user) {
                    springBackFromDismissPan()
                    return
                }
                UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseIn) {
                    self.view.transform = CGAffineTransform(translationX: 0, y: height)
                    self.view.alpha = 0
                } completion: { _ in
                    // The slide already played the exit; a second animated
                    // cross-dissolve here would double-animate.
                    self.dismiss(animated: false)
                }
            } else {
                springBackFromDismissPan()
            }
        default:
            break
        }
    }

    /// Returns the dragged surface to rest — a release short of the threshold,
    /// or one turned into the leave question.
    private func springBackFromDismissPan() {
        UIView.animate(withDuration: 0.3, delay: 0,
                       usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
            self.view.transform = .identity
            self.view.alpha = 1
            self.view.layer.cornerRadius = 0
        }
    }

    /// Only begin the dismiss pan on a predominantly-downward drag — sideways
    /// motion belongs to the chapter strip / double-tap zones, and a slider
    /// scrub in progress must never tug the whole surface.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPan,
              let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        // Under the « Chaînes » panel a swipe on the picture is not a close.
        guard !isScrubbing, !channelsSurfaceOpen else { return false }
        let v = pan.velocity(in: view)
        return v.y > 0 && abs(v.y) > abs(v.x)
    }

    /// The dismiss pan and hold-boost only track touches landing on the bare
    /// video surface — HUD buttons, the slider, and the chapter strip keep
    /// their own touches.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === dismissPan || gestureRecognizer === holdPress else { return true }
        return touch.view === videoView
    }

    /// Hold-to-2×: boost while the press is held, restore the user-selected
    /// rate on release. The skip HUD doubles as the "2×" indicator (manually
    /// held visible — its usual auto-hide is for transient chapter jumps).
    @objc private func handleHoldBoost(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            // No 2× on a channel: it would only drain the live buffer.
            guard enginePlaying, !isLive else { return }
            isHoldBoosting = true
            try? player.setPlaybackRate(.double)
            skipHUDHide?.cancel()
            skipHUD.text = "2× ▸▸"
            skipHUD.alpha = 1
        case .ended, .cancelled, .failed:
            guard isHoldBoosting else { return }
            isHoldBoosting = false
            applyEngineRate(reason: "fin du 2×")
            UIView.animate(withDuration: 0.25) { self.skipHUD.alpha = 0 }
        default:
            break
        }
    }

    // The funnel of the ±10 s buttons, the VoiceOver adjust of the scrub bar
    // and the keyboard arrows: on a channel, inside its window only; never
    // during an opening (`userSeeksAllowed`, through `SeekMachine.skip`).
    @objc private func iosSkipBack() { iosSkip(forward: false) }
    @objc private func iosSkipForward() { iosSkip(forward: true) }

    /// `false` when the skip was refused: no glyph, no hide timer.
    @discardableResult
    private func iosSkip(forward: Bool) -> Bool {
        guard seeks.skip(
            bySeconds: forward ? PlayerSkipConfig.intervalSeconds : -PlayerSkipConfig.intervalSeconds
        ) else { return false }
        showSkipGlyph(forward: forward)
        scheduleHideControls()
        return true
    }

    // MARK: - iPad hardware-keyboard shortcuts
    //
    // Space = play/pause, ←/→ = seek ∓10 s. Both seek shortcuts route through the
    // documented coalesced path (`SeekMachine.skip(bySeconds:)`) via the
    // existing iOS skip handlers — never a direct engine seek. Wired as UIKit key
    // commands so they coexist with the gesture/HUD stack without touching it.
    /// Not in table mode: on the iPhone Duo half-folded, a first responder that
    /// takes key commands makes the system treat touches on the lower screen as
    /// a request for its keyboard — the deck's blocks stopped responding and
    /// the software keyboard rose over them (simulator, 2026-10-07).
    override var canBecomeFirstResponder: Bool { layoutMode == .regular }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if dismissIfReleasedBeforeLoad() { return }
        view.window?.windowScene?.askStatusBarAgain()
        becomeFirstResponder()
        // The hinge's first reading can land before the view has its size.
        applyLayoutMode()
        // The first layout decision has been made, whatever the mode (an
        // unchanged mode returns early from `applyLayoutMode`): a later fold
        // into table mode must not show the HUD for this open's sake.
        openingHidHUDBeforeMode = false
    }

    override var keyCommands: [UIKeyCommand]? {
        let cmds = [
            UIKeyCommand(input: " ", modifierFlags: [], action: #selector(keyTogglePlayPause)),
            UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(keySeekBackward)),
            UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(keySeekForward))
        ]
        // Space/arrows are otherwise absorbed by system scroll/select behavior.
        cmds.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return cmds
    }

    @objc private func keyTogglePlayPause() { showControls(); playPauseTapped() }
    // A channel seeks inside its window (`iosSkip` gates it). The HUD shows
    // only for an accepted skip: a refused arrow during an opening must not
    // raise a HUD reading ~0:00 over the opening screen.
    @objc private func keySeekBackward() { if iosSkip(forward: false) { showControls() } }
    @objc private func keySeekForward() { if iosSkip(forward: true) { showControls() } }

    @objc private func scrubberTouchDown() {
        // A channel drags inside its window, once it has one; no drag during
        // an opening (before `cancelPending`, which would drop the resume
        // seek's settle).
        guard userSeeksAllowed else { return }
        isScrubbing = true
        seeks.cancelPending() // a live drag supersedes a queued skip
        // Freeze the HUD for the whole drag — re-armed on touch-up.
        hideControlsWorkItem?.cancel()
        updateScrubPreview()
    }

    @objc private func scrubberChanged() {
        // `UISlider` delivers a final `.valueChanged` AFTER `.touchUpInside` —
        // measured on device: same millisecond, `isTracking` already false,
        // whereas every in-drag event has it true. That trailing event must not
        // touch ANY state, so bail before the two writes below.
        //
        // Letting it through was a session-killer, and one cause of three
        // symptoms: it re-armed `isScrubbing` — which only `scrubberDone` ever
        // clears, and which had just run — so `refreshTimeUI()` bailed on its
        // first line for every subsequent tick (labels and bar frozen while the
        // film played on) and `gestureRecognizerShouldBegin` kept refusing the
        // swipe-down-to-dismiss; and it cancelled the `hideControlsWorkItem`
        // that `scrubberDone` had just scheduled, so the HUD never auto-hid
        // again either.
        //
        // Testing `isTracking` and still falling through is NOT enough: that
        // fixes the flag but keeps the cancel, which leaves the HUD up for good.
        guard slider.isTracking, userSeeksAllowed else { return }
        isScrubbing = true
        hideControlsWorkItem?.cancel()
        let length = scrubSpanMs
        guard length > 0 else { return }
        let target = scrubTargetMs(progress: slider.value)
        if isLive {
            // The badge previews where the release lands: « EN DIRECT » at
            // the far right, else how far behind.
            paintLiveState(position: target, preview: true)
            updateScrubPreview()
            return
        }
        // Both labels: the time left stayed at the old position for the drag.
        writeTimeLabels(position: target, lengthMs: length)
        updateScrubPreview()
    }

    @objc private func scrubberDone() {
        scrubPreview.isHidden = true
        let length = scrubSpanMs
        guard length > 0, userSeeksAllowed else {
            isScrubbing = false
            #if os(iOS)
            if layoutModePending { applyLayoutMode(force: true) }
            #endif
            return
        }
        userEngineSeek(ms: scrubTargetMs(progress: slider.value))
        isScrubbing = false
        scheduleHideControls()
        #if os(iOS)
        if layoutModePending { applyLayoutMode(force: true) }
        #endif
    }

    /// Positions + populates the trickplay bubble for the slider's value.
    private func updateScrubPreview() {
        guard trickplay.isAvailable, lengthMs > 0 else { return }
        let ms = Int32(Float(lengthMs) * slider.value)
        lastPreviewMs = ms
        let trackWidth = slider.bounds.width
        guard trackWidth > 0 else { return }
        let half: CGFloat = 80 // preview width / 2 — keep the bubble on-screen
        let x = min(max(trackWidth * CGFloat(slider.value), half), trackWidth - half)
        scrubPreviewCenterX?.constant = x
        scrubPreview.isHidden = false
        refreshScrubPreviewImage()
    }

    private func setPlayPauseIcon(playing: Bool) {
        var config = playPauseButton.configuration ?? UIButton.Configuration.plain()
        config.image = UIImage(systemName: playing ? "pause.fill" : "play.fill",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .bold))
        if layoutMode == .tabletop {
            config = TabletopHUDStyle.block(symbol: playing ? "pause.fill" : "play.fill", pointSize: 54, emphasized: true)
        }
        // A real glyph change crossfades; a re-dress (table mode) does not.
        let glyphChanged = shownPlayPauseGlyph != nil && shownPlayPauseGlyph != playing
        shownPlayPauseGlyph = playing
        if glyphChanged && MotionEffects.isEnabledNow {
            UIView.transition(with: playPauseButton, duration: CinemaMotion.glyphCrossfade, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.playPauseButton.configuration = config
            }
        } else {
            playPauseButton.configuration = config
        }
        // The glyph shows what the press WILL do, and so must the label: a
        // button drawn as ⏸ is the one that pauses.
        playPauseButton.accessibilityLabel = playing ? hudA11y.pause : hudA11y.play
    }
    #endif

    // MARK: - Auto-hide

    /// Any drag of the chapter strip counts as interaction — keep the HUD alive
    /// and re-arm the hide timer once the user stops.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if controlsVisible { scheduleHideControls() }
    }

    private func scheduleHideControls() {
        hideControlsWorkItem?.cancel()
        #if os(iOS)
        // Table mode, deck locked: it never hides by itself.
        if !PlayerPostureLayout.autoHides(mode: layoutMode, locked: hudLocked) { return }
        #else
        // Under the info panel the HUD is already hidden: hiding it again 4 s
        // after a play/pause re-asked for focus, which left the button the
        // viewer stood on for the panel's first one.
        if infoPanelVisible { return }
        #endif
        // Never auto-hide while a track/chapter picker is up — the controls must
        // stay put behind it so focus returns somewhere sensible.
        if pickerPresented { return }
        // Nor under the « Chaînes » panel / strip: it closes on a pick, its ✕,
        // a tap on the picture or Menu — never on a timer.
        if channelsSurfaceOpen { return }
        #if os(tvOS)
        // Nor under « Épisodes » (a pick or Menu closes it).
        if episodePanelOpen { return }
        #endif
        // Nor under VoiceOver: a HUD that fades every 4 s takes the element the
        // user is swiping to away from under them (audit 2026-09-22, U6).
        if UIAccessibility.isVoiceOverRunning { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.pickerPresented, !self.channelsSurfaceOpen else { return }
            self.hideControlsImmediately()
        }
        hideControlsWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: work)
    }

    private func hideControlsImmediately() {
        // A hidden HUD has nothing left to hide: a timer armed before a manual
        // hide (tap) would otherwise fire on the NEXT showing — the locked deck
        // re-revealed on entering table mode vanished 4 s later.
        hideControlsWorkItem?.cancel()
        controlsVisible = false
        UIView.animate(withDuration: 0.25) { self.controlsContainer.alpha = 0 }
        #if os(iOS)
        clearSkipButton(over: 0.25)
        #else
        scrubPreview.isHidden = true
        #endif
        placeCornerPrompts(over: 0.25)
        controlsContainer.isUserInteractionEnabled = false
        refreshOpeningLoaderYield()
        #if os(tvOS)
        // The strip and « Épisodes » live in the HUD: they go with it.
        hideChannelStrip()
        setEpisodePanelShown(false, animated: false)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        #else
        dismissChannelsPanel()
        #endif
    }

    private func showControls() {
        controlsVisible = true
        #if os(iOS)
        refreshTabletopThumbnail()
        #endif
        // Paints of the hidden HUD were skipped, so catch the labels up before
        // they fade in — otherwise they show the position as of the last time
        // the HUD was visible until the next engine tick lands.
        refreshTimeUI()
        UIView.animate(withDuration: 0.2) { self.controlsContainer.alpha = 1 }
        #if os(iOS)
        clearSkipButton(over: 0.2)
        #endif
        placeCornerPrompts(over: 0.2)
        controlsContainer.isUserInteractionEnabled = true
        refreshOpeningLoaderYield()
        #if os(tvOS)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        #endif
    }

    // MARK: - Engine events

    /// SwiftVLC has no distinct `.ended` state — libVLC 4.0 end-of-media
    /// surfaces as `.stopped`. Distinguish a natural end (autoplay / overlay)
    /// from teardown / media-swap via the tear-down flag + a near-end / not-
    /// just-started guard.
    private func onEngineStateChanged(_ state: PlayerState) {
        // Diagnostics: libVLC's own view of the seek, next to the settle
        // window's (`.buffering` while frames flow is the suspect).
        logger.info("engine-state \(String(describing: state), privacy: .public)")
        switch state {
        case .error:
            handleEngineFailure("error")
        case .opening, .buffering:
            // Opening a stream or re-buffering mid-playback → show the spinner so
            // the gap reads as "loading", not "frozen". Cleared by .playing or the
            // first time tick.
            setLoading(true)
            if syncPlay.isInGroup { syncPlay.reportBuffering() }
        case .stopped:
            // Read BEFORE the window is dropped: a seek that ran into EOF is
            // where the engine was, and the clock may say 0 by now.
            let stopPositionMs = PlaybackEndPolicy.stopPositionMs(
                engineMs: currentMs, lastKnownMs: lastKnownPositionMs,
                settlingSeekTargetMs: seeks.heldTargetMs
            )
            seeks.endSettle() // no frames are coming — a pending settle is moot
            // Diagnostics: libVLC has no distinct `.ended`, so every teardown,
            // error and real EOF arrives here. Log the four gate inputs so a
            // missing end-of-series card can be attributed to the gate rather
            // than guessed at.
            // nil ⇒ a fresh open has not reached its play() yet (logged as -1).
            let sincePlay = lastPlayStart.map { Date().timeIntervalSince($0) }
            logger.info("""
                end-gate .stopped tearingDown=\(self.isTearingDown, privacy: .public) \
                sincePlay=\(sincePlay ?? -1, format: .fixed(precision: 2), privacy: .public) \
                currentMs=\(self.currentMs, privacy: .public) \
                stopPos=\(stopPositionMs, privacy: .public) lengthMs=\(self.lengthMs, privacy: .public) \
                opened=\(self.mediaConfirmedOpen, privacy: .public) hls=\(self.isAdaptiveStream, privacy: .public)
                """)
            switch PlaybackEndPolicy.decide(
                isTearingDown: isTearingDown,
                secondsSincePlayStart: sincePlay,
                currentMs: stopPositionMs, lengthMs: Int64(lengthMs),
                mediaConfirmedOpen: mediaConfirmedOpen,
                isAdaptiveStream: isAdaptiveStream,
                isLive: isLive
            ) {
            case .failedOpen:
                // The HLS manifest never produced a demuxer (an origin RST on
                // the playlist fetch is the measured cause). libVLC reports a
                // clean stop with no error, so this used to wait out the whole
                // open watchdog on a frozen 0:00. The retry branch reopens
                // through the proxy and, on a second failure, shows the alert.
                logger.error("VLC stopped before the HLS stream of \(self.itemId, privacy: .public) ever opened — retrying now")
                handlePlaybackError()
            case .recheck(let delay):
                scheduleFailedOpenRecheck(after: delay)
            case .ended:
                endedAtMs = stopPositionMs
                handlePlaybackEnded()
            case .unexpectedStop:
                // The stream died mid-film and libVLC reported a CLEAN EOF, so
                // `.error` never fires and the recovery below was unreachable:
                // the old `else { return }` left a black screen with no retry,
                // no alert and no spinner (95 s measured in recette). Route it
                // to the same one-shot retry the error path uses.
                logger.error("""
                    VLC stopped \(Int64(self.lengthMs) - stopPositionMs, privacy: .public)ms short of the end \
                    for \(self.itemId, privacy: .public) — treating as a stream failure
                    """)
                failureStopPositionMs = stopPositionMs
                handleEngineFailure("stop")
            case .ignore:
                break
            }
        case .playing:
            // `.playing` can be reported while a seek is still re-buffering, so
            // defer to the settle window rather than clearing the spinner blindly.
            // …and defer to the open gate too: a bare `.playing` is exactly the
            // signal that used to hide the spinner over a stream that never
            // opened. See `clearLoadingIfOpen()`.
            if !seeks.sampleSettle() { clearLoadingIfOpen() }
            // NOTE: `.playing` deliberately does NOT clear the retry budget —
            // `noteMediaOpened()` owns that. libVLC reports `.playing` as soon
            // as the input starts, BEFORE a demuxer exists, so a stream that
            // never opens still gets one. Clearing it here meant the "retry
            // once" bound never held: every watchdog fire re-entered the retry
            // branch, looping silently every 30s on a frozen 0:00 screen (HUD
            // showing pause, i.e. "playing") instead of surfacing the error.
            // libVLC resets rate on media swap — re-apply the engine rate
            // (the user's speed, or the TrueHD regrouping rate). The funnel
            // compares against the policy's output with a 1e-6 tolerance: the
            // old 0.01 threshold could not see the 2·10⁻⁵ TrueHD step. It
            // stands aside while a hold-boost owns the rate.
            applyEngineRate(reason: "lecture")
            #if os(iOS)
            setPlayPauseIcon(playing: !pauseAwaitsPicture)
            #endif
            refreshNowPlayingRate(playing: true)
            announceSyncPlayReadyIfPositionIsReal(isPlaying: true)
        case .paused:
            sleepPausePending = false
            seeks.endSettleInPause()
            clearLoadingIfOpen()
            #if os(iOS)
            setPlayPauseIcon(playing: false)
            #endif
            refreshNowPlayingRate(playing: false)
            announceSyncPlayReadyIfPositionIsReal(isPlaying: false)
        default: break
        }
    }

    /// Sub-second sync of the Lock Screen widget's play/pause indicator on
    /// engine state transitions — the 1 s tick alone would lag visibly here.
    private func refreshNowPlayingRate(playing: Bool) {
        let dur: Double? = lengthMs > 0 ? Double(lengthMs) / 1000 : nil
        nowPlaying.update(
            elapsed: Double(currentMs) / 1000,
            duration: dur,
            rate: playing ? 1.0 : 0.0
        )
    }

    private func handlePlaybackEnded() {
        guard !didReportEnd else { return }
        didReportEnd = true
        // Diagnostics: the three inputs that decide between autoplay, the
        // end-of-series card and a bare dismiss.
        logger.info("""
            end-branch autoPlayNext=\(self.autoPlayNext, privacy: .public) \
            nextUpCancelled=\(self.nextUpCancelledForThisItem, privacy: .public) \
            hasNext=\(self.nextEpisode != nil, privacy: .public) \
            hasNavigator=\(self.episodeNavigator != nil, privacy: .public)
            """)
        cancelOpenWatchdog()
        nextUpCard?.hide()
        let action = EpisodeEndPolicy.action(
            autoPlayNext: autoPlayNext, nextUpCancelled: nextUpCancelledForThisItem,
            hasNext: nextEpisode != nil, hasNavigator: episodeNavigator != nil,
            sleepPausePending: sleepPausePending
        )
        if action == .hold {
            logger.notice("end held: the sleep timer's pause came too late")
            endHeldBySleepTimer = true
            didReportEnd = false
            return
        }
        if action == .playNext, let next = nextEpisode {
            didReportEnd = false
            navigateToEpisode(next, isAutoplay: true)
            return
        }
        reporter?.reportStop()
        sleepActive = false // nothing left to pause
        if action == .endOfSeries {
            showEndOfSeriesOverlay()
        } else {
            closePlayer(.system)
        }
    }

    /// Closes the option menu (and « Épisodes » on tvOS) when the media
    /// underneath it changes.
    ///
    /// Its rows address the tracks of the media that raised it, and a panel that
    /// survives an episode swap keeps both `preferredRow` — so the end-of-series
    /// card's Done button is unreachable — and `pickerPresented`, which pins the
    /// HUD open for the rest of the session.
    private func closeOptionPanelForMediaChange() {
        #if os(tvOS)
        if episodePanelOpen { closeEpisodePanel() }
        guard optionPanel != nil else { return }
        #else
        // Being dismissed: a row was tapped, its action ends the picker.
        guard let sheet = pickerSheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed else { return }
        sheet.dismiss(animated: true)
        #endif
        endPicker()
    }

    private func showEndOfSeriesOverlay() {
        // Gated on `episodeNavigator != nil` (series playback only).
        Task { [weak self] in
            guard let self else { return }
            // `fetchChapters` already resolved the series name at playback start
            // — reuse it and only fall back to a fresh `getItem` if it's missing
            // (e.g. chapters never loaded). Saves a redundant item fetch at the
            // end of every series episode.
            let seriesName: String
            var isEpisode = self.resolvedIsEpisode ?? true
            if let cached = self.resolvedSeriesName {
                seriesName = cached
            } else {
                let item = try? await self.apiClient.getItem(userId: self.userId, itemId: self.itemId)
                seriesName = item?.seriesName ?? item?.name ?? self.titleText
                if let item { isEpisode = item.type == .episode }
            }
            // A Menu press during that await dismisses the player; the
            // continuation would then add a scrim and write focus state into a
            // controller already tearing down.
            guard !self.isTearingDown else { return }
            // The last film of a collection or of a playlist has no « épisodes ».
            let subtitle = self.loc.localized(isEpisode ? "player.finishedSeries.subtitle" : "player.finishedQueue.subtitle")
            #if os(tvOS)
            // A card rather than a `UIAlertController`. The alert was inherited
            // from the old native player's end-of-series controller, whose tvOS
            // branch used one because `AVPlayerViewController` locks its focus
            // environment —
            // a constraint this presenter does not have: it is a plain
            // `UIViewController`, and `NextUpCountdownView` already proves a
            // custom card's button takes focus here. iOS was getting the
            // blurred card all along; tvOS got the system dialog.
            self.presentEndOfSeriesCard(seriesName: seriesName, subtitle: subtitle)
            #else
            let alert = UIAlertController(
                title: String(format: self.loc.localized("player.finishedSeries.title"), seriesName),
                message: subtitle,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: self.loc.localized("player.finishedSeries.done"), style: .default) { [weak self] _ in
                self?.closePlayer(.user)
            })
            self.presentPlayerAlert(alert)
            #endif
        }
    }

    #if os(tvOS)
    /// The "you finished {series}" card. Owns the screen: the HUD is hidden and
    /// its own Done button takes focus, so the Menu button and a click both
    /// reach it.
    private func presentEndOfSeriesCard(seriesName: String, subtitle: String) {
        guard endOfSeriesCard == nil else { return }
        // Or its rows would outrank this card's Done button in the focus map.
        closeOptionPanelForMediaChange()

        let card = TVEndOfSeriesCard(
            title: String(format: loc.localized("player.finishedSeries.title"), seriesName),
            subtitle: subtitle,
            doneTitle: loc.localized("player.finishedSeries.done")
        )
        card.doneButton.addTarget(self, action: #selector(endOfSeriesDoneTapped), for: .primaryActionTriggered)
        card.pin(to: view)
        endOfSeriesCard = card

        // The card owns the screen from here: hide the HUD so the transport
        // can neither be seen behind the scrim nor claim focus from it.
        hideControlsWorkItem?.cancel()
        hideControlsImmediately()
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        UIView.animate(withDuration: 0.25) { card.alpha = 1 }
    }

    @objc private func endOfSeriesDoneTapped() {
        closePlayer(.user)
    }
    #endif

    /// `recoveryExhausted`: called by `giveUpAfterSpentRecovery` — a rebuild
    /// net found the shared budget spent, so this gives up without a retry.
    private func handlePlaybackError(recoveryExhausted: Bool = false) {
        // A live channel has its own recovery (one re-negotiation, then « La
        // chaîne ne répond plus »), decided before any effect below.
        if isLive {
            failureStopPositionMs = nil
            handleLivePlaybackFailure(recoveryExhausted: recoveryExhausted)
            return
        }
        cancelOpenWatchdog()
        // Where it failed — read BEFORE the settle window is dropped. Both the
        // loop guard and the retry's resume read `lastKnownPositionMs`.
        lastKnownPositionMs = PlaybackRetryPolicy.failurePositionMs(
            stopPositionMs: failureStopPositionMs,
            settlingTargetMs: seeks.heldTargetMs,
            lastKnownMs: lastKnownPositionMs
        )
        failureStopPositionMs = nil
        seeks.endSettle() // the media is being reloaded (or given up on)
        // The decision is pure and unit-tested (`PlaybackRetryPolicy`); this
        // method owns only its effects.
        var decision = PlaybackRetryPolicy.decide(
            didRetry: didRetry,
            errorAlertShowing: errorAlert != nil,
            retryPending: pendingRetryToken != nil,
            usingProxy: usingProxy,
            routeChanged: PlaybackRetryPolicy.routeChanged(
                negotiated: info.url, currentDial: apiClient.currentDialURL()
            ),
            recoveryExhausted: recoveryExhausted
        )
        var giveUpReason: PlaybackGiveUpReason = recoveryExhausted ? .recoveryExhausted : .retryFailed
        // A failure that keeps coming back at the same place (a truncated
        // file) would be retried for ever: every reopen renews `didRetry`.
        if case .retry = decision,
           retryLoop.isSpent(at: Int64(lastKnownPositionMs), paused: pauseIntended) {
            logger.error("VLC error for \(self.itemId, privacy: .public) — failure \(self.retryLoop.retries, privacy: .public) at the same place, no more retries")
            decision = .giveUp(releaseStickyProxy: usingProxy)
            giveUpReason = .samePlace
            // Spent, as a failed retry leaves it: a late signal of this same
            // failure (the trailing `.stopped` of an `.error`) is then `.ignore`
            // instead of a second give-up, and a failed « Reprendre plus loin »
            // negotiation ends on the alert instead of a retry of the released
            // session. `reResolveAndResume` renews it when its open succeeds.
            didRetry = true
        }
        let releaseStickyProxy: Bool
        switch decision {
        case .rebuildOnCurrentRoute:
            // The stream was negotiated on a route that is no longer dialled
            // (LAN ⇄ public): a retry would reopen the dead host. A refused
            // rebuild (budget spent, closing, or this IS a rebuild's own failed
            // negotiation surfacing — `reResolve` still begun) gives up below.
            // Spent BEFORE the rebuild: only `noteMediaOpened()` renews it (a
            // successful rebuild re-arms it for its own open), and the shared
            // rebuild budget bounds the rest.
            didRetry = true
            logger.error("VLC error for \(self.itemId, privacy: .public) at \(self.elapsedSincePlay(), privacy: .public) — route changed (now \(ServerRouteController.shared.route.rawValue, privacy: .public)), re-negotiating")
            // Armed now, as the retry does: the failed attempt's trailing
            // `.stopped` lands during the negotiation and must be ignored.
            beginOpenLoading()
            let fromMs = PlaybackRetryPolicy.rebuildFromMs(
                lastKnownPositionMs: lastKnownPositionMs, startTime: startTime
            )
            if rebuildSpendingRecovery(from: fromMs) { return }
            // Refused because the player is closing: nothing to surface — the
            // old `.retry` did nothing on teardown either (no alert, no
            // session release, no diagnostics upload on a closing player).
            guard !isTearingDown else { return }
            releaseStickyProxy = usingProxy
        case .retry(let noteDirectFailure):
            didRetry = true
            logger.error("VLC error for \(self.itemId, privacy: .public) at \(self.elapsedSincePlay(), privacy: .public) — retrying once")
            // A direct attempt failed: pin the rest of the session to the proxy
            // so we stop re-rolling the dice on the flaky direct path. This is
            // unconditional again now that the proxy can serve a manifest —
            // latching is exactly right on a network where `getaddrinfo` fails
            // for every URL, since the proxy is then the ONLY path that works
            // (measured: libVLC `cannot resolve` while URLSession returns 200).
            if noteDirectFailure { StreamTransportPolicy.shared.noteDirectPlaybackFailed() }
            // Armed NOW rather than after the await below: the failed attempt's
            // own trailing `.stopped` lands during it, and `beginOpenLoading` is
            // what tells the end gate to ignore it (and puts the spinner up).
            beginOpenLoading()
            retryTokenCounter += 1
            let token = retryTokenCounter
            pendingRetryToken = token
            let gen = navGeneration
            Task { [weak self] in
                // Always retry via the proxy (direct is the path that stalls on
                // broken IPv6, and the proxy authenticates by header); fall back
                // to direct only if it can't start — the one open that carries
                // `ApiKey` (see `streamURL`). But first make sure the proxy can
                // still take a connection: a listener that died unseen refused
                // the retry too, and that is how one dead socket became
                // « Lecture impossible » on every title until the app was killed
                // (see `CinemaxStreamProxy.restartListenerIfNotAccepting`).
                await StreamTransportPolicy.shared.prepareProxyForRetry()
                // Superseded while waiting (an episode swap or a wake re-resolve
                // cleared the token and owns the screen now): not ours any more.
                guard let self, self.pendingRetryToken == token else { return }
                guard !self.isTearingDown, gen == self.navGeneration else {
                    self.pendingRetryToken = nil
                    return
                }
                let (url, viaProxy) = self.streamOpenURL(for: self.info, tryProxy: true)
                // Assigned, not only raised: a retry that falls back to direct
                // after a PROXIED failure is no longer on the proxy.
                self.usingProxy = viaProxy
                guard let media = try? Media(url: url) else {
                    self.pendingRetryToken = nil
                    self.handlePlaybackError()
                    return
                }
                media.addOption(":network-caching=8000")
                self.attachExternalSubtitles(to: media)
                // A fresh media opens on libVLC's own track defaults (not the
                // remembered pick): let `applyServerTrackDefaultsIfNeeded` decide
                // again on it — the cascade, so a remembered pick or the
                // account's language comes back (seen on the bench: English kept
                // across every retry of a cut file, where libVLC took French).
                self.didApplyServerTrackDefaults = false
                self.requestedAudioTrackId = nil // a fresh media: its track ids are its own
                self.requestedAudioTrackDeadline = nil
                self.lastEngineRateTarget = nil
                // On a transcode the cascade reads no memory: a viewer's pick
                // is restored as such instead of the server's pick coming back.
                let keptPick = SubtitleHoldPolicy.retryRestore(
                    held: self.heldSubtitle, heldIsPick: self.heldSubtitleIsPick,
                    isTranscode: self.info.playMethod == .transcode
                )
                self.pendingRememberedSubtitleOrdinal = nil
                self.heldSubtitle = nil
                self.heldSubtitleIsPick = false
                self.subtitleCorrections = 0
                if let keptPick {
                    self.trackRestore = (audio: nil, subtitle: SubtitleHoldPolicy.keptOrdinal(held: keptPick, engineSelected: nil))
                    self.heldSubtitleIsPick = true
                }
                self.recordPlaybackDiagnostics()
                // A drop AFTER playback began (HTTP/2 RST on a proxied
                // server, transient blip): resume where it dropped instead
                // of restarting at 0. The initial resume-seek already fired,
                // so re-arm it and reset media state exactly like an episode
                // swap. A fresh-open failure (never played, position 0)
                // keeps its original `startTime` resume untouched.
                if let resume = PlaybackRetryPolicy.resumeSeconds(lastKnownPositionMs: self.lastKnownPositionMs) {
                    self.startTime = resume
                    self.didSeekToStart = false
                    self.hasValidTime = false
                    self.mediaLengthMs = 0
                }
                // A retry is a reopen too: it honours a pause like a rebuild —
                // a failed negotiation now lands here (M6-07).
                self.pauseOnOpen = self.pauseIntended
                self.activateSessionThenPlay(media)
            }
            return
        case .ignore:
            // Already given up and on screen: a second signal of the SAME
            // failure (its trailing `.stopped`, a late watchdog) must neither
            // stack another alert nor release the server session twice. Or a
            // retry is still readying the proxy: a late signal from the
            // attempt it replaces is not the retry failing.
            return
        case .giveUp(let release):
            releaseStickyProxy = release
        }
        logger.error("VLC error for \(self.itemId, privacy: .public) at \(self.elapsedSincePlay(), privacy: .public) — giving up")
        // From here every report holds `lastKnownPositionMs` (set above): the
        // engine's clock is back to 0 while `mediaConfirmedOpen` stays true.
        playbackGaveUp = true
        // Read before anything below moves them: the failed attempt's open
        // state, length and start (`DamagedFilePolicy`).
        let verdict = damagedFileVerdict(reason: giveUpReason)
        // The last attempt failed THROUGH the proxy: don't leave every future
        // playback pinned to it (see `noteProxiedPlaybackFailed`).
        if releaseStickyProxy { StreamTransportPolicy.shared.noteProxiedPlaybackFailed() }
        // A channel that reached here (its source forgot `isInfiniteStream`):
        // the reporter owns its ONE close, latched, so « Fermer »'s own stop
        // stays silent. A close here plus that stop would be two.
        // Its heartbeat stops beside it, as `giveUpOnLiveChannel`'s does: a
        // tick after the stop would report on the session just closed.
        if info.isChannel {
            reporter?.reportStop()
            progressTimer?.invalidate()
        } else {
            releaseServerSessionAfterFailure()
        }
        // The user is about to see « Lecture impossible » on a device whose log
        // nobody can reach: the diagnostics EXPORT is iOS-only, so on an Apple
        // TV this fault is otherwise unreportable — precisely the gap the upload
        // channel exists to close. Reported 2026-09-13 with the server log as
        // the only evidence: every attempt accepted by the server and stopped at
        // 0 ms, on three different titles, until the app was killed and
        // relaunched — a shape no server-side log can explain on its own.
        // `last_playback` already carries the transport (`route:` in
        // `recordPlaybackDiagnostics`), so the document answers the first
        // question such a report raises — direct or through the loopback proxy —
        // which decides whether `StreamTransportPolicy.directFailedThisSession`
        // (session-sticky, cleared only by a server switch) is the amplifier.
        DiagnosticsUploader.send(reason: "playback-failed", engine: "vlc")
        setLoading(false) // the error dialog now owns the screen
        let alert: UIAlertController
        switch verdict {
        case .generic:
            alert = UIAlertController(
                title: loc.localized("playback.error.title"),
                message: loc.localized("playback.error.generic"),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: loc.localized("playback.error.close"), style: .runByMenu(iOS: .default)) { [weak self] _ in
                self?.closePlayer(.system)
            })
        case .damagedFile(let positionMs, let resumeFromMs):
            // The player's own clock format (« 4:50 »): no helper says
            // « 4 min 50 » in the three languages.
            alert = UIAlertController(
                title: loc.localized("playback.error.damaged.title"),
                message: loc.localized(
                    "playback.error.damaged.message", PlayerTimeFormat.ms(Int32(clamping: positionMs))
                ),
                preferredStyle: .alert
            )
            if let resumeFromMs {
                let resume = UIAlertAction(
                    title: loc.localized("playback.error.damaged.resume"), style: .default
                ) { [weak self] _ in
                    self?.resumePastDamage(fromMs: resumeFromMs)
                }
                alert.addAction(resume)
                // Bold on iOS, the focused button on tvOS.
                alert.preferredAction = resume
            }
            // `.cancel`: the tvOS Menu button answers the alert with it.
            alert.addAction(UIAlertAction(title: loc.localized("playback.error.close"), style: .cancel) { [weak self] _ in
                self?.closePlayer(.system)
            })
        }
        // Set first: a second signal of this failure is judged on it, whether
        // or not a menu has to leave before the alert shows.
        errorAlert = alert
        presentPlayerAlert(alert, isWanted: { [weak self] in self?.errorAlert === alert })
    }

    /// `DamagedFilePolicy`'s inputs, read from the attempt that just failed:
    /// its open state, the markers libVLC logged since its `play()`, where it
    /// failed and the media's length. Logs the verdict when it is a damaged
    /// file — position and marker labels only (constants, nothing to scrub).
    private func damagedFileVerdict(reason: PlaybackGiveUpReason) -> PlaybackFailureVerdict {
        let seen = ContainerDamageLog.shared.seen(since: lastPlayStart ?? firstPlayStart)
        let markerAge = seen.map { Date().timeIntervalSince($0.lastAt) }
        let verdict = DamagedFilePolicy.verdict(
            reason: reason,
            transportAnswered: mediaConfirmedOpen,
            secondsSinceDamageMarker: markerAge,
            positionMs: Int64(lastKnownPositionMs),
            lengthMs: Int64(lengthMs),
            inGroup: syncPlay.isInGroup
        )
        if case .damagedFile(let positionMs, let resumeFromMs) = verdict {
            logger.error("""
                VLC damaged file for \(self.itemId, privacy: .public) at \
                \(PlayerTimeFormat.ms(Int32(clamping: positionMs)), privacy: .public) \
                (\(positionMs, privacy: .public) ms) — markers \
                \((seen?.markers ?? []).joined(separator: ","), privacy: .public) \
                last \(markerAge ?? -1, format: .fixed(precision: 1), privacy: .public)s before the failure, \
                resume further \(resumeFromMs.map { String($0 / 1000) + "s" } ?? "not offered", privacy: .public) \
                (length \(self.lengthMs, privacy: .public) ms, group \(self.syncPlay.isInGroup, privacy: .public))
                """)
        }
        return verdict
    }

    /// « Reprendre plus loin »: re-negotiates (the give-up released the server
    /// session) and reopens `fromMs` — the failure + 30 s — through the wake
    /// path, which keeps the version, renews `didRetry`, restarts the progress
    /// reports, and lets the open's track cascade and subtitle hold decide
    /// again. A new place: its own retry budget. Another failure there with the
    /// same signature shows the same alert with the new position.
    private func resumePastDamage(fromMs: Int64) {
        // The alert dismissed itself: nothing for `recoverFromErrorIfNeeded`
        // to dismiss — a second `dismiss` would take the player down with it.
        errorAlert = nil
        retryLoop = RetryLoopGuard()
        // Every fallback of this open (a failed negotiation, an open watchdog
        // before the resume seek) reads this as where to reopen: past the
        // damage, never back into it.
        lastKnownPositionMs = Int32(clamping: fromMs)
        logger.notice("VLC damaged file: resuming \(self.itemId, privacy: .public) past the damage @ \(fromMs / 1000, privacy: .public)s")
        setLoading(true)
        guard reResolveAndResume(from: Int32(clamping: fromMs), surfacingFailure: true) else {
            closePlayer(.system)
            return
        }
    }

    /// The PlaybackInfo negotiation succeeded but no playback will ever happen,
    /// so nothing will send a stop report — this is the only chance to hand the
    /// server's resources back. `stopEncoding` fires unconditionally: the engine
    /// may have pulled enough segments for the server to have started a job
    /// before failing.
    private func releaseServerSessionAfterFailure() {
        releaseServerSession(info)
    }

    /// Hands back the server resources held by a `PlaybackInfo` this presenter
    /// is abandoning without a stop report. Takes the info explicitly so it can
    /// release a *superseded* negotiation (the wake re-resolve replaces `info`
    /// wholesale) as well as the current one.
    private func releaseServerSession(_ stale: PlaybackInfo) {
        PlayerPresentation.releaseServerSession(stale, client: apiClient)
    }

    /// A media given up on opened after all, behind « Lecture impossible »
    /// (`PlaybackRetryPolicy.lateOpen`). `true`: it plays on, the alert goes
    /// (`noteMediaOpened`). Otherwise it is stopped, and either replaced by a
    /// fresh open at the held position — the alert leaving with it — or the
    /// alert stays, the position still held for the reports.
    private func acceptsLateOpen() -> Bool {
        // Already refused: a tick still queued from the media stopped below.
        guard lastPlayStart != nil else { return false }
        let held = PlaybackRetryPolicy.netRebuildFromMs(
            heldSeconds: heldPositionSeconds(holdingGivenUpResume: false), clockMs: 0
        )
        let action = PlaybackRetryPolicy.lateOpen(
            heldMs: held, isSeekable: player.isSeekable, canRebuild: pictureStall.recoveriesLeft > 0
        )
        logger.notice("""
            VLC late open of \(self.itemId, privacy: .public) after giving up: \(String(describing: action), privacy: .public) \
            held=\(held, privacy: .public) seekable=\(self.player.isSeekable, privacy: .public)
            """)
        if action == .keep { return true }
        // Asked first: the rebuild reads the tracks of the media stopped next.
        // Refused, or its negotiation failing, leaves the alert as it is.
        if action == .rebuild { _ = rebuildSpendingRecovery(from: held) }
        lastPlayStart = nil // its stop is not another failure
        player.stop()
        return false
    }

    /// The open watchdog already surfaced the failure alert, but libVLC then
    /// finished connecting (a stalled handshake recovered, or the IPv4 retry
    /// landed). Tear the alert down and let the video play rather than leaving
    /// the user stranded behind a "playback failed" dialog over a live stream.
    private func recoverFromErrorIfNeeded() {
        // Before the guard: an alert UIKit refused to present left no
        // `errorAlert`, and the media opening anyway is still a recovery.
        playbackGaveUp = false
        guard let alert = errorAlert else { return }
        errorAlert = nil
        didRetry = false
        alert.dismiss(animated: true)
    }

    // MARK: - Audio session ownership (wake-from-sleep resilience)

    /// Bring up the app-owned playback session, then open `media` — in that order,
    /// always.
    ///
    /// libVLC's audio-output module activates the `AVAudioSession` itself, which
    /// works on a clean cold start. But after the device sleeps and wakes, its
    /// `setActive(true)` fails with `AVAudioSessionErrorCodeCannotStartPlaying`
    /// (561015905) and the aout retries forever — audio output never starts,
    /// libVLC's playback clock stalls, and the user is stranded on a black frame
    /// even though the video decoder is running. Opening onto an already-active,
    /// app-owned session (`PlaybackAudioSession`) means its aout starts
    /// cleanly.
    ///
    /// The activation is a `mediaserverd` round-trip, so it runs off the main
    /// thread and this suspends rather than blocking. Two guards pay for that:
    ///
    /// - **before** the hop, so a player already torn down never enqueues an
    ///   activation *behind* its own `deactivate()` — that ordering would leave
    ///   the session active with no player behind it, and the serial queue can't
    ///   undo it (it orders work, it can't cancel a superseded activation);
    /// - **after** the hop, because the user can dismiss (`isTearingDown`) or
    ///   trigger an episode nav (`navGeneration` — `navigateToEpisode` bumps it
    ///   synchronously, then opens its own media) while we wait. Without the
    ///   generation re-check a slow activation would replay the *previous*
    ///   episode's media over the new one.
    private func activateSessionThenPlay(_ media: Media, isLiveRestart: Bool = false) {
        let gen = navGeneration
        Task { [weak self] in
            guard self?.isTearingDown == false else { return }
            await PlaybackAudioSession.activate()
            guard let self, !self.isTearingDown, gen == self.navGeneration else { return }
            // A give-up or a paused release during the hop does not bump the
            // generation: a restart then has nothing left to play (its target
            // is cleared by both — `resetLiveTimeline`).
            if isLiveRestart, self.liveRestartTargetMs == nil || self.errorAlert != nil { return }
            // If this is an error retry, it becomes the media on screen here:
            // from now on a failure is its own, so the give-up branch may speak.
            self.pendingRetryToken = nil
            self.lastPlayStart = Date()
            try? self.player.play(media)
            self.scheduleOpenWatchdog()
        }
    }

    // MARK: - App-lifecycle wake resilience

    /// Observes background/foreground so a stream that died during device sleep
    /// (Apple TV powered off, phone locked) is re-resolved and resumed instead
    /// of stranding the user on a generic playback error. The `@Sendable`
    /// observer closure hops `Task { @MainActor in … }` to reach `self`.
    private func setupLifecycleObservers() {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleDidEnterBackground() }
        }
        // Recover on `didBecomeActive` (NOT `willEnterForeground`): VideoToolbox
        // only issues a valid hardware decode session — and AVAudioSession only
        // activates — once the app is genuinely foreground-active. Restarting at
        // `willEnterForeground` builds an invalid VT session (black frame) and a
        // dead audio output.
        didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleDidBecomeActive() }
        }
    }

    private func handleDidEnterBackground() {
        openingBackgrounded = openingLoader.isOnScreen || openingWait != nil
        // The app may be killed from the app switcher without ever coming
        // back — count an engaged session now (see the reporter).
        reporter?.creditEngagementIfQualified()
        // Remember whether we were actively watching, where, and for how long, so
        // we can pick back up. (`.buffering`/`.opening` also count as "watching".)
        switch player.state {
        case .playing, .paused, .buffering, .opening:
            didBackgroundWhilePlaying = true
            positionAtBackgroundMs = rebuildPositionMs
            backgroundedAt = Date()
        default:
            didBackgroundWhilePlaying = false
            backgroundedAt = nil
        }
        #if os(tvOS)
        // A channel: a suspended app sends nothing, and the server kept its
        // job writing segments for ~9 min (bench 29/11: app frozen while
        // playing, reaped at 527 s; 100 s in the background, never reaped).
        // The wake re-opens it at the live edge anyway (`handleDidBecomeActive`
        // → `reResolveAndResume` → `reopenLive`, or the pause kept): release it
        // now. iOS plays a channel on in the background (audio).
        if isLive, liveSwapInFlight {
            // Its stream is released where it would play
            // (`releaseSwapIfBackgrounded`); the wake re-opens.
            didBackgroundWhilePlaying = true
        } else if isLive, didBackgroundWhilePlaying, errorAlert == nil {
            releasePausedLiveChannel("app in the background", settles: false)
        }
        #endif
    }

    private func handleDidBecomeActive() {
        // Only after a real trip to the background — not Control Center or
        // a banner, which resign active without leaving.
        if openingBackgrounded {
            openingBackgrounded = false
            resumeOpeningScreenAfterBackground()
        }
        sayLivePause()
        guard didBackgroundWhilePlaying else { return }
        didBackgroundWhilePlaying = false
        defer { backgroundedAt = nil }
        // Engine still REPORTS alive, but on tvOS a genuine sleep/power-off
        // invalidated the VT decode + audio sessions underneath it (the
        // "audio but black video" symptom). A real sleep ⇒ rebuild anyway.
        // iOS deliberately skips this: PiP and locked-screen-with-audio keep
        // a healthy session playing in the background, so a "reports alive"
        // engine there really IS alive — rebuilding would nuke working PiP.
        // A genuinely dead iOS stream has its engine stopped.
        #if os(tvOS)
        let sleptLong = (backgroundedAt.map { Date().timeIntervalSince($0) } ?? 0) >= Self.wakeRebuildThreshold
        #else
        let sleptLong = false
        #endif
        guard SleepTimerPolicy.rebuildsOnReturn(
            engineStopped: engineIsStopped, sleptLong: sleptLong, endHeld: endHeldBySleepTimer
        ) else { return }
        reResolveAndResume(from: positionAtBackgroundMs)
    }

    /// Back from the background with the opening screen up (an open spanning
    /// the trip — a tvOS zap in flight at Home, an iOS open): its sweep and
    /// zoom start again, and the wait clock restarts (the suspended time is
    /// not « slow » waiting).
    private func resumeOpeningScreenAfterBackground() {
        guard openingLoader.isOnScreen || openingWait != nil else { return }
        openingLoader.resumeMotion()
        openingWait = nil
        openingLoader.setSlow(false)
        updateOpeningLoader(loading: loadingIndicator.isAnimating)
    }

    /// Re-negotiates a FRESH PlaybackInfo (new `ApiKey` + `playSessionId`) for
    /// the current item and resumes from `ms`. Trimmed copy of
    /// `navigateToEpisode`'s media/proxy/seek machinery (no episode-graph
    /// changes). Guarded by `navGeneration` so a user episode-nav started during
    /// the await wins, and one-shot via `reResolve` (`ReResolveGate`).
    @discardableResult
    ///
    /// `surfacingFailure`: a failed negotiation goes to the error path (retry,
    /// then the alert) instead of the open watchdog. The stranded-seek rebuild
    /// needs it — its media is neither stopped nor re-opening, so the watchdog,
    /// whose guard reads the OLD media's time and length, would do nothing and
    /// leave the spinner turning for ever.
    private func reResolveAndResume(from ms: Int32, surfacingFailure: Bool = false) -> Bool {
        // A live swap is in flight: it is already opening a fresh stream, and
        // a rebuild now would bump `navGeneration` (dropping it) and release
        // the stream it just closed a second time.
        guard !isTearingDown, !liveSwapInFlight else { return false }
        // A live channel has no held position: the wake, the route change and
        // the picture / feed nets all re-open it at the live edge — and
        // through the ordered swap, which closes the old stream BEFORE the
        // new negotiation (this path negotiates first, then releases: two
        // streams at once, which a one-stream tuner refuses). Forked BEFORE
        // `reResolve.begin()`: the swap's own flag stands every failure path
        // and net down (engine stopped, heartbeat off, `failureAction` →
        // `.ignore`), and a gate begun here would outlive a re-open overtaken
        // by a zap — hiding the new channel's failures for up to a whole
        // negotiation.
        if isLive {
            // Paused: never play by itself — release the stream and keep the
            // pause; the next play re-opens at the live edge.
            if pauseIntended {
                releasePausedLiveChannel("re-open wanted (wake / route / stall net)")
            } else {
                reopenLive(reason: "re-open at the live edge (wake / route / stall net)")
            }
            return true
        }
        guard reResolve.begin() else { return false }
        // A committed-but-not-yet-landed skip is the user's intended position:
        // resume there rather than the stale pre-seek tick, then drop the pending
        // seek so it can't fire against the reloaded media or leave `refreshTimeUI`
        // frozen painting a target the new stream never reaches. Mirrors the
        // `seeks.cancelPending()` that `startPlayback`/`navigateToEpisode` do.
        let resumeMs = seeks.pendingTargetMs ?? ms
        seeks.cancelPending()
        // What the reports hold while this negotiates, and a retry or
        // « Lecture impossible » after it: a seek never landed left ~0 here.
        if resumeMs > 1000 { lastKnownPositionMs = resumeMs }
        navGeneration += 1
        let supersededRetry = pendingRetryToken != nil
        pendingRetryToken = nil // a retry of the media being replaced is moot
        let gen = navGeneration
        let resumeItemId = itemId
        let resumeSeconds = Double(resumeMs) / 1000.0
        // The version and the tracks on screen, captured while the old media
        // still describes them. A re-negotiation without `mediaSourceId` lets
        // the server rank the sources afresh — i.e. drops a version the user
        // picked on the fiche for the ranked default.
        let keptSourceId = info.mediaSourceId
        let keptTracks: (audio: Int?, subtitle: Int?)? = didApplyServerTrackDefaults && !player.audioTracks.isEmpty
            ? (audio: pendingAudioOrdinal ?? player.selectedAudioTrack.flatMap { player.audioTracks.firstIndex(of: $0) },
               subtitle: SubtitleHoldPolicy.keptOrdinal(
                   held: heldSubtitle,
                   engineSelected: player.selectedSubtitleTrack.flatMap { player.subtitleTracks.firstIndex(of: $0) }
               ))
            : nil
        let keptSubtitleIsPick = heldSubtitleIsPick
        logger.notice("VLC wake re-resolve for \(resumeItemId, privacy: .public) @ \(Int(resumeSeconds))s")
        let negotiationStart = Date()
        let clockAtStartMs = currentMs
        let picturesAtStart = player.statistics?.displayedPictures
        Task { [weak self] in
            guard let self else { return }
            defer { self.reResolve.end() }
            // A route probe in flight decides which base the client dials: never
            // re-negotiate on a route about to be abandoned.
            await ServerRouteController.shared.awaitPendingProbe()
            // Routes through `notifyIfUnauthorized`: a genuinely revoked token
            // triggers the confirm-before-logout cycle in AppState. A transient
            // failure just returns nil → leave the watchdog / error path to it.
            let dialAtStart = self.apiClient.currentDialURL()
            var negotiated = try? await self.apiClient.getPlaybackInfo(
                itemId: resumeItemId, userId: self.userId, maxBitrate: self.maxBitrate,
                mediaSourceId: keptSourceId
            )
            if negotiated == nil, !self.isTearingDown, gen == self.navGeneration {
                // The route moved UNDER the negotiation (leaving home on a
                // fading Wi-Fi: the request left for the LAN address, then the
                // path flipped): ask once more, on the route now dialled,
                // rather than give up without ever trying the public one.
                await ServerRouteController.shared.awaitPendingProbe()
                if ReResolveGate.renegotiatesAfterFailure(
                    dialAtStart: dialAtStart, dialNow: self.apiClient.currentDialURL()
                ) {
                    logger.notice("VLC re-resolve: route changed during the negotiation, asking again")
                    negotiated = try? await self.apiClient.getPlaybackInfo(
                        itemId: resumeItemId, userId: self.userId, maxBitrate: self.maxBitrate,
                        mediaSourceId: keptSourceId
                    )
                }
            }
            guard let fresh = negotiated else {
                logger.error("VLC re-resolve negotiation failed after \(Self.secondsSince(negotiationStart), privacy: .public)")
                // …and make sure there IS one: this re-resolve may have superseded
                // an error retry (its token was cleared above), which had already
                // cancelled the watchdog. Without re-arming it, nothing would ever
                // end that spinner. A no-op if the media is actually playing.
                guard !self.isTearingDown, gen == self.navGeneration else { return }
                // The watchdog alone could not end a spinner here: its guard
                // reads `hasValidTime` / `lengthMs`, which still described the
                // media from before the sleep, so it fired and did nothing — an
                // infinite spinner (or a frozen frame) with no alert on a Wi-Fi
                // that was not back yet.
                switch ReResolveGate.onNegotiationFailed(
                    supersededRetry: supersededRetry, surfacingFailure: surfacingFailure,
                    engineStopped: self.engineIsStopped
                ) {
                case .surfaceError:
                    // That retry was the one allowed attempt: surface the alert.
                    // (Or a stranded seek's rebuild: nothing else would.)
                    self.handlePlaybackError()
                case .armWatchdog(let markStopped):
                    if markStopped {
                        // Nothing plays: make the watchdog see it, so it hands
                        // the media to the error path (retry, then alert) — and
                        // say so meanwhile, rather than a still frame.
                        self.hasValidTime = false
                        self.mediaLengthMs = 0
                        self.setLoading(true)
                    }
                    self.scheduleOpenWatchdog()
                }
                return
            }
            // How long the rebuild sat on the old picture, and whether the POST
            // answered at all: a PlaybackInfo POST that times out (its own 20 s)
            // is swallowed by `_getPlaybackInfo` into a session-less direct
            // URL. 2026-10-21 lost 20.7 s here, between « wake re-resolve » and
            // the re-open, with nothing in the log to say which.
            logger.notice("""
                VLC re-resolve negotiated in \(Self.secondsSince(negotiationStart), privacy: .public) \
                session=\(fresh.playSessionId == nil ? "none (direct-stream fallback)" : "new", privacy: .public)
                """)
            // Closed (or superseded) during the negotiation: the session just
            // negotiated is nobody's, and no stop report will ever name it —
            // on a transcode, an orphan ffmpeg (recette 2026-10-08, M6-09).
            guard !self.isTearingDown, gen == self.navGeneration else {
                self.releaseServerSession(fresh)
                return
            }
            // A skip made DURING the negotiation went to the old engine; it is
            // where the viewer wants to be (M6-08: resumed at P−1 instead of
            // P−11), landed there from its buffer too (2027-01-01: 340, not 355).
            let oldClock = ReResolveGate.OldClock(
                atStartMs: clockAtStartMs, lastTickMs: self.lastKnownPositionMs,
                picturesShown: Self.picturesShown(since: picturesAtStart, now: self.player.statistics?.displayedPictures),
                elapsed: Date().timeIntervalSince(negotiationStart), rate: self.playbackRate
            )
            let resumeAtMs = self.seeks.pendingTargetMs ?? self.seeks.settlingTargetMs ?? self.seeks.lastUserTargetMs
                ?? ReResolveGate.carriedOnMs(from: resumeMs, clock: oldClock, lengthMs: self.lengthMs)
            self.seeks.cancelPending()
            let resumeAtSeconds = Double(resumeAtMs) / 1000.0
            // The negotiation we're replacing holds its own play session AND a
            // live stream the server opened for it (`isAutoOpenLiveStream`), and
            // no stop report will ever reference them once `info` is overwritten
            // — this is the only chance to hand them back. On a transcoding item
            // that is the difference between one ffmpeg job and two competing for
            // the server's CPU, which makes the *new* stream stutter.
            self.releaseServerSession(self.info)
            self.info = fresh
            self.mediaToken += 1
            self.startTime = resumeAtSeconds > 1 ? resumeAtSeconds : nil
            self.didSeekToStart = (self.startTime == nil)   // re-arm seek-to-resume
            self.hasValidTime = false
            self.didRetry = false
            self.didReportEnd = false
            self.didApplyServerTrackDefaults = false
            self.requestedAudioTrackId = nil // a fresh media: its track ids are its own
            self.requestedAudioTrackDeadline = nil
            self.lastEngineRateTarget = nil
            self.pendingRememberedSubtitleOrdinal = nil
            self.heldSubtitle = nil
            self.heldSubtitleIsPick = false
            self.subtitleCorrections = 0
            // Only when the server kept the source: another version's ordinals
            // would name different tracks.
            self.trackRestore = (fresh.mediaSourceId == keptSourceId) ? keptTracks : nil
            self.heldSubtitleIsPick = keptSubtitleIsPick && self.trackRestore != nil
            self.mediaLengthMs = 0
            self.recoverFromErrorIfNeeded()                 // drop any stale error alert
            let (url, viaProxy) = self.streamOpenURL(
                for: fresh, tryProxy: self.usingProxy || self.shouldRouteThroughProxy
            )
            self.usingProxy = viaProxy
            guard let media = self.makeMedia(url) else { self.handlePlaybackError(); return }
            self.beginOpenLoading()
            // Re-assert the playback session BEFORE replay: the system deactivated
            // it during sleep, and without this libVLC's aout loops forever on
            // `CannotStartPlaying` (the black-screen-after-wake bug). Already in an
            // async context, so await it directly — and re-check the generation
            // afterwards, since a user episode-nav can land during the hop.
            await PlaybackAudioSession.activate()
            guard !self.isTearingDown, gen == self.navGeneration else { return }
            self.lastPlayStart = Date()
            self.pauseOnOpen = self.pauseIntended
            try? self.player.play(media)
            self.scheduleOpenWatchdog()
            self.reporter?.resetTicking()
            self.startProgressTimer()
            self.refreshTimeUISoon()
        }
        return true
    }

    /// 0 without both counts: nothing proves a picture was shown.
    private static func picturesShown(since start: UInt64?, now: UInt64?) -> UInt64 {
        guard let start, let now, now > start else { return 0 }
        return now - start
    }

    /// Seconds elapsed since the `play()` of the open being judged — what the
    /// watchdog and error logs report. Measured from `lastPlayStart`, which
    /// every open (first play, retry, rebuild, episode) moves; `firstPlayStart`
    /// is set by `startPlayback` only, so a rebuild's watchdog printed the age
    /// of the whole playback — « never became ready after 4522.2s » on
    /// 2026-10-21, for a 15 s watchdog armed 15 s earlier.
    private func elapsedSincePlay() -> String {
        Self.secondsSince(lastPlayStart ?? firstPlayStart)
    }

    private static func secondsSince(_ start: Date) -> String {
        String(format: "%.1fs", Date().timeIntervalSince(start))
    }

    private func onEngineTimeChanged() {
        refreshTimeUI()
        if currentMs > 0 {
            let firstFrame = !hasValidTime
            // A channel's first tick anchors its timeline, or checks that a
            // restart landed where it was asked (else it re-opens: stop here).
            // Not a tick of a stream a swap or the give-up already closed.
            // A tick queued by the media a restart stopped, before the new
            // `play()` (`lastPlayStart` is nil until then), is not the restart's.
            if firstFrame, isLive, liveRestartTargetMs != nil, lastPlayStart == nil { return }
            if firstFrame, isLive, !liveSwapInFlight, errorAlert == nil, !noteLiveFirstTick() { return }
            hasValidTime = true; noteMediaOpened()
            // Given up on: this clock is not the viewer's place (a late open
            // starts at 0), and « where it failed » must survive it.
            if playbackGaveUp { return }
            #if os(iOS)
            if firstFrame, tabletopThumbnail == nil { refreshTabletopThumbnail() }
            #endif
            // A settling seek echoes its target here before any frame is decoded —
            // only hide the spinner once the playhead is actually moving again.
            if !seeks.sampleSettle() { clearLoadingIfOpen() }
            lastKnownPositionMs = currentMs
            // Both only once THIS open has called `play()` (`lastPlayStart`): a
            // rebuild awaits the audio session between `beginOpenLoading()` and
            // its `play()`, and the outgoing media, never stopped, can still
            // tick (and confirm) then — its length would send the resume seek
            // into the media being replaced, the new one opening at 0.
            let ownOpen = mediaConfirmedOpen && lastPlayStart != nil
            if ownOpen, openFirstTickMs == nil { openFirstTickMs = currentMs }
            // A re-open whose `.lengthChanged` never reached the event loop
            // (« Abime » re-opened through the proxy, recette 2026-12-17) may
            // still have its length in SwiftVLC's own reading, which
            // `play(_:)` resets and libVLC refills. Without a length the resume
            // seek never left and the end gate ignored the next stop.
            if mediaLengthMs <= 0, !isLive, ownOpen, let engineLength = player.duration {
                let c = engineLength.components
                let ms = Int32(clamping: Int(c.seconds) * 1000 + Int(c.attoseconds / 1_000_000_000_000_000))
                if ms > 0 {
                    mediaLengthMs = ms
                    logger.notice("length \(ms, privacy: .public) ms read from the engine: no lengthChanged reached this open")
                    #if os(tvOS)
                    refreshChapterMarks()
                    #endif
                }
            }
            givenUpResumeSeconds = PlaybackReporter.givenUpResumeKept(givenUpResumeSeconds, playheadMs: currentMs)
        }
        if let start = startTime, start.isFinite {
            let playedMs = openFirstTickMs.map { currentMs - $0 }
            switch ResumeSeekPolicy.decide(
                resumePending: startSeekPending, isLive: isLive, lengthMs: lengthMs,
                playedMs: playedMs, inSyncPlayGroup: syncPlay.isInGroup
            ) {
            case .wait:
                break
            case .send:
                didSeekToStart = true
                // `Int32(start * 1000)` traps on overflow if a corrupt resume tick
                // yields a huge position — clamp the conversion, then cap to just
                // before the end so a stale tick past EOF doesn't seek into nothing.
                let targetMs = min(Int32(clamping: Int(start * 1000)), max(0, lengthMs - 5000))
                if targetMs > 0 { seeks.engineSeek(targetMs) }
            case .giveUp:
                // No length after seconds of real playback: the seek would
                // never leave, and it held the spinner and refused every
                // viewer seek for ever. The reports keep the resume point.
                didSeekToStart = true
                givenUpResumeSeconds = max(givenUpResumeSeconds ?? 0, start)
                let engineLength = player.duration.map { "\($0.components.seconds) s" } ?? "nil"
                logger.error("""
                    resume seek given up for \(self.itemId, privacy: .public): no length after \
                    \(playedMs ?? 0, privacy: .public) ms of playback, resume \(start, privacy: .public) s \
                    held for the reports (engine duration=\(engineLength, privacy: .public) \
                    seekable=\(self.player.isSeekable, privacy: .public))
                    """)
                if !seeks.isSettling { clearLoadingIfOpen() }
            }
        }
        // A re-opened media (rebuild, retry) plays on open; the viewer had
        // paused, or did during the resume seek. Once that seek has LANDED
        // (`ResumeSeekPolicy.pauseWaits`), never before it is sent: paused, the
        // engine sends no more time updates, and the seek would never leave.
        // A channel's restart pauses on its first REAL tick (libVLC reads 0
        // before it): paused earlier, it never ticks and never lands.
        if pauseOnOpen, !startSeekPending, !pauseWaitsForResume, !(isLive && liveRestartTargetMs != nil) {
            pauseOnOpen = false
            stampLivePause()
            player.pause()
        }
    }

    /// Repaints the scrub bar + time labels from the player's current position.
    /// Driven by `onEngineTimeChanged` while playing, AND called explicitly
    /// after every programmatic seek — VLC doesn't emit time updates while
    /// paused, so without this a seek-while-paused wouldn't move the bar.
    private func refreshTimeUI() {
        // While the user is sliding, the live preview owns the bar + labels.
        if isScrubbing { return }
        // A pending target (coalesced skip, chapter jump, or scrub release) is
        // held until VLC's position actually reaches it — otherwise the periodic
        // tick paints the stale pre-seek position for a beat and the bar
        // visibly snaps back. Applies to BOTH platforms.
        paintPosition(seeks.displayPosition(), lengthMs: lengthMs)
    }

    /// Sole writer of the two time labels — records what it painted so
    /// `paintPosition`'s skip-if-unchanged gate can trust `lastPaintedPosition`
    /// as a mirror of the screen. Scrub previews paint a *target* position
    /// through here too, which is exactly the value the labels then show.
    private func writeTimeLabels(position ms: Int32, lengthMs: Int32) {
        // A channel has no film clock: its badge says where the viewer is.
        if isLive {
            paintLiveState(position: ms, preview: isScrubbing)
            return
        }
        timeLabel.text = PlayerTimeFormat.ms(ms)
        durationLabel.text = "-" + PlayerTimeFormat.ms(max(0, lengthMs - ms))
        lastPaintedPosition = (ms / 1000, lengthMs)
        // The scrub control's spoken value rides the SOLE label writer, so it
        // cannot drift from what is on screen — and it is WORDS, never the clock
        // string the labels show: VoiceOver reads `12:04` as a time of day.
        // tvOS used to assign `timeLabel.text` here-abouts (inside
        // `updateScrubBar`) and had exactly that defect.
        let spokenPosition = hudA11y.position(
            elapsed: PlayerTimeFormat.spoken(ms, using: spokenTime),
            total: lengthMs > 0 ? PlayerTimeFormat.spoken(lengthMs, using: spokenTime) : nil
        )
        #if os(iOS)
        slider.accessibilityValue = spokenPosition
        #else
        tvScrub.accessibilityValue = spokenPosition
        #endif
        markCurrentChapter(positionMs: ms)
    }

    /// Gives the chip of the chapter playing now the `.selected` trait, so
    /// VoiceOver says which chapter is current while the user moves along the
    /// strip. Rides the sole position writer, like the scrub control's value;
    /// touches two chips at most, and only when the chapter changes.
    private func markCurrentChapter(positionMs: Int32) {
        let index = PlayerChapterSelection.currentIndex(
            startTicks: chapterStartTicks, positionTicks: Int(positionMs) * 10_000
        )
        guard index != selectedChapterIndex else { return }
        let chips = chapterStack.arrangedSubviews
        if let old = selectedChapterIndex, chips.indices.contains(old) {
            chips[old].accessibilityTraits.remove(.selected)
        }
        if let index, chips.indices.contains(index) {
            chips[index].accessibilityTraits.insert(.selected)
        }
        selectedChapterIndex = index
    }

    /// Writes one position to the time labels and the platform scrub control.
    ///
    /// Two gates, both invisible to the user and both load-bearing for frame
    /// time — libVLC ticks ~4×/s for the whole film, and every write here
    /// invalidates two `UILabel` intrinsic content sizes (layout pass + CoreText
    /// re-render) plus, on tvOS, relays the scrub bar's three frames:
    ///
    /// 1. **HUD hidden.** `controlsContainer` is faded with `alpha`, never
    ///    `isHidden`, so it stays in the layout path and none of this work is
    ///    skipped by the compositor in the ordinary viewing state (the HUD
    ///    auto-hides after 4 s). `showControls()` repaints on the way back in.
    /// 2. **Same whole second.** `PlayerTimeFormat.ms` truncates to seconds, so
    ///    three of every four ticks produced byte-identical strings. `lengthMs`
    ///    is part of the key so the paint that reveals a newly-known duration
    ///    is never swallowed.
    private func paintPosition(_ ms: Int32, lengthMs: Int32) {
        guard controlsVisible else { return }
        // A channel: the bar over its window and the badge, whose offset
        // grows during a pause while the position does not move — so not
        // behind the same-second gate below.
        if isLive {
            paintLiveState(position: ms)
            return
        }
        if let last = lastPaintedPosition, last.seconds == ms / 1000, last.lengthMs == lengthMs { return }
        writeTimeLabels(position: ms, lengthMs: lengthMs)
        guard lengthMs > 0 else { return }
        #if os(iOS)
        slider.value = Float(ms) / Float(lengthMs)
        #else
        updateScrubBar(progress: Float(ms) / Float(lengthMs))
        #endif
    }

    /// Follow-up repaints pending from the last `refreshTimeUISoon()`. Held so
    /// a rapid scrub burst coalesces instead of stacking dozens of closures
    /// (each call cancels the previous follow-ups before scheduling fresh ones).
    private var pendingTimeRefreshes: [DispatchWorkItem] = []

    /// The span the scrub bar maps onto: a film's length; a channel's
    /// timeshift window, tune-in → live edge (0 before its first tick).
    private var scrubSpanMs: Int32 {
        isLive ? (liveTimeline?.edgeMs(at: Date()) ?? 0) : lengthMs
    }

    /// The position a bar fill names: a share of a film's length; on a
    /// channel, inside its window — the last 30 min at most (`LiveTimeline`).
    private func scrubTargetMs(progress: Float) -> Int32 {
        if isLive, let timeline = liveTimeline { return timeline.positionMs(atProgress: progress, at: Date()) }
        return Int32(Float(scrubSpanMs) * progress)
    }

    /// Whether a seek entry may act: always on a film, on a channel once its
    /// window exists.
    private var seeksAllowed: Bool {
        !isLive || (liveTimeline != nil && !liveReleasedWhilePaused && errorAlert == nil)
    }

    /// The gate of EVERY seek the viewer asks for (±10 s buttons, double tap,
    /// arrow keys, VoiceOver adjust, the scrub bars, chapters; an inbound
    /// remote Seek checks the opening half only, its channel test is its own)
    /// — also `SeekMachine.acceptsUserSeek`: `seeksAllowed`, and
    /// none while the opening screen is up or the resume seek is still to be
    /// sent (`OpeningLoaderPolicy.acceptsUserSeek`). The app's own seeks
    /// (resume, re-anchors, SyncPlay echo, auto-skip) do not pass here.
    private var userSeeksAllowed: Bool {
        seeksAllowed && OpeningLoaderPolicy.acceptsUserSeek(
            screenUp: openingLoader.isOnScreen, startSeekPending: startSeekPending
        )
    }

    /// A channel's half of the position painter: the bar over its window,
    /// the badge — « EN DIRECT » in the accent at the live edge, else the
    /// offset behind it (« −1:24 ») — « Direct » shown only behind, and the
    /// spoken value of both. `preview` (a drag in progress): where the
    /// release would land, the bar left to the finger.
    private func paintLiveState(position ms: Int32, preview: Bool = false) {
        let now = Date()
        let atEdge: Bool
        let offset: Int32
        let progress: Float
        if let timeline = liveTimeline {
            // The preview says where the release lands: within the snap, the edge.
            atEdge = preview ? ms >= timeline.maxTargetMs(at: now) - LiveTimeline.edgeSnapSlackMs
                : timeline.isAtLiveEdge(position: ms, at: now)
            offset = atEdge ? 0 : timeline.offsetMs(position: ms, at: now)
            progress = timeline.progress(position: ms, at: now)
        } else {
            // Opening: the session starts at the edge.
            atEdge = true
            offset = 0
            progress = 1
        }
        let text = atEdge ? loc.localized("player.live.badge") : LivePlaybackPolicy.offsetText(offset)
        // Released during a pause: nothing is live on screen (the engine is
        // stopped, the next play re-opens) — no badge until it does.
        if liveBadge.isHidden != liveReleasedWhilePaused { liveBadge.isHidden = liveReleasedWhilePaused }
        let badgeColor: UIColor = atEdge ? Self.accentColor() : .white
        if liveBadge.textColor != badgeColor { liveBadge.textColor = badgeColor }
        if liveBadge.text != text {
            liveBadge.text = text
            let spoken = atEdge ? hudA11y.liveBadge
                : hudA11y.behindLive(PlayerTimeFormat.spoken(offset, using: spokenTime))
            liveBadge.accessibilityLabel = spoken
            #if os(iOS)
            slider.accessibilityValue = spoken
            #else
            tvScrub.accessibilityValue = spoken
            #endif
        }
        guard !preview else { return }
        if liveReturnButton.isHidden != atEdge {
            #if os(tvOS)
            // Focus on « Direct » as it goes: back to the bar.
            let losesFocus = atEdge && liveReturnButton.isFocused
            #endif
            liveReturnButton.isHidden = atEdge
            #if os(tvOS)
            if losesFocus { setNeedsFocusUpdate() }
            #endif
        }
        // The bar moves by whole thousandths (a 1-hour window: 3.6 s).
        guard !isScrubbing, abs(progress - lastLiveBarProgress) >= 0.001 || progress == 1 && lastLiveBarProgress != 1 else { return }
        lastLiveBarProgress = progress
        #if os(iOS)
        slider.value = progress
        #else
        updateScrubBar(progress: progress)
        #endif
    }
    private var lastLiveBarProgress: Float = -1

    /// Refreshes now and again shortly after — VLC applies a seek asynchronously,
    /// so `player.currentTime` may not reflect the new position for a beat.
    private func refreshTimeUISoon() {
        refreshTimeUI()
        pendingTimeRefreshes.forEach { $0.cancel() }
        pendingTimeRefreshes = [0.15, 0.4].map { delay in
            let work = DispatchWorkItem { [weak self] in self?.refreshTimeUI() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

}

/// Keeps the app running long enough for one live stop to leave (a release's
/// delayed stop, or the at-once stop of the tvOS background release). Ends
/// when the stop has gone out, or when the system's allowance runs out;
/// `end()` is idempotent. `DiagnosticsUploader`'s assertion, same shape.
@MainActor
private final class LiveStopAssertion {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    init() {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "live-stop") { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
