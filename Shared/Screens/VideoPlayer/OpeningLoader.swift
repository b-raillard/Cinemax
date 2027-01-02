import UIKit
import SwiftUI
import CinemaxKit
import JellyfinAPI

// MARK: - What the opening screen shows (pure)

/// The programme a channel airs, as the opening screen shows it.
struct LiveOpeningProgramme: Equatable, Sendable {
    let id: String?
    let title: String
    let start: Date?
    let end: Date?
    let imageTag: String?
}

/// What the screen is opening: a Live TV channel or a film / an episode.
enum OpeningKind: Equatable, Sendable {
    case channel
    case media
}

/// A film or an episode, as its opening screen prints it — read from the
/// item the negotiation already fetched (`PlaybackInfo.item`), never a
/// request of its own.
struct OpeningMedia: Equatable, Sendable {
    let title: String
    let seriesName: String?
    /// « S02:E05 » (`BaseItemDto.seasonEpisodeCode`, the rails' own form).
    let seasonEpisode: String?
    let year: Int?
    let runtimeMinutes: Int?
    /// Minutes left from the resume point; nil for an open from the start.
    let resumeMinutesLeft: Int?
}

/// What an open is heading to, read from what the player ALREADY holds — a
/// channel from its channel list (else the « TV » store's), a film or an
/// episode from the negotiated item — never a request on the open's path.
/// Two builders: `content(channelId:…)` and `mediaContent(item:…)`.
struct OpeningContent: Equatable, Sendable {
    var kind: OpeningKind = .channel
    /// The channel's or the item's id.
    let id: String
    /// A's title: « 4 · Canal Ciné » (`LiveChannelNavigation.title`, the
    /// zap's own title while the list does not know the channel), or the
    /// film / episode title.
    let title: String
    /// The channel's name alone — its initials when it has no logo.
    let name: String
    let logoTag: String?
    let programme: LiveOpeningProgramme?
    var media: OpeningMedia?
    /// A film's / an episode's backdrop (the fiche's own URL).
    var mediaImage: OpeningLoaderPolicy.ImageKey?
}

/// The hold over a CONFIRMED open (a length, a moving clock — up to 1.0 s
/// before the first frame on the bench): the screen stays until libVLC has
/// displayed a picture NEWER than its counter at the moment the open settled
/// — the confirm, or for a resume the start seek's settle (frames of the
/// media's beginning, counted before, never pass for the resume position).
/// Bounds: `resumeFallback` while a resume seek has not settled, then
/// `pictureFallback` from the settle (an audio-only item); a user pause lets
/// go at once. The presenter samples it every 50 ms and logs the reason.
struct OpeningPictureHold: Equatable, Sendable {
    enum Release: Equatable, Sendable { case picture, paused, seekNeverSettled, noPicture }
    let confirmedAt: Date
    let resuming: Bool
    private(set) var settledAt: Date?
    private(set) var baseline: UInt64?

    init(confirmedAt: Date, resuming: Bool, counterNow: UInt64) {
        self.confirmedAt = confirmedAt
        self.resuming = resuming
        if !resuming {
            settledAt = confirmedAt
            baseline = counterNow
        }
    }

    /// `settled`: the resume seek has settled (ignored from the start);
    /// `counter`: libVLC's displayed pictures now. Nil = keep holding.
    mutating func sample(settled: Bool, counter: UInt64, paused: Bool, now: Date) -> Release? {
        if paused { return .paused }
        if settledAt == nil {
            guard settled else {
                return now.timeIntervalSince(confirmedAt) >= OpeningLoaderPolicy.resumeFallback ? .seekNeverSettled : nil
            }
            settledAt = now
            baseline = counter
        }
        if let baseline, counter > baseline { return .picture }
        if let settledAt, now.timeIntervalSince(settledAt) >= OpeningLoaderPolicy.pictureFallback { return .noPicture }
        return nil
    }
}

/// The open the screen announces: its kind, its id, the title it was opened
/// with (used while the list or the item says nothing better).
struct OpeningRequest: Equatable, Sendable {
    let kind: OpeningKind
    let id: String
    let fallbackName: String
}

/// The viewer's wait for one open: what « Connexion lente… » is measured
/// against.
struct OpeningWait: Equatable, Sendable {
    let id: String
    let since: Date
}

/// The decisions of the opening screen (owner, 11/12) — a channel's, a
/// film's, an episode's: B (the programme's image, the backdrop) once its
/// image has landed, else A (the card); an image of an overtaken open is
/// dropped; « Connexion lente… » past `slowAfter`. Pure — `VLCStreamPresenter` applies it, locked by
/// `OpeningLoaderTests`.
enum OpeningLoaderPolicy {
    /// What an image request is for: the open it dresses (`ownerId`, the
    /// channel or the item), the image's own item (the programme, or the
    /// backdrop's item — a series for an episode), its tag, and whether it
    /// is a backdrop (a programme's is its Primary).
    struct ImageKey: Hashable, Sendable {
        let ownerId: String
        let imageItemId: String
        let tag: String
        var isBackdrop = false
    }

    enum Variant: Equatable, Sendable {
        /// A: the channel's logo (or initials), its name, the programme line.
        case channelCard
        /// B: the programme's image full screen, its title and times.
        case programmePoster
    }

    /// « Connexion lente… » from 15 s of waiting for one open (measured on
    /// channels; films open in 0.0–0.7 s on the bench): above every
    /// normal open measured (≤ 6.9 s from the tap on the 2 s-GOP bench
    /// channels, 12.0–14.2 s on a 5 s-GOP channel, `docs/rules/live-tv.md`),
    /// and 10 s before the live open watchdog's first, silent re-negotiation
    /// (`LivePlaybackPolicy.liveFirstOpenTimeout`, 25 s) — « La chaîne ne
    /// répond plus » comes only after a second one.
    static let slowAfter: TimeInterval = 15

    /// The screen is up exactly while an open that ANNOUNCED it is pending
    /// (`currentOpening` — a channel's, a film's): the spinner on, no media
    /// confirmed, no alert. An open that announces none (a timeshift restart,
    /// a rebuild, a seek, a Watch Together open) keeps the bare spinner.
    static func isWaiting(loading: Bool, mediaConfirmedOpen: Bool, openingId: String?, alertShowing: Bool) -> Bool {
        loading && !mediaConfirmedOpen && openingId != nil && !alertShowing
    }

