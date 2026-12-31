import UIKit

// Leaf UIKit views for the VLC stream presenter's custom transport. Relocated
// out of VLCStreamPresenter.swift (was a 1.7k-line file) — these are
// self-contained UIView/UIButton subclasses with no coupling to the view
// controller's playback/HUD state, only their own closures and properties.

#if os(tvOS)
/// Focusable tvOS scrub bar. Left/right seek ±10 s ONLY while this view holds
/// focus — every other press (up/down to move focus to the control buttons,
/// Play/Pause, Menu) is passed to `super` so the focus engine keeps working.
/// This is what lets the user reach the Audio/Subtitles/episode buttons; the
/// previous view-level arrow gestures swallowed left/right globally.
final class TVScrubBar: UIView {
    /// Discrete clickpad arrow press → ±1 step (caller maps to ±10 s).
    var onSeek: ((Int) -> Void)?
    var onSelect: (() -> Void)?
    /// Live position [0,1] while the user slides on the Siri Remote touch
    /// surface — caller updates the time labels only (no engine seek yet).
    var onScrubPreview: ((Float) -> Void)?
    /// Final position [0,1] when the slide ends — caller commits the seek.
    var onScrubCommit: ((Float) -> Void)?

    private let track = UIView()
    private let fill = UIView()
    private let knob = UIView()
    /// One thin mark per chapter boundary, as fractions of the timeline.
    ///
    /// The strip below the bar already lists the chapters, but it says nothing
    /// about WHERE they fall — so the bar answered "how far in am I?" and the
    /// strip answered "what are the parts?", with nothing joining the two. The
    /// marks are drawn as layers rather than subviews so a 40-chapter film adds
    /// no views to the focus engine's hit-testing.
    private var chapterMarks: [Float] = []
    private var chapterLayers: [CALayer] = []
    private var progressValue: Float = 0
    private var scrubProgress: Float = 0
    private var isScrubbing = false
    /// Finger travel (points) accumulated since the pan began but BEFORE the
    /// dead-zone is crossed — reset every gesture. See `activationThreshold`.
    private var pendingPanTravel: CGFloat = 0

    /// Touch-surface gain: fraction of the *whole timeline* covered per one
    /// full bar-width of finger travel on the remote. Lower = less sensitive /
    /// finer control. 0.2 ⇒ a full swipe ≈ a fifth of the movie. Tune here.
    /// (Was 0.5 — the Siri Remote 2nd-gen touch surface made that too fast, a
    /// small thumb slide jumped several minutes.)
    private let scrubGain: Float = 0.2

    /// Dead-zone: the finger must travel this many points on the touch surface
    /// before a scrub actually engages. The Siri Remote 2nd-gen fires a pan on
    /// the faintest contact, so without this a resting thumb starts scrubbing
    /// the instant it touches down AND swallows the ±N clickpad presses (`pressesBegan`
    /// bails while `isScrubbing`). Below the threshold the gesture is a no-op.
    private let activationThreshold: CGFloat = 30

