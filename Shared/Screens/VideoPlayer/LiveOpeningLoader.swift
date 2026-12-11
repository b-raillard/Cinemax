import UIKit
import SwiftUI
import CinemaxKit

// MARK: - What the opening screen shows (pure)

/// The programme a channel airs, as the opening screen shows it.
struct LiveOpeningProgramme: Equatable, Sendable {
    let id: String?
    let title: String
    let start: Date?
    let end: Date?
    let imageTag: String?
}

/// The channel an open is heading to, read from what the player ALREADY
/// holds (its channel list, else the « TV » store's) — never a request of
/// its own on the open's path.
struct LiveOpeningContent: Equatable, Sendable {
    let channelId: String
    /// « 4 · Canal Ciné » (`LiveChannelNavigation.title`), the zap's own
    /// title while the list does not know the channel.
    let title: String
    /// The channel's name alone — its initials when it has no logo.
    let name: String
    let logoTag: String?
    let programme: LiveOpeningProgramme?
}

/// The viewer's wait for one channel: what « Connexion lente… » is measured
/// against.
struct LiveOpeningWait: Equatable, Sendable {
    let channelId: String
    let since: Date
}

/// The decisions of the live opening screen (owner, 11/12): B « Affiche du
/// programme » once the airing programme's image has landed, else A « Carte
/// de chaîne »; an image of an overtaken zap is dropped; « Connexion lente… »
/// past `slowAfter`. Pure — `VLCStreamPresenter` applies it, locked by
/// `LiveOpeningLoaderTests`.
enum LiveOpeningLoaderPolicy {
    /// What an image request is for: the channel, its programme, the tag.
    struct ImageKey: Hashable, Sendable {
        let channelId: String
        let programmeId: String
        let tag: String
    }

    enum Variant: Equatable, Sendable {
        /// A: the channel's logo (or initials), its name, the programme line.
        case channelCard
        /// B: the programme's image full screen, its title and times.
        case programmePoster
    }

    /// « Connexion lente… » from 15 s of waiting for one channel: above every
    /// normal open measured (≤ 6.9 s from the tap on the 2 s-GOP bench
    /// channels, 12.0–14.2 s on a 5 s-GOP channel, `docs/rules/live-tv.md`),
    /// and 10 s before the live open watchdog's first, silent re-negotiation
    /// (`LivePlaybackPolicy.liveFirstOpenTimeout`, 25 s) — « La chaîne ne
    /// répond plus » comes only after a second one.
    static let slowAfter: TimeInterval = 15

    /// The screen is up exactly while a CHANNEL's open is pending: the
    /// spinner on, no media confirmed, an opening announced (`liveOpening` —
    /// a timeshift restart announces none), no alert. A film (`isLive`
    /// false) never shows it: it keeps the bare spinner.
    static func isWaiting(loading: Bool, isLive: Bool, mediaConfirmedOpen: Bool,
                          openingChannelId: String?, alertShowing: Bool) -> Bool {
        loading && isLive && !mediaConfirmedOpen && openingChannelId != nil && !alertShowing
    }

    /// How long the screen may stay over a confirmed open with no picture
    /// yet — an audio-only channel never gets one.
    static let pictureFallback: TimeInterval = 1.5

    /// The open is confirmed (a length, a moving clock — up to 1.0 s BEFORE
    /// the first frame on the bench) but no picture is up yet: the screen
    /// stays, so its fade never plays over black. `pictureShown` is libVLC's
    /// displayed-picture counter grown past its value at the confirm (the
    /// presenter's 50 ms poll, `holdOpeningScreenUntilPicture`, asks here).
    static func holdsUntilPicture(confirmedAt: Date?, pictureShown: Bool, now: Date) -> Bool {
        guard let confirmedAt, !pictureShown else { return false }
        return now.timeIntervalSince(confirmedAt) < pictureFallback
    }