    /// The other thing the screen shows (owner, 21/12): a channel whose
    /// stream was RELEASED while the viewer had it paused — the engine is
    /// stopped, the picture gone — says « En pause » until the play press. A
    /// plain pause keeps its frozen picture; a release while the channel was
    /// playing (tvOS Home) re-opens by itself on the way back, and says
    /// nothing. An alert wins over it.
    static func showsLivePause(isLive: Bool, released: Bool, pauseIntended: Bool, alertShowing: Bool) -> Bool {
        isLive && released && pauseIntended && !alertShowing
    }

    /// A confirm (a length, a moving clock) counts only once THIS open has
    /// called `play()`: during a live swap or an episode change the media
    /// being replaced still ticks, and its tick confirmed the new open —
    /// the screen faded before the new episode had opened.
    static func acceptsConfirm(liveSwapInFlight: Bool, mediaSwapAwaitingPlay: Bool) -> Bool {
        !liveSwapInFlight && !mediaSwapAwaitingPlay
    }

    /// No user seek, iOS or tvOS (every entry goes through the presenter's
    /// `userSeeksAllowed`), while the screen is up, nor while the resume's
    /// start seek is still to be sent (a pause during the open lets the screen
    /// go before it): built from ~0, it overrode the resume position.
    /// Select, play / pause and Menu untouched.
    static func acceptsUserSeek(screenUp: Bool, startSeekPending: Bool) -> Bool {
        !screenUp && !startSeekPending
    }

    /// How long the screen may stay over a confirmed open with no picture
    /// yet — an audio-only channel never gets one.
    static let pictureFallback: TimeInterval = 1.5

    /// A FIRST open with the screen (a channel's, a film's — not a Watch
    /// Together open) starts with the overlay HUD hidden, so the screen is
    /// what the viewer sees (any tap / press reveals it as ever);
    /// under VoiceOver the HUD starts up, as it never auto-hides there; in
    /// table mode the deck sits beside the picture's zone and covers nothing,
    /// so it shows for its 4 s as before.
    static func startsWithHUDHidden(withScreen: Bool, voiceOverRunning: Bool, tableMode: Bool) -> Bool {
        withScreen && !voiceOverRunning && !tableMode
    }

    /// tvOS names the channel in a pill when a hidden-HUD open shows its
    /// picture; a FIRST open whose screen already named it skips the pill.
    static func postsChannelPill(hudHidden: Bool, firstOpenScreenNamedIt: Bool) -> Bool {
        hudHidden && !firstOpenScreenNamedIt
    }

    /// The spinner hides exactly while the screen's words are drawn: yielded
    /// to the HUD, or gone, the spinner is the activity sign. Derived, never
    /// latched.
    static func coversSpinner(drawn: Bool, yieldsToHUD: Bool) -> Bool {
        drawn && !yieldsToHUD
    }

    /// « Ouverture de … » once per wait: the watchdog's silent re-negotiation
    /// of the channel already waited for says nothing again.
    static func announcesOpening(of channelId: String, waiting: OpeningWait?) -> Bool {
        waiting?.id != channelId
    }

    /// B's image is asked for while the open is pending and no alert is up,
    /// once per key — never when it is already shown or in flight; a failed
    /// fetch leaves neither, so the next render (« Réessayer », the watchdog's
    /// re-open) asks again.
    static func requestsImage(_ key: ImageKey?, shown: ImageKey?, inFlight: ImageKey?,
                              openPending: Bool, alertShowing: Bool) -> Bool {
        guard let key, openPending, !alertShowing else { return false }
        return key != shown && key != inFlight
    }

    /// A RESUME holds the screen longer: the start seek is sent on the first
    /// time update with a known length and settles only once the playhead
    /// moves again (`SeekMachine`), seconds on a transcode.
    static let resumeFallback: TimeInterval = 10

    /// The two opens that announce a film's / an episode's screen. Every
    /// other open (a seek, a stall or wake rebuild, a PiP restore, a timeshift
    /// restart) announces nothing and keeps the spinner; a retry while the
    /// open is pending keeps the screen it already has.
    enum OpeningTrigger: Sendable {
        /// The first open: fiche, card menu, inbound « Lire sur… ».
        case firstOpen
        /// Previous / next, Next Up autoplay.
        case episodeChange
    }

    /// Never inside a Watch Together group: its waiting overlay owns the open.
    static func showsMediaScreen(_ trigger: OpeningTrigger, inSyncPlayGroup: Bool) -> Bool {
        !inSyncPlayGroup
    }

    /// A film never says « la chaîne arrive ».
    static func slowMessageKey(_ kind: OpeningKind) -> String {
        kind == .channel ? "player.live.loader.slow" : "player.loader.slow.media"
    }

    /// A film's or an episode's content, from the negotiated item: its title,
    /// its series and « S02:E05 », its year, its runtime and what is left
    /// from the resume point, and its backdrop — the fiche's own resolution
    /// (`backdropItemID`: an episode's parent, then its series), so the URL
    /// is the fiche's and comes from Nuke's disk cache.
    static func mediaContent(itemId: String, item: BaseItemDto?, fallbackTitle: String,
                             startSeconds: Double?) -> OpeningContent {
        guard let item else {
            return OpeningContent(kind: .media, id: itemId, title: fallbackTitle, name: fallbackTitle, logoTag: nil,
                                  programme: nil,
                                  media: OpeningMedia(title: fallbackTitle, seriesName: nil, seasonEpisode: nil,
                                                      year: nil, runtimeMinutes: nil, resumeMinutesLeft: nil),
                                  mediaImage: nil)
        }
        let title = item.name.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        let runtimeSeconds = item.runTimeTicks.map { Double($0) / 10_000_000 }
        // Whole minutes left, as the fiche and Accueil count them
        // (`jellyfinMinutes` of the ticks left — recette 16/12: rounded up
        // here, « Relais » at 5:00 read « 6 min » against the fiche's « 5 »);
        // never below 1.
        let resumeLeft: Int? = {
            guard let start = startSeconds, start > 0, let ticks = item.runTimeTicks, let runtimeSeconds,
                  runtimeSeconds > start else { return nil }
            return max(1, (ticks - Int((start * 10_000_000).rounded())).jellyfinMinutes)
        }()
        // A resume at or past the end: no time line rather than a wrong one.
        let resumesPastEnd = (startSeconds ?? 0) > 0 && resumeLeft == nil
        let isEpisode = item.type == .episode
        let image: ImageKey? = {
            guard item.hasBackdropImage, let imageItem = item.backdropItemID else { return nil }
            return ImageKey(ownerId: itemId, imageItemId: imageItem, tag: item.backdropImageTagValue ?? "", isBackdrop: true)
        }()
        let media = OpeningMedia(
            title: title,
            seriesName: isEpisode ? item.seriesName : nil,
            seasonEpisode: isEpisode ? item.seasonEpisodeCode : nil,
            year: isEpisode ? nil : item.productionYear,
            runtimeMinutes: resumesPastEnd ? nil : runtimeSeconds.map { Int(($0 / 60).rounded()) },
            resumeMinutesLeft: resumeLeft)
        return OpeningContent(kind: .media, id: itemId, title: title, name: title, logoTag: nil, programme: nil,
                              media: media, mediaImage: image)
    }