    override init(frame: CGRect) {
        super.init(frame: frame)
        track.backgroundColor = UIColor.white.withAlphaComponent(0.28)
        track.layer.cornerRadius = 4
        track.clipsToBounds = true
        fill.backgroundColor = .white
        fill.layer.cornerRadius = 4
        knob.backgroundColor = .white
        knob.layer.cornerRadius = 11
        knob.alpha = 0
        addSubview(track)
        track.addSubview(fill)
        addSubview(knob)

        // Siri Remote touch-surface slide → variable scrubbing. tvOS delivers
        // indirect (remote touchpad) pans to the *focused* view's recognizers,
        // so this only fires while the bar holds focus — same contract as the
        // ±10 s clickpad presses below. Restricted to indirect touches so it
        // never competes with the focus engine's directional clicks.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        addGestureRecognizer(pan)

        // VoiceOver: expose the bar as an adjustable element so a swipe-up /
        // swipe-down seeks ±1 step (the caller maps to ±10 s). Label + value
        // (current playhead) are set by the presenter, which owns the strings.
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    override func accessibilityIncrement() { onSeek?(1) }
    override func accessibilityDecrement() { onSeek?(-1) }

    func setProgress(_ p: Float) {
        progressValue = max(0, min(1, p))
        setNeedsLayout()
    }

    /// Chapter boundaries as fractions of the timeline, in any order.
    ///
    /// The first mark is dropped when it sits at the very start: every film's
    /// first chapter begins at 0, and a tick welded to the left edge of the bar
    /// reads as a rendering artefact rather than as a boundary.
    func setChapterMarks(_ fractions: [Float]) {
        let cleaned = fractions
            .filter { $0 > 0.001 && $0 < 0.999 }
            .sorted()
        guard cleaned != chapterMarks else { return }
        chapterMarks = cleaned
        rebuildChapterLayers()
        setNeedsLayout()
    }

    private func rebuildChapterLayers() {
        chapterLayers.forEach { $0.removeFromSuperlayer() }
        chapterLayers = chapterMarks.map { _ in
            let mark = CALayer()
            mark.backgroundColor = UIColor.white.withAlphaComponent(0.55).cgColor
            track.layer.addSublayer(mark)
            return mark
        }
    }

    override var canBecomeFocused: Bool { true }

    override func layoutSubviews() {
        super.layoutSubviews()
        let focused = isFocused
        let h: CGFloat = focused ? 12 : 8
        track.frame = CGRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
        track.layer.cornerRadius = h / 2
        let w = bounds.width * CGFloat(progressValue)
        fill.frame = CGRect(x: 0, y: 0, width: w, height: h)
        fill.layer.cornerRadius = h / 2
        knob.frame = CGRect(x: w - 11, y: bounds.midY - 11, width: 22, height: 22)

        // Marks sit ABOVE the fill (added to `track.layer`, `fill` is a
        // subview added before them), so a boundary already passed stays
        // visible against the white fill.
        let markWidth: CGFloat = 2
        CATransaction.begin()
        // The bar animates its height on focus; the marks must move with it in
        // one step rather than drift across an implicit animation of their own.
        CATransaction.setDisableActions(true)
        for (mark, fraction) in zip(chapterLayers, chapterMarks) {
            let x = (track.bounds.width * CGFloat(fraction)) - markWidth / 2
            mark.frame = CGRect(x: x, y: 0, width: markWidth, height: h)
        }
        CATransaction.commit()
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations({
            self.knob.alpha = self.isFocused ? 1 : 0
            self.setNeedsLayout()
            self.layoutIfNeeded()
        })
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // A slide that ends in a click would otherwise also fire a ±10 s jump
        // on top of the scrub — ignore presses while a scrub is in flight.
        if isScrubbing { return }
        var handled = false
        for press in presses {
            switch press.type {
            case .leftArrow:  onSeek?(-1); handled = true
            case .rightArrow: onSeek?(1);  handled = true
            case .select:     onSelect?(); handled = true
            default: break
            }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            // Do NOT engage scrubbing yet — wait until the finger has travelled
            // past the dead-zone (`activationThreshold`). Just arm the counter.
            pendingPanTravel = 0
        case .changed:
            // Incremental, not absolute: consume the delta each frame and
            // reset the recognizer. Avoids the "jump then snap to current"
            // glitch (no stale absolute baseline) and keeps motion fluid.
            let dx = Float(g.translation(in: self).x)
            g.setTranslation(.zero, in: self)
            if !isScrubbing {
                // Still inside the dead-zone: accumulate travel; a resting or
                // faintly-drifting thumb never crosses it, so ±N clicks keep
                // working. A deliberate slide crosses it within a few frames.
                pendingPanTravel += CGFloat(abs(dx))
                guard pendingPanTravel >= activationThreshold else { return }
                // Threshold crossed → take over the bar from the real playhead.
                // The caller suppresses the periodic tick so nothing fights it.
                isScrubbing = true
                scrubProgress = progressValue
                onScrubPreview?(scrubProgress)
            }
            scrubProgress += (dx / Float(max(bounds.width, 1))) * scrubGain
            scrubProgress = max(0, min(1, scrubProgress))
            setProgress(scrubProgress)
            onScrubPreview?(scrubProgress)
        case .ended, .cancelled, .failed:
            // Commit only if the dead-zone was crossed — a sub-threshold touch
            // is a no-op so it can't nudge the playhead or fight a clickpad press.
            defer { pendingPanTravel = 0 }
            guard isScrubbing else { return }
            isScrubbing = false
            onScrubCommit?(scrubProgress)
        default:
            break
        }
    }
}
#endif

#if os(iOS)
/// The iOS scrub bar.
///
/// VoiceOver's adjust gesture (swipe up / down) on the scrub bar has to become a
/// SEEK, and on a stock `UISlider` nothing here would make it one: whatever the
/// gesture does to the slider's value, `scrubberChanged` bails unless the slider
/// is actually being dragged (see its own RULE), so the playhead never moves.
/// Honouring it through the value would also mean a direct engine seek outside
/// the coalesced path. So the gesture is handed over as a ±1 step, which the
/// presenter maps to the same ±10 s skip the transport buttons use (`iosSkipBack`
/// / `iosSkipForward` → `seek(bySeconds:)` → `accumulateSeek`), and the value is
/// left alone — the presenter repaints it from the playhead.
///
/// What a stock slider does with that gesture is deliberately NOT asserted:
/// `accessibilityIncrement()` on a detached `UISlider` does not move its value
/// (measured 2026-09-12), because UIKit implements adjustment on an accessibility
/// element a view outside a window never realises. `PlayerAccessibilityTests`
/// carries that finding instead of a control it cannot honestly write.
final class PlayerScrubSlider: UISlider {
    var onAccessibilityStep: ((Int) -> Void)?

