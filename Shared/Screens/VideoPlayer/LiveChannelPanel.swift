import SwiftUI
import UIKit
import CinemaxKit

// MARK: - Pure models (shared by the iOS panel and the tvOS strip)

/// One channel as the « Chaînes » panel draws it — pure, so what a row says
/// (and what VoiceOver reads) is unit-tested without a player. Locked by
/// `LiveChannelPanelTests`.
struct LiveChannelRow: Equatable, Identifiable, Sendable {
    let id: String
    let number: String?
    let name: String
    /// Drawn in place of a logo the channel does not have: « CP » for
    /// « Ciné Premier », the first two letters of a one-word name.
    let initials: String
    /// What is on now; nil without a guide or once the programme has ended
    /// (`LivePlaybackPolicy.programmeTitle`).
    let programme: String?
    /// 0…1 through the programme; nil whenever `programme` is.
    let progress: Double?
    let isCurrent: Bool

    init(channel: LiveChannel, currentId: String, now: Date) {
        id = channel.id
        let trimmedNumber = channel.number?.trimmingCharacters(in: .whitespaces)
        number = (trimmedNumber?.isEmpty ?? true) ? nil : trimmedNumber
        name = channel.name
        initials = Self.initials(of: channel.name)
        let programme = LivePlaybackPolicy.programmeTitle(channel.programTitle, end: channel.programEnd, now: now)
        self.programme = programme
        progress = programme == nil ? nil
            : LivePlaybackPolicy.programProgress(start: channel.programStart, end: channel.programEnd, now: now)
        isCurrent = channel.id == currentId
    }

    /// « chaîne, programme », spoken without the « · »: « Chaîne 2, Ciné
    /// Premier, Tears of Steel » (`numberedFormat` = `player.live.channels.row.a11y`).
    func accessibilityLabel(numberedFormat: String) -> String {
        let spokenName = number.map { String(format: numberedFormat, $0, name) } ?? name
        return [spokenName, programme].compactMap { $0 }.joined(separator: ", ")
    }

    /// Two letters — or the first letter and the WHOLE number of a numbered
    /// name, up to 4 digits (« C100 », « F24 »: one digit made « Chaîne 1 »,
    /// 10 and 100 all « C1 », recette 16/12). Every badge drawing them
    /// shrinks to fit (`minimumScaleFactor`).
    static func initials(of name: String) -> String {
        let words = name.split { !$0.isLetter && !$0.isNumber }
        guard let first = words.first else { return "" }
        if words.count == 1 { return String(first.prefix(2)).uppercased() }
        let second = words[1]
        if second.count <= 4, second.allSatisfy(\.isWholeNumber) {
            return (String(first.prefix(1)) + second).uppercased()
        }
        return (String(first.prefix(1)) + String(second.prefix(1))).uppercased()
    }
}

/// What a pick in the panel / strip does: the channel already headed to
/// only closes it; any other is a zap, through the same entry as previous /
/// next. Pure, locked by `LiveChannelPanelTests`.
enum LiveChannelPick: Sendable {
    case closeOnly
    case zap(EpisodeRef)

    static func decide(_ picked: LiveChannel, headingId: String) -> Self {
        picked.id == headingId
            ? .closeOnly
            : .zap(EpisodeRef(id: picked.id, title: LiveChannelNavigation.title(for: picked)))
    }
}

/// What the panel shows: the list, or — before the first read has landed,
/// or when the server answered with no channel — a state that says so.
/// Never a blank sheet.
enum LiveChannelPanelPhase: Equatable, Sendable {
    case loading, empty, list

    static func phase(channelCount: Int, hasLoaded: Bool) -> Self {
        if channelCount > 0 { return .list }
        return hasLoaded ? .empty : .loading
    }
}

/// The table-mode film bar's two lines for a CHANNEL: its name as the title,
/// « number · programme » beneath — the owner's « a short label rather than
/// truncation », where « 2 · Ban… » was cut. Just the number without a
/// programme, just the programme without a number; the zap's own title while
/// the list does not know the channel yet. Films and episodes never come here.
struct LiveDeckTitle: Equatable, Sendable {
    let title: String
    let subtitle: String?