    static func content(channelId: String, fallbackTitle: String, channel: LiveChannel?, now: Date) -> OpeningContent {
        guard let channel, channel.id == channelId, !channel.name.isEmpty else {
            // « 4 · Canal Ciné » → « Canal Ciné » for the initials.
            let name = fallbackTitle.components(separatedBy: " · ").last ?? fallbackTitle
            return OpeningContent(id: channelId, title: fallbackTitle, name: name,
                                      logoTag: channel?.id == channelId ? channel?.logoTag : nil, programme: nil)
        }
        // A list up to 60 s stale may still carry an ended programme: never
        // shown past its end, as everywhere in the player.
        let programme = LivePlaybackPolicy.programmeTitle(channel.programTitle, end: channel.programEnd, now: now)
            .map { LiveOpeningProgramme(id: channel.programId, title: $0, start: channel.programStart,
                                        end: channel.programEnd, imageTag: channel.programImageTag) }
        return OpeningContent(id: channelId, title: LiveChannelNavigation.title(for: channel),
                                  name: channel.name, logoTag: channel.logoTag, programme: programme)
    }

    /// The programme image this content may show; nil without one (A only).
    static func imageKey(_ content: OpeningContent?) -> ImageKey? {
        if content?.kind == .media { return content?.mediaImage }
        guard let content, let programme = content.programme,
              let id = programme.id, !id.isEmpty,
              let tag = programme.imageTag, !tag.isEmpty else { return nil }
        return ImageKey(ownerId: content.id, imageItemId: id, tag: tag)
    }

    /// B only once THIS content's own image is on screen; A otherwise — at
    /// once, and for good when there is no image.
    static func variant(content: OpeningContent?, shownImage: ImageKey?) -> Variant {
        guard let key = imageKey(content), key == shownImage else { return .channelCard }
        return .programmePoster
    }

    /// An image that landed is shown only if it is still the one the open on
    /// screen asked for, and that open has not shown its picture yet. Every
    /// image of an overtaken zap (a 5-press burst) is dropped here — never
    /// trusted to a cancellation (Nuke's `data(for:)` honouring it is not
    /// verified).
    static func acceptsImage(_ landed: ImageKey, current: OpeningContent?, openPending: Bool) -> Bool {
        openPending && imageKey(current) == landed
    }

    static func isSlow(waitingSince: Date?, now: Date, alertShowing: Bool) -> Bool {
        guard !alertShowing, let waitingSince else { return false }
        return now.timeIntervalSince(waitingSince) >= slowAfter
    }

    /// How long until the wait becomes slow; nil when it already is (or no wait).
    static func slowCheckDelay(waitingSince: Date?, now: Date) -> TimeInterval? {
        guard let waitingSince else { return nil }
        let left = slowAfter - now.timeIntervalSince(waitingSince)
        return left > 0 ? left : nil
    }

    /// The wait clock: kept while the viewer waits for the SAME channel —
    /// the watchdog's silent re-negotiation included, so the message does
    /// not blink at 25 s —, restarted for another channel, dropped once the
    /// wait is over (picture, alert, release).
    static func waitStart(previous: OpeningWait?, waiting: Bool, openingId: String?, now: Date) -> OpeningWait? {
        guard waiting, let openingId else { return nil }
        if let previous, previous.id == openingId { return previous }
        return OpeningWait(id: openingId, since: now)
    }

    /// Whole minutes left, rounded up (« 1 min » until the end); nil once ended.
    static func remainingMinutes(until end: Date?, now: Date) -> Int? {
        guard let end, end > now else { return nil }
        return Int((end.timeIntervalSince(now) / 60).rounded(.up))
    }

    /// « 20:15 – 21:50 », nil without both bounds.
    static func slot(_ programme: LiveOpeningProgramme, time: (Date) -> String) -> String? {
        guard let start = programme.start, let end = programme.end else { return nil }
        return "\(time(start)) – \(time(end))"
    }

    /// « 20:15 – 21:50 · 52 min restantes » (B's line).
    static func timesLine(_ programme: LiveOpeningProgramme, now: Date, time: (Date) -> String,
                          remaining: (Int) -> String) -> String? {
        guard let slot = slot(programme, time: time) else { return nil }
        guard let minutes = remainingMinutes(until: programme.end, now: now) else { return slot }
        return "\(slot) · \(remaining(minutes))"
    }
}

/// What the resume's start seek does on a time tick: go out, keep waiting,
/// or be GIVEN UP. It goes out on the first tick with a known length (the
/// near-end clamp needs it). While it waits, `startSeekPending` refuses every
/// viewer seek (`OpeningLoaderPolicy.acceptsUserSeek`) and holds the spinner.
/// A re-open that never reports a length (« Abime », re-opened through the
/// loopback proxy, recette 2026-12-17) waited for ever: the film played from
/// 0 under a spinner and only ✕ got the viewer out. So once THIS open has
/// really played `giveUpAfterPlayedMs` with no length, the seek is given up,
/// for good on that open — a late length must not land it under a seek the
/// viewer has made since. A normal open has its length before its first tick,
/// so the guard still covers a resume about to be sent (5:00 → 1:05, iPad
/// arrow keys, recette 2026-12-16). Never a channel (no resume), never in a
/// Watch Together group: a `Ready` sent from a clock near 0 rebuilt the
/// group's clock around it (`SyncPlayReadyPolicy`).
enum ResumeSeekPolicy {
    enum Decision: Equatable, Sendable {
        case wait
        case send
        case giveUp
    }

    /// Playback of this open, measured on the engine clock from its first
    /// tick, after which a resume still waiting for a length is given up.
    /// Under `OpeningLoaderPolicy.resumeFallback` (10 s), the screen's own
    /// bound.
    static let giveUpAfterPlayedMs: Int32 = 5000