    override func accessibilityIncrement() { onAccessibilityStep?(1) }
    override func accessibilityDecrement() { onAccessibilityStep?(-1) }
}
#endif

/// Chapter strip cell. On tvOS, custom buttons get no system focus appearance,
/// so it draws its own: a clear lift + white ring on the thumbnail + un-dimming
/// so the focused chapter is unmistakable. On iOS it never receives focus, so
/// `didUpdateFocus` simply never fires and it behaves as a plain button.
final class ChapterChip: UIButton {
    /// The chapter's thumbnail — a typed reference, not `viewWithTag(99)`,
    /// which any subview carrying the same tag would have answered.
    let thumbnailView = UIImageView()

    /// A chapter with no name reads « Chapitre N ».
    static func chapterTitle(_ name: String?, index: Int, loc: LocalizationManager) -> String {
        (name?.isEmpty == false ? name : nil) ?? "\(loc.localized("player.chapter")) \(index + 1)"
    }

    /// The strip's cell for chapter `index` (also its `tag`), on an icon
    /// placeholder. The presenter adds the tap action and the real thumbnail.
    static func make(index: Int, title: String, time: String, loc: LocalizationManager) -> ChapterChip {
        let b = ChapterChip(type: .custom)
        b.tag = index
        #if os(tvOS)
        b.alpha = 0.5 // dimmed until focused — makes the focus highlight obvious
        #else
        b.alpha = 1.0 // touch platform: no focus dimming
        #endif
        b.translatesAutoresizingMaskIntoConstraints = false
        b.isAccessibilityElement = true
        b.accessibilityLabel = "\(loc.localized("player.chapter")): \(title), \(time)"
        b.accessibilityTraits = .button

        let thumb = b.thumbnailView
        thumb.translatesAutoresizingMaskIntoConstraints = false
        thumb.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        // Intentional placeholder until (if) a real thumbnail loads.
        thumb.image = UIImage(systemName: "film",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .regular))
        thumb.tintColor = UIColor.white.withAlphaComponent(0.35)
        thumb.contentMode = .center
        thumb.clipsToBounds = true
        thumb.layer.cornerRadius = 8

        let titleL = UILabel()
        titleL.translatesAutoresizingMaskIntoConstraints = false
        titleL.text = title
        titleL.font = .systemFont(ofSize: 19, weight: .semibold)
        titleL.textColor = .white
        titleL.lineBreakMode = .byTruncatingTail

        let timeL = UILabel()
        timeL.translatesAutoresizingMaskIntoConstraints = false
        timeL.text = time
        timeL.font = .monospacedDigitSystemFont(ofSize: 16, weight: .regular)
        timeL.textColor = UIColor.white.withAlphaComponent(0.7)

        b.addSubview(thumb)
        b.addSubview(titleL)
        b.addSubview(timeL)
        NSLayoutConstraint.activate([
            b.widthAnchor.constraint(equalToConstant: 200),
            b.heightAnchor.constraint(equalToConstant: 150),
            thumb.topAnchor.constraint(equalTo: b.topAnchor),
            thumb.leadingAnchor.constraint(equalTo: b.leadingAnchor),
            thumb.trailingAnchor.constraint(equalTo: b.trailingAnchor),
            thumb.heightAnchor.constraint(equalToConstant: 100),
            titleL.topAnchor.constraint(equalTo: thumb.bottomAnchor, constant: 6),
            titleL.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 2),
            titleL.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -2),
            timeL.topAnchor.constraint(equalTo: titleL.bottomAnchor, constant: 1),
            timeL.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 2),
            timeL.bottomAnchor.constraint(lessThanOrEqualTo: b.bottomAnchor)
        ])
        return b
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = isFocused
        let thumb = thumbnailView
        coordinator.addCoordinatedAnimations({
            self.alpha = focused ? 1.0 : 0.5
            self.transform = focused ? CGAffineTransform(scaleX: 1.04, y: 1.04) : .identity
            thumb.layer.borderWidth = focused ? 3 : 0
            thumb.layer.borderColor = UIColor.white.cgColor
        })
    }
}