    /// A channel's FIRST open starts with the overlay HUD hidden, so the
    /// screen is what the viewer sees (any tap / press reveals it as ever);
    /// under VoiceOver the HUD starts up, as it never auto-hides there; in
    /// table mode the deck sits beside the picture's zone and covers nothing,
    /// so it shows for its 4 s as before.
    static func startsWithHUDHidden(isLive: Bool, voiceOverRunning: Bool, tableMode: Bool) -> Bool {
        isLive && !voiceOverRunning && !tableMode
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
    static func announcesOpening(of channelId: String, waiting: LiveOpeningWait?) -> Bool {
        waiting?.channelId != channelId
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

    static func content(channelId: String, fallbackTitle: String, channel: LiveChannel?, now: Date) -> LiveOpeningContent {
        guard let channel, channel.id == channelId, !channel.name.isEmpty else {
            // « 4 · Canal Ciné » → « Canal Ciné » for the initials.
            let name = fallbackTitle.components(separatedBy: " · ").last ?? fallbackTitle
            return LiveOpeningContent(channelId: channelId, title: fallbackTitle, name: name,
                                      logoTag: channel?.id == channelId ? channel?.logoTag : nil, programme: nil)
        }
        // A list up to 60 s stale may still carry an ended programme: never
        // shown past its end, as everywhere in the player.
        let programme = LivePlaybackPolicy.programmeTitle(channel.programTitle, end: channel.programEnd, now: now)
            .map { LiveOpeningProgramme(id: channel.programId, title: $0, start: channel.programStart,
                                        end: channel.programEnd, imageTag: channel.programImageTag) }
        return LiveOpeningContent(channelId: channelId, title: LiveChannelNavigation.title(for: channel),
                                  name: channel.name, logoTag: channel.logoTag, programme: programme)
    }

    /// The programme image this content may show; nil without one (A only).
    static func imageKey(_ content: LiveOpeningContent?) -> ImageKey? {
        guard let content, let programme = content.programme,
              let id = programme.id, !id.isEmpty,
              let tag = programme.imageTag, !tag.isEmpty else { return nil }
        return ImageKey(channelId: content.channelId, programmeId: id, tag: tag)
    }

    /// B only once THIS content's own image is on screen; A otherwise — at
    /// once, and for good when there is no image.
    static func variant(content: LiveOpeningContent?, shownImage: ImageKey?) -> Variant {
        guard let key = imageKey(content), key == shownImage else { return .channelCard }
        return .programmePoster
    }

    /// An image that landed is shown only if it is still the one the open on
    /// screen asked for, and that open has not shown its picture yet. Every
    /// image of an overtaken zap (a 5-press burst) is dropped here — never
    /// trusted to a cancellation (Nuke's `data(for:)` honouring it is not
    /// verified).
    static func acceptsImage(_ landed: ImageKey, current: LiveOpeningContent?, openPending: Bool) -> Bool {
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
    static func waitStart(previous: LiveOpeningWait?, waiting: Bool, channelId: String?, now: Date) -> LiveOpeningWait? {
        guard waiting, let channelId else { return nil }
        if let previous, previous.channelId == channelId { return previous }
        return LiveOpeningWait(channelId: channelId, since: now)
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

/// The numbers the opening screen's text contrast rests on — checked on a
/// WHITE programme image for every accent (`LiveOpeningLoaderContrastTests`).
enum LiveOpeningLoaderStyle {
    /// B: a local black scrim under the text block, over the poster's own
    /// shade (white image → #383838: white text 11:1).
    static let textScrimAlpha: Double = 0.78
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
struct LiveOpeningLoaderTexts {
    /// B's eyebrow, « EN CE MOMENT · 4 · Canal Ciné ».
    let eyebrow: String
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
}

/// The live opening screen (`VLCStreamPresenter`, a channel's open only — a
/// film keeps the spinner). UIKit, sitting above the video and below the HUD,
/// constrained to `videoArea` (table mode follows). Inert: no touch, no focus
/// — the tvOS up / down zap and Menu reach the presenter through it.
///
/// A « Carte de chaîne » shows at once; B « Affiche du programme » crossfades
/// in when the programme's image lands before the picture. No percentage:
/// libVLC says nothing between `play()` and the first picture (measured,
/// 11/12), so the line is an honest indeterminate sweep — still under
/// Reduce Motion, where the poster does not zoom either.
@MainActor
final class LiveOpeningLoaderView: UIView {
    private enum Phase { case hidden, shown, fading }
    private var phase: Phase = .hidden
    /// Drawn (shown or fading out).
    var isOnScreen: Bool { phase != .hidden }
    /// The fade-out finished (the spinner may come back).
    var onHidden: (() -> Void)?

    private(set) var shownPosterKey: LiveOpeningLoaderPolicy.ImageKey?
    private var content: LiveOpeningContent?
    private var isSlow = false
    private var texts: LiveOpeningLoaderTexts?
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
    private let cardLine: LiveOpeningProgressLine
    private let cardStatus = UILabel()

    // B — the programme poster.
    private let poster = UIView()
    private let posterImage = UIImageView()
    private let posterShade = LiveOpeningShadeView()
    private let textScrim = LiveOpeningScrimView()
    private let eyebrowPill = UIView()
    private let chip = UIView()
    private let chipLogo = UIImageView()
    private let chipInitials = UILabel()
    private let eyebrow = UILabel()
    private let posterTitle = UILabel()
    private let posterTimes = UILabel()
    private let posterStatus = UILabel()
    private let posterBlock = UIStackView()
    /// The line along the bottom edge: B's, and A's while the HUD covers the card.
    private let edgeLine: LiveOpeningProgressLine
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
        cardLine = LiveOpeningProgressLine(accent: accent)
        edgeLine = LiveOpeningProgressLine(accent: accent)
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

    func apply(content: LiveOpeningContent, texts: LiveOpeningLoaderTexts) {
        if LiveOpeningLoaderPolicy.imageKey(content) != shownPosterKey {
            // Another channel or programme: its own image or none — the card
            // at once, never the previous channel's poster.
            releasePoster()
        }
        if content.channelId != self.content?.channelId || content.logoTag != self.content?.logoTag {
            setLogo(nil)
        }
        self.content = content
        self.texts = texts
        let initials = LiveChannelRow.initials(of: content.name)
        plateInitials.text = initials
        chipInitials.text = initials
        cardTitle.text = content.title
        cardProgramme.text = texts.programmeLine
        cardProgramme.isHidden = texts.programmeLine == nil
        eyebrow.text = texts.eyebrow
        posterTitle.text = content.programme?.title
        posterTimes.text = texts.timesLine
        posterTimes.isHidden = texts.timesLine == nil
        accessibilityLabel = texts.accessibilityLabel
        renderStatus()
        renderVariant()
    }

    /// A or B, as `LiveOpeningLoaderPolicy.variant` says for what is shown.
    private func renderVariant() {
        let poster = LiveOpeningLoaderPolicy.variant(content: content, shownImage: shownPosterKey) == .programmePoster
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
    func showPoster(_ image: UIImage, key: LiveOpeningLoaderPolicy.ImageKey) {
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
        textScrim.alpha = wordsAlpha
        edgeLine.alpha = (yieldsToHUD || shownPosterKey != nil) ? 1 : 0
        yieldedStatusPill.alpha = phase == .shown && yieldsToHUD && isSlow ? 1 : 0
    }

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
                : UIColor.white.withAlphaComponent(LiveOpeningLoaderStyle.statusTextAlpha)
        }
        yieldedStatus.text = texts.slow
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
        cardLayer.colors = [accent.withAlphaComponent(LiveOpeningLoaderStyle.cardWashAlpha).cgColor,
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
                   alpha: LiveOpeningLoaderStyle.secondaryTextAlpha)
        cardProgramme.textAlignment = .center
        cardProgramme.numberOfLines = 2
        Self.style(cardStatus, size: tv(24, ios: 13), weight: .medium, style: .footnote,
                   alpha: LiveOpeningLoaderStyle.statusTextAlpha)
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
        textScrim.translatesAutoresizingMaskIntoConstraints = false
        poster.addSubview(posterImage)
        poster.addSubview(posterShade)
        poster.addSubview(textScrim)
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
        Self.pill(eyebrowPill, around: eyebrow, alpha: LiveOpeningLoaderStyle.eyebrowPillAlpha,
                  padding: UIEdgeInsets(top: tv(6, ios: 3), left: tv(14, ios: 8), bottom: tv(6, ios: 3), right: tv(14, ios: 8)))
        Self.style(posterTitle, size: tv(64, ios: 28), weight: .bold, style: .title1, alpha: 1)
        posterTitle.numberOfLines = 2
        Self.style(posterTimes, size: tv(30, ios: 15), weight: .regular, style: .subheadline,
                   alpha: LiveOpeningLoaderStyle.secondaryTextAlpha)
        posterTimes.numberOfLines = 1
        posterTimes.adjustsFontSizeToFitWidth = true
        posterTimes.minimumScaleFactor = 0.8
        Self.style(posterStatus, size: tv(24, ios: 13), weight: .medium, style: .footnote,
                   alpha: LiveOpeningLoaderStyle.statusTextAlpha)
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
            // The scrim runs from a feather above the block to the bottom.
            textScrim.leadingAnchor.constraint(equalTo: poster.leadingAnchor),
            textScrim.trailingAnchor.constraint(equalTo: poster.trailingAnchor),
            textScrim.bottomAnchor.constraint(equalTo: poster.bottomAnchor),
            textScrim.topAnchor.constraint(equalTo: block.topAnchor, constant: -LiveOpeningScrimView.feather - 8)
        ])
    }

    private func buildYieldedStatus() {
        Self.style(yieldedStatus, size: tv(26, ios: 15), weight: .semibold, style: .subheadline, alpha: 1)
        yieldedStatus.textColor = Self.warning
        yieldedStatus.textAlignment = .center
        yieldedStatus.numberOfLines = 0
        yieldedStatus.layer.shadowOpacity = 0
        Self.pill(yieldedStatusPill, around: yieldedStatus, alpha: LiveOpeningLoaderStyle.yieldedStatusPillAlpha,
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
private final class LiveOpeningShadeView: UIView {
    override static var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        guard let gradient = layer as? CAGradientLayer else { return }
        gradient.colors = [UIColor.black.withAlphaComponent(0.25).cgColor, UIColor.clear.cgColor,
                           UIColor.black.withAlphaComponent(0.86).cgColor]
        gradient.locations = [0, 0.35, 1]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }
}

/// B's local scrim: clear for `feather` points, then black at
/// `LiveOpeningLoaderStyle.textScrimAlpha` under the words, to the bottom.
private final class LiveOpeningScrimView: UIView {
    static let feather: CGFloat = 48

    override static var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let dark = UIColor.black.withAlphaComponent(LiveOpeningLoaderStyle.textScrimAlpha).cgColor
        (layer as? CAGradientLayer)?.colors = [UIColor.clear.cgColor, dark, dark]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let stop = bounds.height > 0 ? min(1, Self.feather / bounds.height) : 0
        (layer as? CAGradientLayer)?.locations = [0, NSNumber(value: Double(stop)), 1]
    }
}

/// The honest « something is happening » line: an accent segment sweeping a
/// faint track, with no percentage (nothing measurable splits the wait).
/// Under Reduce Motion it stands still, the status text saying the rest.
private final class LiveOpeningProgressLine: UIView {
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