    /// - Parameters:
    ///   - resumePending: `startSeekPending` (a resume asked, not sent yet).
    ///   - playedMs: engine clock now minus its first tick on this open, nil
    ///     before that tick — taken only once the open is CONFIRMED
    ///     (`mediaConfirmedOpen`), so nil also covers a media not open yet.
    static func decide(
        resumePending: Bool,
        isLive: Bool,
        lengthMs: Int32,
        playedMs: Int32?,
        inSyncPlayGroup: Bool
    ) -> Decision {
        guard resumePending, !isLive else { return .wait }
        if lengthMs > 0 { return .send }
        guard !inSyncPlayGroup, let playedMs,
              playedMs >= giveUpAfterPlayedMs else { return .wait }
        return .giveUp
    }

    /// Whether a pause asked now is applied only once the resume seek has
    /// landed. Paused within ~0.1 s of that seek, a media that has just opened
    /// keeps its clock at 0 and its first picture until it plays again: the
    /// reports wrote 0 over the resume point, lost if the viewer closed there
    /// (recette 2027-01-01). A seek in an already playing film lands in pause.
    /// In a Watch Together group too: the `Pause` a paused group sends to who
    /// joins it comes while the film opens. Obeyed at once, the clock stopped,
    /// the seek never left and no `Ready` was ever sent — the whole group held
    /// (2027-01-01). The landed seek sends it (`reportSeekSettled`), then the
    /// pause applies. Nor before the first real tick (`hasTicked`), start seek
    /// or not: paused earlier, the film never confirms its open, and a group
    /// paused at 0:00 was held the same way. A channel has its own wait
    /// (`enginePause`).
    static func pauseWaits(hasTicked: Bool, resumePending: Bool, isSettlingOwnSeek: Bool, isLive: Bool) -> Bool {
        !isLive && (!hasTicked || resumePending || isSettlingOwnSeek)
    }
}

/// The numbers the opening screen's text contrast rests on — checked on a
/// WHITE programme image for every accent (`OpeningLoaderContrastTests`).
enum OpeningLoaderStyle {
    /// B's layer over the image: the HEROES' dark-mode treatment
    /// (`CinemaGradient.heroOverlay`: `surface` at 0.4 at the top to `surface`
    /// at 1.0 at the bottom, linear, full frame — no edge anywhere), so the
    /// screen reads as the heroes' family. Not strengthened: with the words
    /// kept below `wordsTopFraction` and the status line below
    /// `statusTopFraction` (layout guarantees), every line passes on white.
    static let layerTopAlpha: Double = CinemaGradient.heroOverlayTopOpacity
    static let layerBottomAlpha: Double = CinemaGradient.heroOverlayBottomOpacity
    static let wordsTopFraction: Double = 0.4
    static let statusTopFraction: Double = 0.55

    /// The layer's opacity at a fraction of the screen's height (0 = top).
    static func layerAlpha(atFraction fraction: Double) -> Double {
        layerTopAlpha + (layerBottomAlpha - layerTopAlpha) * min(max(fraction, 0), 1)
    }
    /// B's eyebrow sits in a dark pill (the HUD's « EN DIRECT » precedent):
    /// every accent then reads as on the app's dark surfaces.
    static let eyebrowPillAlpha: Double = 0.8
    /// A: the accent wash behind the card, at its centre.
    static let cardWashAlpha: Double = 0.30
    static let secondaryTextAlpha: Double = 0.82
    static let statusTextAlpha: Double = 0.72
    /// The slow line beside the spinner while the HUD covers the words.
    static let yieldedStatusPillAlpha: Double = 0.8
}

// MARK: - The view

/// The loader's words, localized by the presenter.
struct OpeningLoaderTexts {
    /// B's eyebrow, « EN DIRECT · 4 · Canal Ciné », « Andor · S02:E05 »,
    /// a film's year; nil hides its pill.
    let eyebrow: String?
    /// B's title: the programme's, the film's or the episode's.
    let posterTitle: String?
    /// A's programme line, « Le Grand Voyage · 20:15 – 21:50 ».
    let programmeLine: String?
    /// B's times, « 20:15 – 21:50 · 52 min restantes ».
    let timesLine: String?
    /// The status under the line, « Ouverture… ».
    let opening: String
    /// « Connexion lente, la chaîne arrive… ».
    let slow: String
    /// VoiceOver: today's « Ouverture de 4 · Canal Ciné… ».
    let accessibilityLabel: String
    /// « En pause » instead of an open (`showsLivePause`): `posterTitle` is
    /// both variants' title, `opening` the line below it, and nothing sweeps
    /// — nothing is loading.
    var isPaused = false
}

/// The opening screen (`VLCStreamPresenter`: a channel's, a film's, an
/// episode's open; every other open keeps the spinner). UIKit, sitting above the video and below the HUD,
/// constrained to `videoArea` (table mode follows). Inert: no touch, no focus
/// — the tvOS up / down zap and Menu reach the presenter through it.
///
/// A « Carte de chaîne » shows at once; B « Affiche du programme » crossfades
/// in when the programme's image lands before the picture. No percentage:
/// libVLC says nothing between `play()` and the first picture (measured,
/// 11/12), so the line is an honest indeterminate sweep — still under
/// Reduce Motion, where the poster does not zoom either.
@MainActor
final class OpeningLoaderView: UIView {
    private enum Phase { case hidden, shown, fading }
    private var phase: Phase = .hidden
    /// Drawn (shown or fading out).
    var isOnScreen: Bool { phase != .hidden }
    /// The fade-out finished (the spinner may come back).
    var onHidden: (() -> Void)?

    private(set) var shownPosterKey: OpeningLoaderPolicy.ImageKey?
    private var content: OpeningContent?
    private var isSlow = false
    private var texts: OpeningLoaderTexts?
    /// The overlay HUD is up: the words step aside (it names the channel and
    /// the programme in its own title), the ground and the edge line stay.
    private var yieldsToHUD = false

    private let accent: UIColor
    /// The tokens, resolved dark: the player is a fixed dark surface.
    private static func dark(_ color: Color) -> UIColor {
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
    }
    private static let warning = dark(CinemaColor.warning)
    private static let surface = dark(CinemaColor.surface)
    /// The logo tile's token.
    private static let plateFill = dark(CinemaColor.surfaceContainerHigh)
    private static let onSurface = dark(CinemaColor.onSurface)