/// How the iOS transport row (⏮ −10 ⏯ +10 ⏭) fits the width it is given —
/// pure, so the arithmetic is unit-tested without a live player.
///
/// The row is a `UIStackView` held only by its centre-X and bottom, so it takes
/// its intrinsic width. With five buttons that is 434 pt at the ideal 24 pt
/// spacing, wider than an iPhone 17's 402 pt: the episode buttons ran off the
/// screen. Spacing yields first, down to 0 (each button already carries 12 pt
/// of inset on both sides, so glyphs never touch); only if the bare buttons
/// are still too wide — an iPad window in Slide Over — does the whole row
/// scale, which keeps every button proportional and tappable where it is drawn.
struct TransportRowFit: Equatable {
    let spacing: CGFloat
    /// Uniform scale applied to the row; 1 whenever it fits by spacing.
    let scale: CGFloat

    static let idealSpacing: CGFloat = 24
    /// Kept clear of the safe-area edge on each side.
    static let edgeMargin: CGFloat = 16

    /// `availableWidth` is the safe-area width minus both margins. A
    /// non-positive width (a pre-layout pass) leaves the row at its ideal.
    static func fit(buttonWidths: [CGFloat], availableWidth: CGFloat) -> Self {
        let ideal = Self(spacing: idealSpacing, scale: 1)
        guard availableWidth > 0, !buttonWidths.isEmpty else { return ideal }
        let buttons = buttonWidths.reduce(0, +)
        let gaps = CGFloat(buttonWidths.count - 1)
        let spacing = gaps > 0
            ? min(idealSpacing, max(0, (availableWidth - buttons) / gaps))
            : idealSpacing
        let width = buttons + spacing * gaps
        return Self(spacing: spacing, scale: width > availableWidth ? availableWidth / width : 1)
    }
}

/// How far the HUD rows may reach into a ONE-SIDED landscape safe-area inset.
///
/// The iPhone Duo closed, in landscape, reports a ~84 pt inset on ONE side
/// only: the column holding the (hidden, in the player) status bar and, at one
/// end of it, the camera. The camera sits at the corner opposite the column's
/// start (measured on the simulator, 2026-10-07): column on the RIGHT → camera
/// bottom-right; column on the LEFT → camera top-left. Respecting the whole
/// column left the HUD stopping ~84 pt short of the edge. So the row at the far
/// end from the camera may run to the edge, the row near it keeps the margin:
/// - column right: the top row (close + cluster) reaches the edge;
/// - column left: the bottom row (scrub bar + elapsed time) reaches the edge;
/// - the chapter strip, mid-height, reaches it either way.
/// Symmetric insets (notched iPhones), no inset (iPad), and portrait: nothing
/// moves.
struct SideColumnReach: Equatable {
    /// Added to the top row's trailing reach (column on the right).
    let topTrailing: CGFloat
    /// Added to the bottom row's leading reach (column on the left).
    let bottomLeading: CGFloat

    static let none = Self(topTrailing: 0, bottomLeading: 0)

    static func reach(leftInset: CGFloat, rightInset: CGFloat, isLandscape: Bool) -> Self {
        guard isLandscape else { return .none }
        if rightInset > 0, leftInset == 0 { return Self(topTrailing: rightInset, bottomLeading: 0) }
        if leftInset > 0, rightInset == 0 { return Self(topTrailing: 0, bottomLeading: leftInset) }
        return .none
    }
}

/// A label with padding of its own (a bare `UILabel` draws its text edge to
/// edge). Never padded with spaces: UIKit leaves the trailing ones out when it
/// centres, and « Résumé passé » sat to the right in its pill. Not
/// hit-testable, as every `UILabel`: a tap on it falls through to the video
/// like one on the HUD's empty area.
class InsetLabel: UILabel {
    var insets = UIEdgeInsets.zero

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right,
                      height: size.height + insets.top + insets.bottom)
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }
}

/// The live player's « EN DIRECT » badge: a capsule label.
final class LiveBadgeLabel: InsetLabel {
    override init(frame: CGRect) {
        super.init(frame: frame)
        insets = UIEdgeInsets(top: 4, left: 9, bottom: 4, right: 9)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

/// HUD container that lets taps on its own (scrim/empty) area fall through to
/// the video view beneath — which hosts the tap recognizer. Taps that land on
/// an actual control (button / slider / chapter strip) are returned normally,
/// so the controls keep working and the tap-to-toggle never conflicts with
/// them. On tvOS it behaves like a plain `UIView` (focus, not hit-testing).
final class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        #if os(iOS)
        return hit === self ? nil : hit
        #else
        return hit
        #endif
    }
}