    static func compose(channel: LiveChannel?, programme: String?, fallbackTitle: String) -> Self {
        let programme = programme.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        guard let channel, !channel.name.trimmingCharacters(in: .whitespaces).isEmpty else {
            return Self(title: fallbackTitle, subtitle: programme)
        }
        let number = channel.number?.trimmingCharacters(in: .whitespaces)
        let parts = [number?.isEmpty == false ? number : nil, programme].compactMap { $0 }
        return Self(title: channel.name, subtitle: parts.isEmpty ? nil : parts.joined(separator: " · "))
    }
}

/// The localized words of the panel and the strip, read once from the
/// player's `LocalizationManager` (a hosted SwiftUI view inherits no app
/// environment, so nothing here may reach for one).
struct LiveChannelPanelStrings: Sendable {
    let title: String
    let close: String
    let loading: String
    let empty: String
    let emptyDetail: String
    let onAir: String
    /// « Chaîne %1$@, %2$@ » — a row's spoken name (`LiveChannelRow.accessibilityLabel`).
    let numberedRow: String

    init(localize: (String) -> String) {
        title = localize("player.live.channels")
        close = localize("player.live.channels.close")
        loading = localize("player.live.channels.loading")
        empty = localize("player.live.channels.empty")
        emptyDetail = localize("player.live.channels.empty.detail")
        onAir = localize("player.live.channels.onAir")
        numberedRow = localize("player.live.channels.row.a11y")
    }
}

#if os(iOS)
/// Where a channel's title goes in the regular iOS HUD — pure, locked by
/// `LiveChannelPanelTests`. Beside the six-icon cluster of a portrait iPhone
/// there is room for about seven letters (« Ba… »), so in a narrow window the
/// title block goes UNDER the cluster, at full width. A film keeps its place
/// (its title is not the channel's « name + number · programme » pair), unless
/// the iPad's window buttons already fill the room it had there (A35).
enum LiveTitlePlacement {
    /// Narrower than this (every iPhone in portrait, an iPad in Slide Over),
    /// the cluster leaves no room beside it.
    static let narrowWidth: CGFloat = 500

    static func stacksBelowCluster(isLive: Bool, viewWidth: CGFloat, windowControlsInset: CGFloat = 0) -> Bool {
        (isLive || windowControlsInset > 0) && viewWidth > 0 && viewWidth < narrowWidth
    }
}

/// Where the iOS panel sits — pure, locked by `LiveChannelPanelTests`.
enum LiveChannelPanelPlacement: Equatable, Sendable {
    /// Over the picture's right side: iPhone in landscape, iPad.
    case trailing
    /// The lower part of the screen: iPhone in portrait (the sheet shape of
    /// the player's other pickers, kept inside the player's own view so an
    /// alert raised meanwhile can still be presented).
    case bottomSheet
    /// Table mode: over the deck, i.e. the lower half.
    case lowerHalf

    static func placement(tabletop: Bool, regularWidth: Bool, viewSize: CGSize) -> Self {
        if tabletop { return .lowerHalf }
        if regularWidth || viewSize.width > viewSize.height { return .trailing }
        return .bottomSheet
    }
}

// MARK: - iOS panel

/// The « Chaînes » panel of the live player (iOS): every channel with what is
/// on, the current one marked with the accent; picking one zaps. Hosted by
/// `VLCStreamPresenter` in a `UIHostingController` over the picture — always
/// dark, like the rest of the player.
struct LiveChannelPanel: View {
    let channels: [LiveChannel]
    let currentId: String
    let onPick: (LiveChannel) -> Void
    var hasLoaded = true
    var accent: Color = .white
    var strings = LiveChannelPanelStrings { $0 }
    /// The logo of a channel that has one (`ImageURLBuilder`, tagged).
    var logoURL: (LiveChannel) -> URL? = { _ in nil }
    var onClose: () -> Void = {}