    // A — the channel card (`cardHolder` carries the variant's crossfade,
    // `cardStack` the yield to the HUD).
    private let cardLayer = CAGradientLayer()
    private let cardHolder = UIView()
    private let cardStack = UIStackView()
    private let plate = UIView()
    private let plateLogo = UIImageView()
    private let plateInitials = UILabel()
    private let cardTitle = UILabel()
    private let cardProgramme = UILabel()
    private let cardLine: OpeningProgressLine
    private let cardStatus = UILabel()

    // B — the programme poster.
    private let poster = UIView()
    private let posterImage = UIImageView()
    private let posterShade = OpeningShadeView()
    private let eyebrowPill = UIView()
    private let chip = UIView()
    private let chipLogo = UIImageView()
    private let chipInitials = UILabel()
    private let eyebrow = UILabel()
    private let posterTitle = UILabel()
    private let posterTimes = UILabel()
    private let posterStatus = UILabel()
    private let posterBlock = UIStackView()
    private let wordsFloor = UILayoutGuide()
    private let statusFloor = UILayoutGuide()
    /// The line along the bottom edge: B's, and A's while the HUD covers the card.
    private let edgeLine: OpeningProgressLine
    /// « Connexion lente… » where the old label sat, under the spinner,
    /// while the HUD covers the words. The presenter hosts it ABOVE the HUD
    /// (`hostYieldedStatus`): under the HUD's 45 % dim it lost its contrast.
    let yieldedStatusPill = UIView()
    private let yieldedStatus = UILabel()

    #if os(tvOS)
    private static let plateSide: CGFloat = 220
    private static let chipSide: CGFloat = 104
    private static let cardLineWidth: CGFloat = 440
    private static let lineHeight: CGFloat = 6
    private static let blockInset: CGFloat = 96
    #else
    private static let plateSide: CGFloat = 112
    private static let chipSide: CGFloat = 52
    private static let cardLineWidth: CGFloat = 200
    private static let lineHeight: CGFloat = 3
    private static let blockInset: CGFloat = 24
    #endif

    init(accent: UIColor) {
        self.accent = accent
        cardLine = OpeningProgressLine(accent: accent)
        edgeLine = OpeningProgressLine(accent: accent)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isHidden = true
        clipsToBounds = true
        backgroundColor = Self.surface
        // One element for VoiceOver — the old « Ouverture de … » label's
        // words; the image is decoration. Not `.updatesFrequently`: the
        // presenter announces the opening and the slow message once each.
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        buildCard()
        buildPoster()
        buildEdgeLine()
        buildYieldedStatus()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cardLayer.frame = bounds
        CATransaction.commit()
    }

    // MARK: Content

    func apply(content: OpeningContent, texts: OpeningLoaderTexts) {
        if OpeningLoaderPolicy.imageKey(content) != shownPosterKey {
            // Another channel or programme: its own image or none — the card
            // at once, never the previous channel's poster.
            releasePoster()
        }
        if content.id != self.content?.id || content.logoTag != self.content?.logoTag {
            setLogo(nil)
        }
        self.content = content
        self.texts = texts
        let initials = LiveChannelRow.initials(of: content.name)
        plateInitials.text = initials
        chipInitials.text = initials
        cardTitle.text = texts.isPaused ? texts.posterTitle : content.title
        cardLine.isHidden = texts.isPaused
        cardProgramme.text = texts.programmeLine
        cardProgramme.isHidden = texts.programmeLine == nil
        eyebrow.text = texts.eyebrow
        eyebrowPill.isHidden = texts.eyebrow == nil
        posterTitle.text = texts.posterTitle
        // A film or an episode has no logo in memory: no plate, no chip.
        plate.isHidden = content.kind == .media
        chip.isHidden = content.kind == .media
        posterTimes.text = texts.timesLine
        posterTimes.isHidden = texts.timesLine == nil
        accessibilityLabel = texts.accessibilityLabel
        renderStatus()
        renderVariant()
    }

    /// A or B, as `OpeningLoaderPolicy.variant` says for what is shown.
    private func renderVariant() {
        let poster = OpeningLoaderPolicy.variant(content: content, shownImage: shownPosterKey) == .programmePoster
        self.poster.alpha = poster ? 1 : 0
        cardHolder.alpha = poster ? 0 : 1
        renderYield()
    }

    private func releasePoster() {
        shownPosterKey = nil
        posterImage.image = nil
        stopZoom()
        renderVariant()
    }

    func setLogo(_ image: UIImage?) {
        plateLogo.image = image
        chipLogo.image = image
        plateInitials.isHidden = image != nil
        chipInitials.isHidden = image != nil
    }

    /// B: the programme's image, crossfaded over the card.
    func showPoster(_ image: UIImage, key: OpeningLoaderPolicy.ImageKey) {
        // Not stored behind a hidden screen (the alert, a teardown): it
        // would be kept for nothing.
        guard phase == .shown else { return }
        shownPosterKey = key
        posterImage.image = image
        startZoom()
        guard phase == .shown, MotionEffects.isEnabledNow else { renderVariant(); return }
        UIView.animate(withDuration: CinemaMotion.loaderCrossfade, delay: 0, options: [.beginFromCurrentState]) {
            self.renderVariant()
        }
    }

    /// The overlay HUD came up or went: the words of A and B step aside
    /// under it (they ran under its transport row and its bars), never in
    /// table mode, whose deck sits below the picture's zone.
    func setYieldsToHUD(_ yields: Bool) {
        guard yields != yieldsToHUD else { return }
        yieldsToHUD = yields
        guard phase == .shown, MotionEffects.isEnabledNow else { renderYield(); return }
        UIView.animate(withDuration: CinemaMotion.overlaySlideOut, delay: 0, options: [.beginFromCurrentState]) {
            self.renderYield()
        }
    }

    /// The words hidden under the HUD keep their scrim with them.
    var wordsYielded: Bool { yieldsToHUD }

    private func renderYield() {
        let wordsAlpha: CGFloat = yieldsToHUD ? 0 : 1
        cardStack.alpha = wordsAlpha
        posterBlock.alpha = wordsAlpha
        let paused = texts?.isPaused == true
        edgeLine.alpha = !paused && (yieldsToHUD || shownPosterKey != nil) ? 1 : 0
        yieldedStatusPill.alpha = phase == .shown && yieldsToHUD && (isSlow || paused) ? 1 : 0
    }

    /// The « Connexion lente… » words drawn for this open: VoiceOver
    /// announces exactly these (a film's wording, not the channel's).
    var slowText: String? { texts?.slow }