#if os(tvOS)
/// The player's option panel: audio tracks, subtitles, speed, audio/subtitle
/// delay. One glass sheet with focusable rows, in place of the system
/// `UIAlertController` action sheet those five pickers used to raise.
///
/// The action sheet was the wrong shape here in three ways. It renders as a
/// system-styled slab that shares nothing with the player's own chrome — the
/// info panel three points away is a `UIVisualEffectView`. It marks the current
/// track by appending a literal `"  ✓"` to the label, which reads as part of
/// the track name. And it is a separate presentation context, so it dimmed the
/// picture behind it and took the Menu button out of the presenter's own peel
/// order, where every other layer of this player is handled.
///
/// A leaf view like `TVScrubBar`: it owns its focus and its layout, and talks
/// to the presenter through closures only.
final class TVOptionPanel: UIView {
    struct Option {
        let title: String
        let isSelected: Bool
        /// SF Symbol drawn at the row's TRAILING edge — a property of the option
        /// itself, independent of selection. (Its one user, the TrueHD « muet
        /// sur Apple » tag, went away on 2026-11-30: TrueHD now plays.)
        var badgeSymbol: String? = nil
        let action: () -> Void
    }

    /// Fired when a row is chosen. The presenter decides whether that closes
    /// the panel — a delay nudge keeps it open and re-renders in place.
    ///
    /// There is no cancel closure and no cancel row: the panel is part of the
    /// player's own Menu peel order now, where the action sheet it replaces was
    /// a separate presentation context that needed its own way out.
    var onSelect: ((Int) -> Void)?

    private let titleLabel = UILabel()
    private let rowStack = UIStackView()
    private let scroll = UIScrollView()

    /// The row the focus engine should land on when the panel appears or is
    /// re-rendered. Preserved across a re-render so a repeated delay nudge does
    /// not throw focus back to the first row on every press.
    private var preferredIndex: Int = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false

        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.isUserInteractionEnabled = false
        addSubview(blur)
        layer.cornerRadius = 20
        clipsToBounds = true

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 30, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        addSubview(titleLabel)

        rowStack.translatesAutoresizingMaskIntoConstraints = false
        rowStack.axis = .vertical
        rowStack.spacing = 4
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(rowStack)
        addSubview(scroll)
        // Faded in by the presenter; without this the panel would snap in at
        // full opacity while only its scrim animated.
        alpha = 0

        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),

            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 40),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -40),

            scroll.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 24),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -40),

            rowStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            rowStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            rowStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            rowStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            rowStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    /// Renders a fresh set of options. Safe to call on an already-visible
    /// panel: that is how a delay nudge updates its running value in the title
    /// without the picker blinking out and back.
    ///
    /// **A re-render keeps the row the user is standing on.** Deriving the
    /// index afresh every time looks harmless but is not: a delay picker's four
    /// nudge rows are all unselected, so "first selected, else 0" sent focus to
    /// −250 ms after a +50 ms press — a second press would then apply the
    /// opposite delta. Only a first render picks the selected row.
    func render(title: String, options: [Option]) {
        let isRerender = !rowStack.arrangedSubviews.isEmpty
        titleLabel.text = title
        // `Option.action` is deliberately not stored: the presenter owns the
        // actions and invokes them by index, so keeping a second copy here
        // would pin a `Track` per audio row for the panel's lifetime.

        if !isRerender {
            preferredIndex = options.firstIndex(where: { $0.isSelected }) ?? 0
        }
        preferredIndex = min(max(preferredIndex, 0), max(options.count - 1, 0))

        rowStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, opt) in options.enumerated() {
            rowStack.addArrangedSubview(makeRow(index: i, option: opt))
        }
    }

    /// The row the panel wants focused. The presenter forwards this from its own
    /// `preferredFocusEnvironments`.
    var preferredRow: UIView? {
        let views = rowStack.arrangedSubviews
        guard !views.isEmpty else { return nil }
        return views[min(max(preferredIndex, 0), views.count - 1)]
    }

    private func makeRow(index: Int, option: Option) -> UIButton {
        var cfg = UIButton.Configuration.plain()
        cfg.title = option.title
        cfg.baseForegroundColor = .white
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 40, bottom: 16, trailing: 40)
        // The selection mark is an IMAGE beside the label, not a "  ✓" glued to
        // the end of it — appended to the string it reads as part of the track's
        // own name, which on a list of language labels is genuinely confusing.
        // Always an image, transparent when unselected, so the selected row's
        // label does not shift sideways relative to its neighbours.
        //
        // The transparency has to be baked INTO the image (`.alwaysOriginal`
        // over a clear tint): a `UIButton.Configuration` paints a template
        // image with `baseForegroundColor`, never with the button's
        // `tintColor`, so the first version — `tintColor = .clear` on the
        // unselected rows — drew a white check on EVERY row, the delay row
        // included, and the picker could not say which track was playing
        // (measured on device 2026-09-04).
        let check = UIImage(systemName: "checkmark")
        cfg.image = option.isSelected
            ? check
            : check?.withTintColor(.clear, renderingMode: .alwaysOriginal)
        cfg.imagePlacement = .leading
        cfg.imagePadding = 16
        cfg.titleAlignment = .leading
        // Room for the trailing badge, so a long track label wraps before it.
        if option.badgeSymbol != nil { cfg.contentInsets.trailing += 48 }
        let button = TVOptionRow(type: .custom)
        button.configuration = cfg
        if let symbol = option.badgeSymbol {
            // Trailing, NOT the leading image slot: that slot is the selection
            // mark, and a badged option can be the one currently selected.
            // Decorative: whoever adds a badge must also put its meaning in the
            // option's title, which is the row's accessibility label (the
            // TrueHD tag did; no option carries a badge since 2026-11-30).
            let badge = UIImageView(image: UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(textStyle: .body)
            ))
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.tintColor = UIColor.white.withAlphaComponent(0.7)
            badge.contentMode = .scaleAspectFit
            badge.isUserInteractionEnabled = false
            badge.isAccessibilityElement = false
            button.addSubview(badge)
            NSLayoutConstraint.activate([
                badge.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -40),
                badge.centerYAnchor.constraint(equalTo: button.centerYAnchor)
            ])
        }
        button.contentHorizontalAlignment = .leading
        button.tag = index
        // The former "  ✓" suffix was at least SPOKEN; a `cfg.image` is not, so
        // selection has to be carried explicitly or VoiceOver loses it.
        button.accessibilityLabel = option.title
        button.accessibilityTraits = option.isSelected ? [.button, .selected] : .button
        button.addTarget(self, action: #selector(rowTapped(_:)), for: .primaryActionTriggered)
        return button
    }

    @objc private func rowTapped(_ sender: UIButton) {
        // Remember where the user was, so a re-render (a delay nudge) comes
        // back under their thumb rather than at the top of the list.
        preferredIndex = sender.tag
        onSelect?(sender.tag)
    }
}