    private var phase: LiveChannelPanelPhase {
        .phase(channelCount: channels.count, hasLoaded: hasLoaded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            switch phase {
            case .loading: loadingState
            case .empty: emptyState
            case .list: list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .glassPanel(cornerRadius: CinemaRadius.extraLarge)
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        HStack {
            Text(strings.title)
                .font(CinemaFont.dynamicSystem(20, weight: .bold, relativeTo: .title3))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: CinemaSpacing.spacing2)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(CinemaFont.label(.small).weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.white.opacity(0.12)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.close)
        }
        .padding(.leading, CinemaSpacing.spacing4)
        .padding(.trailing, CinemaSpacing.spacing2)
        .padding(.top, CinemaSpacing.spacing2)
        .padding(.bottom, CinemaSpacing.spacing1)
    }

    private var loadingState: some View {
        VStack(spacing: CinemaSpacing.spacing3) {
            ProgressView().tint(.white)
            Text(strings.loading)
                .font(CinemaFont.dynamicLabel(.medium))
                .foregroundStyle(Color.white.opacity(0.75))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var emptyState: some View {
        EmptyStateView(systemImage: "tv", title: strings.empty, subtitle: strings.emptyDetail)
            .padding(CinemaSpacing.spacing4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Every visible row reads the same clock; a programme's bar
                // moves on while the panel stays open.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    LazyVStack(spacing: CinemaSpacing.spacing1) {
                        ForEach(channels, id: \.id) { channel in
                            let row = LiveChannelRow(channel: channel, currentId: currentId, now: context.date)
                            Button { onPick(channel) } label: {
                                LiveChannelRowView(row: row, logoURL: logoURL(channel),
                                                   accent: accent, onAir: strings.onAir)
                            }
                            .buttonStyle(.plain)
                            .id(channel.id)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(row.accessibilityLabel(numberedFormat: strings.numberedRow))
                            .accessibilityValue(row.isCurrent ? strings.onAir : "")
                            .accessibilityAddTraits(row.isCurrent ? [.isButton, .isSelected] : .isButton)
                        }
                    }
                    .padding(.horizontal, CinemaSpacing.spacing2)
                    .padding(.bottom, CinemaSpacing.spacing3)
                }
            }
            .onAppear { proxy.scrollTo(currentId, anchor: .center) }
            .onChange(of: currentId) { _, id in
                withAnimation(CinemaMotion.gated(CinemaMotion.imageFade, enabled: MotionEffects.isEnabledNow)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }
}

/// One row: number, logo (or initials), name, programme, progress.
private struct LiveChannelRowView: View {
    let row: LiveChannelRow
    let logoURL: URL?
    let accent: Color
    let onAir: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// At the accessibility sizes the text wraps rather than truncates, and
    /// « À l'écran » goes under the name instead of squeezing it.
    private var isLarge: Bool { dynamicTypeSize.isAccessibilitySize }
    private var lineLimit: Int { isLarge ? 3 : 1 }

    var body: some View {
        HStack(spacing: CinemaSpacing.spacing3) {
            logo
            VStack(alignment: .leading, spacing: 3) {
                // « À l'écran » beside the name when both fit, else under it —
                // never a truncated name (« Banc Dir… » in the 320 pt
                // landscape panel), and always under it at the accessibility sizes.
                if row.isCurrent {
                    if isLarge {
                        nameLine
                        onAirLabel
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: CinemaSpacing.spacing2) {
                                nameLine.fixedSize()
                                Spacer(minLength: CinemaSpacing.spacing1)
                                onAirLabel.fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                nameLine
                                onAirLabel
                            }
                        }
                    }
                } else {
                    nameLine
                }
                if let programme = row.programme {
                    Text(programme)
                        .font(CinemaFont.dynamicLabel(.small))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(lineLimit)
                }
                if let progress = row.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(row.isCurrent ? accent : .white)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, CinemaSpacing.spacing3)
        .padding(.vertical, CinemaSpacing.spacing2)
        .background(
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .fill(row.isCurrent ? accent.opacity(0.22) : Color.white.opacity(0.0001))
        )
        .contentShape(Rectangle())
    }

    private var nameLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: CinemaSpacing.spacing2) {
            if let number = row.number {
                // White, never the accent: small accent text on the
                // accent-tinted row fell under 4.5:1 for several accents.
                Text(number)
                    .font(CinemaFont.dynamicLabel(.medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(row.isCurrent ? 1 : 0.6))
            }
            Text(row.name)
                .font(CinemaFont.dynamicLabel(.large))
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .lineLimit(lineLimit)
        }
    }

    private var onAirLabel: some View {
        Text(onAir)
            .font(CinemaFont.dynamicLabel(.small))
            .fontWeight(.bold)
            .foregroundStyle(.white)
            .lineLimit(lineLimit)
            .layoutPriority(1)
    }

    private var logo: some View {
        RoundedRectangle(cornerRadius: CinemaRadius.medium)
            .fill(Color.white.opacity(0.12))
            .frame(width: 44, height: 44)
            .overlay {
                if let logoURL {
                    CinemaLazyImage(url: logoURL, fallbackIcon: nil, fallbackBackground: .clear, contentMode: .fit)
                        .padding(4)
                } else {
                    Text(row.initials)
                        .font(CinemaFont.label(.medium).weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.medium))
            .accessibilityHidden(true)
    }
}
#endif

#if os(tvOS)
// MARK: - tvOS strip

/// The « Chaînes » strip of the Apple TV live HUD: one focusable card per
/// channel, in a row above the control bar. UIKit, like the chapter strip and
/// `TVOptionPanel` beside it, because focus must START on the current channel
/// — the presenter names that card in its own `preferredFocusEnvironments`,
/// which a SwiftUI-hosted list cannot be made to honour reliably (see the
/// top-leading pick RULE in `Shared/DesignSystem/CLAUDE.md`).
///
/// Built for a server with hundreds of channels: ONE blur for the whole strip
/// (the cards are plain tinted fills on it), and logos fetched only for the
/// cards near the one in focus (`logoReach` on each side), the others
/// cancelled — never one image request per channel at opening, competing with
/// the live stream on the same server.
final class TVLiveChannelStrip: UIView {
    /// A card was chosen (its channel id).
    var onPick: ((String) -> Void)?

    private let ground = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private(set) var cards: [TVLiveChannelCard] = []
    /// The card the viewer last stood on (`VLCStreamPresenter.didUpdateFocus`).
    weak var lastFocusedCard: TVLiveChannelCard?
    /// Where each channel's logo is, by channel id (from the last render).
    private var logos: [String: (url: URL, token: String?)] = [:]

    static let cardSize = CGSize(width: 340, height: 196)
    static let height: CGFloat = 236
    /// Logos are fetched for the cards within this many places of the focused
    /// (else the current) one; a 1920 pt row shows five.
    static let logoReach = 6

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        ground.translatesAutoresizingMaskIntoConstraints = false
        ground.isUserInteractionEnabled = false
        ground.layer.cornerRadius = 28
        ground.clipsToBounds = true
        addSubview(ground)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.clipsToBounds = false
        // Room for the first / last card's growth and ring (chapter strip).
        scroll.contentInset = UIEdgeInsets(top: 0, left: 48, bottom: 0, right: 48)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 32
        scroll.addSubview(stack)
        addSubview(scroll)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 28, weight: .medium)
        statusLabel.textColor = UIColor.white.withAlphaComponent(0.8)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 2
        addSubview(statusLabel)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = .white
        spinner.hidesWhenStopped = true
        addSubview(spinner)
        // A list for VoiceOver, named by the panel title (`render`).
        accessibilityContainerType = .list

        NSLayoutConstraint.activate([
            ground.topAnchor.constraint(equalTo: topAnchor),
            ground.bottomAnchor.constraint(equalTo: bottomAnchor),
            ground.leadingAnchor.constraint(equalTo: leadingAnchor),
            ground.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 48),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -48)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    /// The card focus should start on: the current channel, else the first.
    var currentCard: TVLiveChannelCard? { cards.first { $0.isCurrent } ?? cards.first }
    var focusedCard: TVLiveChannelCard? { cards.first { $0.isFocused } }

    /// Renders the rows. The same channels in the same order are updated IN
    /// PLACE, so the card the viewer stands on keeps its focus through a
    /// reload or a zap; anything else rebuilds the row.
    func render(rows: [LiveChannelRow], phase: LiveChannelPanelPhase, strings: LiveChannelPanelStrings,
                accent: UIColor, logos: [String: (url: URL, token: String?)]) {
        accessibilityLabel = strings.title
        spinner.isHidden = phase != .loading
        if phase == .loading { spinner.startAnimating() } else { spinner.stopAnimating() }
        statusLabel.isHidden = phase == .list
        statusLabel.text = phase == .loading ? strings.loading : (phase == .empty ? strings.empty : nil)
        scroll.isHidden = phase != .list
        self.logos = logos
        if cards.map(\.channelId) != rows.map(\.id) {
            cards.forEach { $0.removeFromSuperview() }
            cards = rows.map { row in
                let card = TVLiveChannelCard(channelId: row.id)
                card.addTarget(self, action: #selector(cardChosen(_:)), for: .primaryActionTriggered)
                stack.addArrangedSubview(card)
                return card
            }
        }
        for (card, row) in zip(cards, rows) {
            card.apply(row: row, strings: strings, accent: accent)
        }
        loadLogos(around: focusedCard ?? currentCard)
    }

    /// Fetches the logos of the cards within `logoReach` of `card`, cancels
    /// the others (they fetch again when focus comes near).
    func loadLogos(around card: TVLiveChannelCard?) {
        guard let card, let center = cards.firstIndex(where: { $0 === card }) else { return }
        for (index, each) in cards.enumerated() {
            if abs(index - center) <= Self.logoReach {
                each.loadLogo(logos[each.channelId])
            } else {
                each.cancelLogo()
            }
        }
    }

    @objc private func cardChosen(_ sender: TVLiveChannelCard) {
        onPick?(sender.channelId)
    }
}

/// One channel of the strip — card-level focus (`CinemaTVFocus`): accent
/// ring, accent halo, 1.06 growth. A tinted fill on the strip's one blur.
final class TVLiveChannelCard: UIButton {
    let channelId: String
    private(set) var isCurrent = false
    private let fill = UIView()
    private let logoTile = UIView()
    private let logoView = UIImageView()
    private let initialsLabel = UILabel()
    private let onAirLabel = UILabel()
    private let numberLabel = UILabel()
    private let nameLabel = UILabel()
    private let programmeLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private var accent: UIColor = .white
    private var logoKey: URL?
    private var logoTask: Task<Void, Never>?

    init(channelId: String) {
        self.channelId = channelId
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = 18
        for view in [fill, logoTile, logoView, initialsLabel, onAirLabel,
                     numberLabel, nameLabel, programmeLabel, progressView] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isUserInteractionEnabled = false
        }
        fill.layer.cornerRadius = 18
        addSubview(fill)
        logoTile.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        logoTile.layer.cornerRadius = 12
        logoTile.clipsToBounds = true
        addSubview(logoTile)
        logoView.contentMode = .scaleAspectFit
        logoTile.addSubview(logoView)
        initialsLabel.font = .systemFont(ofSize: 26, weight: .bold)
        initialsLabel.textColor = .white
        initialsLabel.textAlignment = .center
        // « C1000 » shrinks to the tile rather than spilling out of it.
        initialsLabel.adjustsFontSizeToFitWidth = true
        initialsLabel.minimumScaleFactor = 0.5
        logoTile.addSubview(initialsLabel)
        // White, like the number: small accent text on the accent-tinted card
        // does not hold 4.5:1 for every accent; the tint and the bar carry it.
        onAirLabel.font = .systemFont(ofSize: 20, weight: .bold)
        onAirLabel.textColor = .white
        addSubview(onAirLabel)
        numberLabel.font = .monospacedDigitSystemFont(ofSize: 24, weight: .medium)
        numberLabel.setContentHuggingPriority(.required, for: .horizontal)
        numberLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(numberLabel)
        nameLabel.font = .systemFont(ofSize: 28, weight: .semibold)
        nameLabel.textColor = .white
        nameLabel.lineBreakMode = .byTruncatingTail
        addSubview(nameLabel)
        programmeLabel.font = .systemFont(ofSize: 22, weight: .medium)
        programmeLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        programmeLabel.lineBreakMode = .byTruncatingTail
        addSubview(programmeLabel)
        progressView.trackTintColor = UIColor.white.withAlphaComponent(0.25)
        addSubview(progressView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: TVLiveChannelStrip.cardSize.width),
            heightAnchor.constraint(equalToConstant: TVLiveChannelStrip.cardSize.height),
            fill.topAnchor.constraint(equalTo: topAnchor),
            fill.bottomAnchor.constraint(equalTo: bottomAnchor),
            fill.leadingAnchor.constraint(equalTo: leadingAnchor),
            fill.trailingAnchor.constraint(equalTo: trailingAnchor),

            logoTile.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            logoTile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            logoTile.widthAnchor.constraint(equalToConstant: 64),
            logoTile.heightAnchor.constraint(equalToConstant: 64),
            logoView.topAnchor.constraint(equalTo: logoTile.topAnchor, constant: 6),
            logoView.bottomAnchor.constraint(equalTo: logoTile.bottomAnchor, constant: -6),
            logoView.leadingAnchor.constraint(equalTo: logoTile.leadingAnchor, constant: 6),
            logoView.trailingAnchor.constraint(equalTo: logoTile.trailingAnchor, constant: -6),
            initialsLabel.centerXAnchor.constraint(equalTo: logoTile.centerXAnchor),
            initialsLabel.centerYAnchor.constraint(equalTo: logoTile.centerYAnchor),
            initialsLabel.widthAnchor.constraint(lessThanOrEqualTo: logoTile.widthAnchor, constant: -12),
            onAirLabel.topAnchor.constraint(equalTo: logoTile.topAnchor),
            onAirLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            onAirLabel.leadingAnchor.constraint(greaterThanOrEqualTo: logoTile.trailingAnchor, constant: 12),

            numberLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            numberLabel.firstBaselineAnchor.constraint(equalTo: nameLabel.firstBaselineAnchor),
            nameLabel.topAnchor.constraint(equalTo: logoTile.bottomAnchor, constant: 14),
            nameLabel.leadingAnchor.constraint(equalTo: numberLabel.trailingAnchor, constant: 10),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            programmeLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 4),
            programmeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            programmeLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            progressView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            progressView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            progressView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    deinit { logoTask?.cancel() }

    func apply(row: LiveChannelRow, strings: LiveChannelPanelStrings, accent: UIColor) {
        isCurrent = row.isCurrent
        self.accent = accent
        fill.backgroundColor = row.isCurrent ? accent.withAlphaComponent(0.25) : UIColor.white.withAlphaComponent(0.08)
        onAirLabel.text = row.isCurrent ? strings.onAir.uppercased() : nil
        numberLabel.text = row.number
        numberLabel.textColor = UIColor.white.withAlphaComponent(row.isCurrent ? 1 : 0.6)
        nameLabel.text = row.name
        programmeLabel.text = row.programme
        progressView.isHidden = row.progress == nil
        progressView.setProgress(Float(row.progress ?? 0), animated: false)
        progressView.progressTintColor = row.isCurrent ? accent : .white
        initialsLabel.text = row.initials
        accessibilityLabel = row.accessibilityLabel(numberedFormat: strings.numberedRow)
        accessibilityValue = row.isCurrent ? strings.onAir : nil
        accessibilityTraits = row.isCurrent ? [.button, .selected] : .button
        if isFocused { applyFocus(true) }
    }

    /// The channel's Primary image through the shared authenticated fetch
    /// (Nuke's disk cache), like the HUD's own logo; the initials until then,
    /// and for good without one. Asked by the strip for the cards near focus.
    func loadLogo(_ logo: (url: URL, token: String?)?) {
        guard logo?.url != logoKey else { return }
        cancelLogo()
        logoKey = logo?.url
        guard let logo else { return }
        let key = logo.url
        logoTask = Task { [weak self] in
            guard let data = await AuthenticatedImageFetch.data(from: logo.url, token: logo.token),
                  let image = UIImage(data: data), !Task.isCancelled,
                  let self, self.logoKey == key else { return }
            self.logoView.image = image
            self.initialsLabel.isHidden = true
        }
    }

    /// Far from focus: no fetch in flight, the initials back (a later
    /// `loadLogo` re-reads the image from Nuke's cache).
    func cancelLogo() {
        logoTask?.cancel()
        logoTask = nil
        logoKey = nil
        logoView.image = nil
        initialsLabel.isHidden = false
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = isFocused
        coordinator.addCoordinatedAnimations({ self.applyFocus(focused) })
    }

    private func applyFocus(_ focused: Bool) {
        transform = focused ? CGAffineTransform(scaleX: CinemaTVFocus.cardScale, y: CinemaTVFocus.cardScale) : .identity
        layer.borderWidth = focused ? CinemaTVFocus.cardRingWidth : 0
        layer.borderColor = accent.cgColor
        layer.shadowColor = accent.cgColor
        layer.shadowRadius = CinemaTVFocus.haloRadius
        layer.shadowOpacity = focused ? Float(CinemaTVFocus.haloOpacity) : 0
        layer.shadowOffset = .zero
    }
}
#endif