    func setSlow(_ slow: Bool) {
        guard slow != isSlow else { return }
        isSlow = slow
        renderStatus()
    }

    private func renderStatus() {
        guard let texts else { return }
        for label in [cardStatus, posterStatus] {
            label.text = isSlow ? texts.slow : texts.opening
            label.textColor = isSlow ? Self.warning
                : UIColor.white.withAlphaComponent(OpeningLoaderStyle.statusTextAlpha)
        }
        yieldedStatus.text = texts.isPaused ? texts.opening : texts.slow
        yieldedStatus.textColor = texts.isPaused ? .white : Self.warning
        renderYield()
    }

    // MARK: Showing and hiding

    /// Up at once; down with a fade over the first picture. A zap during the
    /// fade brings it back for the new channel (the fade's end is dropped).
    func setShown(_ shown: Bool) {
        if shown {
            guard phase != .shown else { return }
            layer.removeAllAnimations()
            alpha = 1
            isHidden = false
            phase = .shown
            renderYield()
            cardLine.start()
            edgeLine.start()
            if shownPosterKey != nil { startZoom() }
            return
        }
        guard phase == .shown else { return }
        guard MotionEffects.isEnabledNow else { hideNow(); return }
        phase = .fading
        UIView.animate(withDuration: CinemaMotion.loaderFadeOut, delay: 0, options: [.curveEaseOut]) {
            self.alpha = 0
            self.yieldedStatusPill.alpha = 0
        } completion: { _ in
            guard self.phase == .fading else { return }
            self.hideNow()
        }
    }

    /// Down without a fade (a film on a reused player, the teardown).
    func hideAtOnce() {
        guard phase != .hidden else { return }
        layer.removeAllAnimations()
        hideNow()
    }

    /// After a trip to the background: Core Animation dropped the sweep and
    /// the zoom — they start again.
    func resumeMotion() {
        guard phase == .shown else { return }
        cardLine.start()
        edgeLine.start()
        // A zoom still running is left alone (`startZoom` only adds a missing one).
        if shownPosterKey != nil { startZoom() }
    }

    private func hideNow() {
        phase = .hidden
        yieldedStatusPill.alpha = 0
        isHidden = true
        alpha = 1
        cardLine.stop()
        edgeLine.stop()
        // The decoded poster is not kept past the open (several MB on tvOS).
        releasePoster()
        onHidden?()
    }

    private func startZoom() {
        guard phase == .shown, posterImage.layer.animation(forKey: "zoom") == nil,
              MotionEffects.isEnabledNow else { return }
        let zoom = CABasicAnimation(keyPath: "transform.scale")
        zoom.fromValue = 1
        zoom.toValue = CinemaMotion.loaderPosterZoomScale
        zoom.duration = CinemaMotion.loaderPosterZoom
        zoom.timingFunction = CAMediaTimingFunction(name: .easeOut)
        zoom.fillMode = .forwards
        zoom.isRemovedOnCompletion = false
        posterImage.layer.add(zoom, forKey: "zoom")
    }

    private func stopZoom() {
        posterImage.layer.removeAnimation(forKey: "zoom")
    }

    // MARK: Building