/// A panel row. Focus is the app's row level — an accent-free white wash and no
/// scale, since a row that grows shifts its own label sideways.
private final class TVOptionRow: UIButton {
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations({
            self.backgroundColor = self.isFocused
                ? UIColor.white.withAlphaComponent(0.22)
                : .clear
            self.layer.cornerRadius = 12
        })
    }
}
#endif

#if os(tvOS)
/// The « you finished {series} » card: a scrim over the whole player, a dark
/// blur card on it and one Done button. The presenter owns when it shows, the
/// HUD it hides, the focus and Done's action; the card starts transparent for
/// the presenter to fade in.
final class TVEndOfSeriesCard: UIView {
    let doneButton = UIButton(type: .system)

    init(title: String, subtitle: String, doneTitle: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = UIColor.black.withAlphaComponent(0.75)
        alpha = 0

        let card = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        card.translatesAutoresizingMaskIntoConstraints = false
        card.layer.cornerRadius = 20
        card.clipsToBounds = true

        let icon = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.tintColor = .systemGreen
        icon.contentMode = .scaleAspectFit

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 38, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.text = title

        let subtitleLabel = UILabel()
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = .systemFont(ofSize: 24, weight: .regular)
        subtitleLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0
        subtitleLabel.text = subtitle

        var doneCfg = UIButton.Configuration.filled()
        doneCfg.cornerStyle = .capsule
        doneCfg.baseBackgroundColor = .white
        doneCfg.baseForegroundColor = .black
        doneCfg.title = doneTitle
        doneButton.configuration = doneCfg
        doneButton.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [icon, titleLabel, subtitleLabel, doneButton])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 20
        stack.setCustomSpacing(32, after: subtitleLabel)

        card.contentView.addSubview(stack)
        addSubview(card)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 900),

            icon.widthAnchor.constraint(equalToConstant: 72),
            icon.heightAnchor.constraint(equalToConstant: 72),

            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 56),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -56),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 64),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -64)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    /// Adds the card on top of `host`, edge to edge.
    func pin(to host: UIView) {
        host.addSubview(self)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: host.topAnchor),
            bottomAnchor.constraint(equalTo: host.bottomAnchor),
            leadingAnchor.constraint(equalTo: host.leadingAnchor),
            trailingAnchor.constraint(equalTo: host.trailingAnchor)
        ])
    }
}