    private func buildCard() {
        // A's ground: the theme's darkest surface, washed with the accent
        // behind the logo — no programme image by definition (owner's brief:
        // « a dark Cinema Glass background tinted from the accent »).
        cardLayer.type = .radial
        cardLayer.colors = [accent.withAlphaComponent(OpeningLoaderStyle.cardWashAlpha).cgColor,
                            accent.withAlphaComponent(0.08).cgColor,
                            UIColor.clear.cgColor]
        cardLayer.locations = [0, 0.45, 1]
        cardLayer.startPoint = CGPoint(x: 0.5, y: 0.42)
        cardLayer.endPoint = CGPoint(x: 1.1, y: 1.15)
        layer.addSublayer(cardLayer)

        plate.translatesAutoresizingMaskIntoConstraints = false
        plate.backgroundColor = Self.plateFill
        plate.layer.cornerRadius = Self.plateSide * 0.22
        plate.layer.cornerCurve = .continuous
        plate.clipsToBounds = true
        Self.fill(plate, logo: plateLogo, initials: plateInitials, inset: Self.plateSide * 0.14,
                  initialsSize: Self.plateSide * 0.36)

        Self.style(cardTitle, size: tv(46, ios: 22), weight: .semibold, style: .title2, alpha: 1)
        cardTitle.textAlignment = .center
        // The channel's name is never cut: two lines, then smaller type.
        cardTitle.numberOfLines = 2
        cardTitle.lineBreakMode = .byWordWrapping
        cardTitle.adjustsFontSizeToFitWidth = true
        cardTitle.minimumScaleFactor = 0.6
        Self.style(cardProgramme, size: tv(30, ios: 15), weight: .regular, style: .subheadline,
                   alpha: OpeningLoaderStyle.secondaryTextAlpha)
        cardProgramme.textAlignment = .center
        cardProgramme.numberOfLines = 2
        Self.style(cardStatus, size: tv(24, ios: 13), weight: .medium, style: .footnote,
                   alpha: OpeningLoaderStyle.statusTextAlpha)
        cardStatus.textAlignment = .center
        cardStatus.numberOfLines = 2

        cardLine.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.alignment = .center
        cardStack.spacing = tv(18, ios: 10)
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [plate, cardTitle, cardProgramme, cardLine, cardStatus] { cardStack.addArrangedSubview(view) }
        cardStack.setCustomSpacing(tv(28, ios: 16), after: plate)
        cardStack.setCustomSpacing(tv(30, ios: 16), after: cardProgramme)
        cardHolder.translatesAutoresizingMaskIntoConstraints = false
        cardHolder.addSubview(cardStack)
        addSubview(cardHolder)

        // The plate yields to a short video zone (an iPhone in landscape, the
        // table mode's upper half): at most 30 % of the loader's height.
        let plateSide = plate.widthAnchor.constraint(equalToConstant: Self.plateSide)
        plateSide.priority = .defaultHigh
        let safe = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            cardHolder.leadingAnchor.constraint(equalTo: leadingAnchor),
            cardHolder.trailingAnchor.constraint(equalTo: trailingAnchor),
            cardHolder.topAnchor.constraint(equalTo: topAnchor),
            cardHolder.bottomAnchor.constraint(equalTo: bottomAnchor),
            plateSide,
            plate.widthAnchor.constraint(lessThanOrEqualTo: heightAnchor, multiplier: 0.3),
            plate.heightAnchor.constraint(equalTo: plate.widthAnchor),
            cardLine.widthAnchor.constraint(equalToConstant: Self.cardLineWidth),
            cardLine.heightAnchor.constraint(equalToConstant: Self.lineHeight),
            cardStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            cardStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            cardStack.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: Self.blockInset),
            cardStack.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -Self.blockInset),
            cardStack.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor, constant: 8),
            cardStack.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -8)
        ])
    }

    private func buildPoster() {
        poster.translatesAutoresizingMaskIntoConstraints = false
        poster.alpha = 0
        poster.clipsToBounds = true
        posterImage.translatesAutoresizingMaskIntoConstraints = false
        posterImage.contentMode = .scaleAspectFill
        posterImage.clipsToBounds = true
        posterShade.translatesAutoresizingMaskIntoConstraints = false
        poster.addSubview(posterImage)
        poster.addSubview(posterShade)
        addSubview(poster)

        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.backgroundColor = Self.plateFill
        chip.layer.cornerRadius = Self.chipSide * 0.22
        chip.layer.cornerCurve = .continuous
        chip.clipsToBounds = true
        Self.fill(chip, logo: chipLogo, initials: chipInitials, inset: Self.chipSide * 0.14,
                  initialsSize: Self.chipSide * 0.36)

        Self.style(eyebrow, size: tv(24, ios: 12), weight: .bold, style: .caption1, alpha: 1)
        eyebrow.textColor = accent
        // The channel's name is never cut: the eyebrow wraps.
        eyebrow.numberOfLines = 0
        eyebrow.layer.shadowOpacity = 0
        Self.pill(eyebrowPill, around: eyebrow, alpha: OpeningLoaderStyle.eyebrowPillAlpha,
                  padding: UIEdgeInsets(top: tv(6, ios: 3), left: tv(14, ios: 8), bottom: tv(6, ios: 3), right: tv(14, ios: 8)))
        Self.style(posterTitle, size: tv(64, ios: 28), weight: .bold, style: .title1, alpha: 1)
        posterTitle.numberOfLines = 2
        Self.style(posterTimes, size: tv(30, ios: 15), weight: .regular, style: .subheadline,
                   alpha: OpeningLoaderStyle.secondaryTextAlpha)
        posterTimes.numberOfLines = 1
        posterTimes.adjustsFontSizeToFitWidth = true
        posterTimes.minimumScaleFactor = 0.8
        Self.style(posterStatus, size: tv(24, ios: 13), weight: .medium, style: .footnote,
                   alpha: OpeningLoaderStyle.statusTextAlpha)
        posterStatus.numberOfLines = 2

        let texts = UIStackView(arrangedSubviews: [eyebrowPill, posterTitle, posterTimes, posterStatus])
        texts.axis = .vertical
        texts.alignment = .leading
        texts.spacing = tv(6, ios: 3)
        texts.setCustomSpacing(tv(14, ios: 8), after: posterTimes)
        let block = posterBlock
        for view in [chip, texts] { block.addArrangedSubview(view) }
        block.axis = .horizontal
        block.alignment = .bottom
        block.spacing = tv(28, ios: 14)
        block.translatesAutoresizingMaskIntoConstraints = false
        poster.addSubview(block)
        addLayoutGuide(wordsFloor)
        addLayoutGuide(statusFloor)

        let safe = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            poster.leadingAnchor.constraint(equalTo: leadingAnchor),
            poster.trailingAnchor.constraint(equalTo: trailingAnchor),
            poster.topAnchor.constraint(equalTo: topAnchor),
            poster.bottomAnchor.constraint(equalTo: bottomAnchor),
            posterImage.leadingAnchor.constraint(equalTo: poster.leadingAnchor),
            posterImage.trailingAnchor.constraint(equalTo: poster.trailingAnchor),
            posterImage.topAnchor.constraint(equalTo: poster.topAnchor),
            posterImage.bottomAnchor.constraint(equalTo: poster.bottomAnchor),
            posterShade.leadingAnchor.constraint(equalTo: poster.leadingAnchor),
            posterShade.trailingAnchor.constraint(equalTo: poster.trailingAnchor),
            posterShade.topAnchor.constraint(equalTo: poster.topAnchor),
            posterShade.bottomAnchor.constraint(equalTo: poster.bottomAnchor),
            chip.widthAnchor.constraint(equalToConstant: Self.chipSide),
            chip.heightAnchor.constraint(equalTo: chip.widthAnchor),
            block.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: Self.blockInset),
            block.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -Self.blockInset),
            block.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -tv(72, ios: 24)),
            block.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor, constant: 8),
            // The contrast guarantees (`OpeningLoaderStyle`): the words start
            // below `wordsTopFraction` of the height, the status line below
            // `statusTopFraction`, where the layer is dark enough on white.
            wordsFloor.topAnchor.constraint(equalTo: topAnchor),
            wordsFloor.heightAnchor.constraint(equalTo: heightAnchor,
                                               multiplier: CGFloat(OpeningLoaderStyle.wordsTopFraction)),
            statusFloor.topAnchor.constraint(equalTo: topAnchor),
            statusFloor.heightAnchor.constraint(equalTo: heightAnchor,
                                                multiplier: CGFloat(OpeningLoaderStyle.statusTopFraction)),
            block.topAnchor.constraint(greaterThanOrEqualTo: wordsFloor.bottomAnchor),
            posterStatus.topAnchor.constraint(greaterThanOrEqualTo: statusFloor.bottomAnchor)
        ])
    }

    private func buildYieldedStatus() {
        Self.style(yieldedStatus, size: tv(26, ios: 15), weight: .semibold, style: .subheadline, alpha: 1)
        yieldedStatus.textColor = Self.warning
        yieldedStatus.textAlignment = .center
        yieldedStatus.numberOfLines = 0
        yieldedStatus.layer.shadowOpacity = 0
        Self.pill(yieldedStatusPill, around: yieldedStatus, alpha: OpeningLoaderStyle.yieldedStatusPillAlpha,
                  padding: UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12))
        yieldedStatusPill.alpha = 0
        yieldedStatusPill.isUserInteractionEnabled = false
        // The announcement carries the words; the pill is not a third element.
        yieldedStatusPill.accessibilityElementsHidden = true
    }

    /// Puts the slow line on `host` (above the HUD), clear of the HUD's
    /// controls: under the spinner on tvOS, under the title block on iOS.
    func hostYieldedStatus(in host: UIView) {
        host.addSubview(yieldedStatusPill)
        let safe = host.safeAreaLayoutGuide
        #if os(tvOS)
        // Under the spinner: the tvOS transport bar is at the bottom.
        let top = yieldedStatusPill.topAnchor.constraint(equalTo: centerYAnchor, constant: 64)
        #else
        // Under the HUD's title block: centred, it sat on the play / pause
        // glyph of the iOS transport row (landscape, recette 11/12).
        let top = yieldedStatusPill.topAnchor.constraint(equalTo: safe.topAnchor, constant: 96)
        #endif
        NSLayoutConstraint.activate([
            yieldedStatusPill.centerXAnchor.constraint(equalTo: centerXAnchor),
            top,
            yieldedStatusPill.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: Self.blockInset),
            yieldedStatusPill.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -Self.blockInset)
        ])
    }

    /// A label on a dark rounded pill (`alpha` of black), padded.
    private static func pill(_ host: UIView, around label: UILabel, alpha: Double, padding: UIEdgeInsets) {
        host.translatesAutoresizingMaskIntoConstraints = false
        host.backgroundColor = UIColor.black.withAlphaComponent(alpha)
        host.layer.cornerRadius = 8
        host.layer.cornerCurve = .continuous
        label.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: padding.left),
            label.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -padding.right),
            label.topAnchor.constraint(equalTo: host.topAnchor, constant: padding.top),
            label.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -padding.bottom)
        ])
    }

    private func buildEdgeLine() {
        edgeLine.translatesAutoresizingMaskIntoConstraints = false
        edgeLine.alpha = 0
        addSubview(edgeLine)
        #if os(tvOS)
        // Inside the safe area: a TV's overscan band can crop the very edge.
        let edges = safeAreaLayoutGuide
        let bottom = edges.bottomAnchor
        #else
        let edges = self
        let bottom = bottomAnchor
        #endif
        NSLayoutConstraint.activate([
            edgeLine.leadingAnchor.constraint(equalTo: edges.leadingAnchor),
            edgeLine.trailingAnchor.constraint(equalTo: edges.trailingAnchor),
            edgeLine.bottomAnchor.constraint(equalTo: bottom),
            edgeLine.heightAnchor.constraint(equalToConstant: Self.lineHeight)
        ])
    }

    /// A logo `.fit` in its plate, or the channel's initials.
    private static func fill(_ host: UIView, logo: UIImageView, initials: UILabel, inset: CGFloat, initialsSize: CGFloat) {
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.contentMode = .scaleAspectFit
        initials.translatesAutoresizingMaskIntoConstraints = false
        initials.font = .systemFont(ofSize: initialsSize, weight: .bold)
        initials.textColor = Self.onSurface
        initials.textAlignment = .center
        initials.adjustsFontSizeToFitWidth = true
        initials.minimumScaleFactor = 0.5
        host.addSubview(logo)
        host.addSubview(initials)
        NSLayoutConstraint.activate([
            logo.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: inset),
            logo.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -inset),
            logo.topAnchor.constraint(equalTo: host.topAnchor, constant: inset),
            logo.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -inset),
            initials.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: inset * 0.6),
            initials.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -inset * 0.6),
            initials.centerYAnchor.constraint(equalTo: host.centerYAnchor)
        ])
    }

    /// The HUD's fixed sizes on tvOS; on iOS they follow Dynamic Type, at
    /// most 1.35× (`CinemaDynamicType.layoutBoundMaxGrowth`'s bound) — the
    /// screen has no scroll to grow into.
    private static func style(_ label: UILabel, size: CGFloat, weight: UIFont.Weight,
                              style: UIFont.TextStyle, alpha: CGFloat) {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        #if os(iOS)
        label.font = UIFontMetrics(forTextStyle: style).scaledFont(
            for: base, maximumPointSize: size * CinemaDynamicType.layoutBoundMaxGrowth)
        label.adjustsFontForContentSizeCategory = true
        #else
        label.font = base
        #endif
        label.textColor = UIColor.white.withAlphaComponent(alpha)
        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowOpacity = 0.35
        label.layer.shadowRadius = 4
        label.layer.shadowOffset = .zero
    }

    private func tv(_ tvValue: CGFloat, ios iosValue: CGFloat) -> CGFloat {
        #if os(tvOS)
        tvValue
        #else
        iosValue
        #endif
    }
}

/// B's shade: a light veil at the top, clear through the middle, dark at
/// the bottom where the text sits.
private final class OpeningShadeView: UIView {
    override static var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        guard let gradient = layer as? CAGradientLayer else { return }
        let surface = UIColor(CinemaColor.surface).resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        gradient.colors = [surface.withAlphaComponent(OpeningLoaderStyle.layerTopAlpha).cgColor,
                           surface.withAlphaComponent(OpeningLoaderStyle.layerBottomAlpha).cgColor]
        gradient.locations = [0, 1]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }
}

/// The honest « something is happening » line: an accent segment sweeping a
/// faint track, with no percentage (nothing measurable splits the wait).
/// Under Reduce Motion it stands still, the status text saying the rest.
private final class OpeningProgressLine: UIView {
    private let segment = UIView()
    private var running = false
    private var sweptWidth: CGFloat = 0

    init(accent: UIColor) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = UIColor.white.withAlphaComponent(0.18)
        segment.backgroundColor = accent
        addSubview(segment)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        segment.layer.cornerRadius = bounds.height / 2
        segment.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.32, height: bounds.height)
        if running, bounds.width != sweptWidth { sweep() }
    }

    func start() {
        running = true
        sweep()
    }

    func stop() {
        running = false
        segment.layer.removeAllAnimations()
    }

    private func sweep() {
        segment.layer.removeAllAnimations()
        sweptWidth = bounds.width
        guard MotionEffects.isEnabledNow, bounds.width > 0 else {
            // Still: a full, quiet track.
            segment.isHidden = true
            backgroundColor = UIColor.white.withAlphaComponent(0.35)
            return
        }
        segment.isHidden = false
        backgroundColor = UIColor.white.withAlphaComponent(0.18)
        let travel = CABasicAnimation(keyPath: "transform.translation.x")
        travel.fromValue = -segment.frame.width
        travel.toValue = bounds.width
        travel.duration = CinemaMotion.loaderSweep
        travel.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        travel.repeatCount = .infinity
        segment.layer.add(travel, forKey: "sweep")
    }
}