/// What a press should DO while the tvOS HUD is hidden. Every case but a zap
/// wakes the HUD; select/Enter also toggles play/pause and left/right also
/// skip ∓N s, so a hidden-HUD remote/keyboard isn't dead. On a channel
/// up/down zap (`zapPrevious` / `zapNext`), left/right only reveal (no
/// timeline to skip in) and select reveals the info bar
/// (`revealWithChannels`); play/pause stays on the remote's own button.
enum HiddenHUDIntent: Equatable, Sendable {
    case playPause, skipBack, skipForward, revealOnly
    case zapPrevious, zapNext, revealWithChannels
}

extension VLCStreamPresenter {
    /// The hidden-HUD mapping, pure so a test can reach it (a test cannot
    /// build a `UIPress`). Deliberately a whitelist — an unrecognized press
    /// returns nil and is ignored, so stray simulator key noise can't un-hide
    /// the HUD a beat before a real Menu press lands (that raced the Menu
    /// peel into an infinite hide/reveal loop). **Matches BOTH Siri-remote
    /// `PressType` AND hardware-keyboard `keyCode`** — keyboard arrows/Enter
    /// arrive only as `key.keyCode` (no arrow `PressType`), which is why they
    /// once did nothing on the simulator. The keyboard's space bar stays
    /// play/pause on a channel too: it is the keyboard's play/pause key.
    /// `livePause`: « En pause » is on screen (`showsLivePause`), and a
    /// select resumes, as the screen asks.
    nonisolated static func hiddenHUDIntent(
        pressType: UIPress.PressType?, keyCode: UIKeyboardHIDUsage?, isLive: Bool, livePause: Bool = false
    ) -> HiddenHUDIntent? {
        enum Input { case select, left, right, up, down }
        var input: Input?
        switch pressType {
        case .select?: input = .select
        case .leftArrow?: input = .left
        case .rightArrow?: input = .right
        case .upArrow?: input = .up
        case .downArrow?: input = .down
        default: break
        }
        if input == nil {
            switch keyCode {
            case .keyboardSpacebar?: return .playPause
            case .keyboardReturnOrEnter?, .keypadEnter?: input = .select
            case .keyboardLeftArrow?: input = .left
            case .keyboardRightArrow?: input = .right
            case .keyboardUpArrow?: input = .up
            case .keyboardDownArrow?: input = .down
            default: return nil
            }
        }
        switch input {
        case .select?: return isLive && !livePause ? .revealWithChannels : .playPause
        case .left?: return isLive ? .revealOnly : .skipBack
        case .right?: return isLive ? .revealOnly : .skipForward
        case .up?: return isLive ? .zapPrevious : .revealOnly
        case .down?: return isLive ? .zapNext : .revealOnly
        case nil: return nil
        }
    }
}

/// Who takes a remote (or hardware keyboard) press the presenter's
/// `pressesBegan` receives: the priority ladder alone, pure so a test can
/// reach it (a test cannot build a `UIPress`). The presenter reads the state
/// and carries the route out.
enum TVPressRouting {
    struct Press: Equatable {
        var type: UIPress.PressType?
        var keyCode: UIKeyboardHIDUsage?

        /// The remote's click, or Enter on a hardware keyboard (the simulator).
        var isSelect: Bool {
            type == .select || keyCode == .keyboardReturnOrEnter || keyCode == .keypadEnter
        }
        var isMenu: Bool { type == .menu || keyCode == .keyboardEscape }
        var isUp: Bool { type == .upArrow || keyCode == .keyboardUpArrow }
    }

    struct State: Equatable {
        /// An alert (any presented controller) is up over the player.
        var alertUp = false
        /// The end-of-series card or the option panel is up.
        var overlayUp = false
        var infoPanelUp = false
        /// The next-up card is showing. `alpha > 0` as well as `!isHidden`:
        /// `hide()` flips `isHidden` only in its animation completion, and the
        /// skip button asks for focus the instant the card starts fading — the
        /// model `alpha` is already 0 then.
        var nextUpCardUp = false
        var skipButtonFocused = false
        /// `controlsContainer.alpha == 0`, the visual truth.
        var hudHidden = false
        var isLive = false
        /// « En pause » is on screen over a released channel
        /// (`showsLivePause`): with the HUD hidden, a select resumes.
        var livePause = false
        /// A channel's « Chaînes » strip is closed and the control bar holds
        /// the focus.
        var canReopenChannelStrip = false
    }

    enum Route: Equatable {
        /// Up the responder chain, untouched.
        case passOn
        case menu
        case playPause
        /// Toggles without raising the HUD: the info panel is up, and the HUD
        /// would show behind it, out of the focus engine's reach.
        case playPauseUnderInfoPanel
        case hiddenHUD(HiddenHUDIntent)
        /// Dropped: neither acted on nor passed on.
        case ignore
        case reopenChannelStrip
        /// HUD up: passed on, and any press keeps the HUD up.
        case keepHUDAlive
    }

    static func route(_ presses: [Press], _ state: State) -> Route {
        // An alert is up over the player (« Quitter la séance ? », « La chaîne
        // ne répond plus », « Lecture impossible »…). A presented controller's
        // next responder is the controller that presented it, so a press the
        // alert does not consume still bubbles here — the remote's arrows and
        // Menu, a keyboard's Return. Stand down entirely, and pass it on:
        // passed on, Menu reaches the alert's cancel action and a keyboard
        // Return its focused button (both measured). Swallowed here, Return
        // revealed the HUD behind « La chaîne ne répond plus » instead of
        // pressing « Réessayer », and Menu ran the peel's bare-video branch,
        // whose `dismiss` took the alert away without its action and left a
        // black player (Apple TV simulator, 2026-11-28).
        if state.alertUp { return .passOn }
        // Menu (or keyboard Escape on the simulator) → peel one layer. Handled
        // HERE too (not only via the recognizer): when the HUD is hidden no
        // control is focused, so `pressesBegan` is the path that fires. Routing
        // through the shared, debounced `handleMenu` guarantees "hidden + Menu →
        // quit" and stops the press from reaching the wake path below.
        if presses.contains(where: \.isMenu) { return .menu }
        // The end-of-series card owns the screen, and this guard must precede
        // the play/pause branch below: that branch calls `revealControls()`,
        // which raises the HUD to full alpha BEHIND the 0.75 scrim while
        // `preferredFocusEnvironments` still answers with the card's Done
        // button — a transport visible, dimmed and unreachable. It also made
        // the NEXT Menu press see `alpha > 0` and merely hide the HUD, so
        // leaving took two presses. Without the guard a left/right press would
        // additionally seek an episode that has already ended.
        if state.overlayUp { return .passOn }
        if presses.contains(where: { $0.type == .playPause }) {
            return state.infoPanelUp ? .playPauseUnderInfoPanel : .playPause
        }
        // The info panel (or a visible next-up card over bare video) owns the
        // focus engine — let presses flow to its buttons instead of treating
        // them as "reveal the HUD".
        if state.infoPanelUp { return .passOn }
        if state.nextUpCardUp, state.hudHidden { return .passOn }
        // Same for « Passer l'intro / le générique »: the one control that takes
        // focus over bare video (`updateSkipButton` → `setNeedsFocusUpdate`), so
        // a select there is aimed at IT. The wake branch below read it as
        // play/pause and revealed the HUD, which hands focus to `tvScrub` before
        // the button's `pressesEnded` — so the button never fired: the film
        // paused under a HUD instead of skipping (reported on Apple TV
        // 2026-09-18). Select only: left/right keep their ∓N s skip.
        if state.skipButtonFocused, state.hudHidden, presses.contains(where: \.isSelect) { return .passOn }
        if state.hudHidden {
            // HUD hidden: a recognized press performs its action AND wakes the
            // HUD — select/Enter toggles play/pause, left/right skip ∓N s, arrows
            // up/down just reveal; on a channel up/down zap (HUD left hidden),
            // left/right only reveal and select reveals the info bar.
            // Unrecognized presses are ignored (see `hiddenHUDIntent`) so they
            // can't reveal the HUD ahead of a Menu dismiss. `revealControls()`
            // then moves focus into the HUD (`tvScrub` — a channel's too, its
            // timeshift bar), so the NEXT press routes normally.
            return presses.lazy.compactMap {
                VLCStreamPresenter.hiddenHUDIntent(pressType: $0.type, keyCode: $0.keyCode,
                                                   isLive: state.isLive, livePause: state.livePause)
            }.first.map(Route.hiddenHUD) ?? .ignore
        }
        // A channel's HUD with the strip closed (after a pick, a Down, Menu):
        // Up from the control bar brings the strip back, on the current
        // channel. Nothing is focusable above the bar on a channel, so the
        // focus engine would do nothing. A film never comes here (its scrub
        // bar is above the bar).
        if state.isLive, state.canReopenChannelStrip, presses.contains(where: \.isUp) { return .reopenChannelStrip }
        return .keepHUDAlive
    }
}

extension TVPressRouting.Press {
    @MainActor init(_ press: UIPress) { self.init(type: press.type, keyCode: press.key?.keyCode) }
}
#endif
