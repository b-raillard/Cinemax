import UIKit
import CinemaxKit
import JellyfinAPI

// « Épisodes » in the Apple TV player: a row of episode cards over the film,
// season pills above it. The decisions and the loading are pure of any view
// (both platforms compile and test them); only `TVEpisodePanel` is tvOS.

// MARK: - Pure decisions (locked by `EpisodePanelTests`)

/// The episode on screen, as the panel needs it. Its existence IS the
/// button's: read from the item the negotiation already fetched
/// (`PlaybackInfo.item`), so it costs no request, and nil for a film, a
/// channel, or a playback that never negotiated.
struct EpisodePanelTarget: Equatable, Sendable {
    let episodeId: String
    let seriesId: String
    let seasonId: String?
    let seasonNumber: Int?

    init?(item: BaseItemDto?, isLive: Bool) {
        guard !isLive, let item, item.type == .episode, let id = item.id, let series = item.seriesID else { return nil }
        episodeId = id
        seriesId = series
        seasonId = item.seasonID
        seasonNumber = item.parentIndexNumber
    }
}

struct EpisodePanelSeason: Equatable, Sendable {
    let id: String
    /// The server's own name (« Saison 2 », « Épisodes spéciaux »), as on the fiche.
    let name: String?
    let number: Int?
}

/// One card. The summary is left out on purpose (owner, 28/12): a list read
/// over the film must not give the story away.
struct EpisodePanelRow: Equatable, Identifiable, Sendable {
    enum Detail: Equatable, Sendable {
        case current
        case remaining(minutes: Int)
        case runtime(minutes: Int)
    }

    let id: String
    /// The bare name — the player's title once picked, as previous / next give it.
    let title: String
    let number: Int?
    let lastNumber: Int?
    let detail: Detail?
    /// Where a pick opens the episode; nil: from the beginning.
    let resumeSeconds: Double?
    /// 0…1; nil: no bar.
    let progress: Double?
    let isWatched: Bool
    let imageTag: String?
    /// The series' backdrop, drawn in place of the photo when spoilers are
    /// hidden (`imageURL`).
    let seriesBackdrop: SeriesBackdrop?

    struct SeriesBackdrop: Equatable, Sendable {
        let itemId: String
        let tag: String
    }

    var isCurrent: Bool { detail == .current }

    /// nil for what cannot be played: no id, or a missing (virtual) episode.
    /// `playhead` (0…1) is the film's own position: what the server knows of
    /// the episode on screen is as old as its last report.
    init?(episode: BaseItemDto, currentId: String, playhead: Double?) {
        guard let id = episode.id, episode.locationType != .virtual else { return nil }
        self.id = id
        title = episode.name ?? ""
        number = episode.indexNumber
        lastNumber = episode.indexNumberEnd
        isWatched = episode.userData?.isPlayed ?? false
        imageTag = episode.primaryImageTagValue
        seriesBackdrop = episode.parentBackdropItemID.flatMap { itemId in
            episode.parentBackdropImageTags?.first.map { SeriesBackdrop(itemId: itemId, tag: $0) }
        }
        let total = episode.runTimeTicks ?? 0
        let position = episode.userData?.playbackPositionTicks ?? 0
        resumeSeconds = CardPlayTargetResolver.resumeSeconds(positionTicks: position)
        if id == currentId {
            detail = .current
            progress = playhead.map { min(1, max(0, $0)) }
        } else if CardPlayTargetResolver.isResumable(positionTicks: position), total > position {
            detail = .remaining(minutes: max(1, (total - position).jellyfinMinutes))
            progress = Double(position) / Double(total)
        } else {
            detail = total.jellyfinMinutes > 0 ? .runtime(minutes: total.jellyfinMinutes) : nil
            progress = nil
        }
    }

    /// The card's picture: the photo, or the series' backdrop for an episode
    /// not watched yet when spoilers are hidden.
    func imageURL(_ builder: ImageURLBuilder, hidesSpoilers: Bool) -> URL? {
        guard EpisodeSpoilers.hides(type: .episode, isPlayed: isWatched, enabled: hidesSpoilers) else {
            return imageTag.map { builder.imageURL(itemId: id, imageType: .primary, maxWidth: 640, tag: $0) }
        }
        return seriesBackdrop.map { builder.imageURL(itemId: $0.itemId, imageType: .backdrop, maxWidth: 640, tag: $0.tag) }
    }

    /// « 3. Sintel », « 3-4. Sintel » for a double episode, the name alone
    /// without a number, « Épisode 3 » (`unnamedFormat`) without a name.
    func caption(unnamedFormat: String) -> String {
        let name = title.trimmingCharacters(in: .whitespaces)
        guard let number else { return name }
        if name.isEmpty { return String(format: unnamedFormat, number) }
        if let lastNumber, lastNumber > number { return "\(number)-\(lastNumber). \(name)" }
        return "\(number). \(name)"
    }
}

enum EpisodePanelPhase: Equatable, Sendable {
    case loading, failed, empty, list
}

/// What a card does: the episode on screen only closes the panel; another one
/// opens at its resume point, with the navigation around ITS place.
enum EpisodePanelPick {
    case closeOnly
    case play(EpisodeRef, EpisodeNavigator, startSeconds: Double?)

    /// The navigator the player holds is kept while it knows the episode (a
    /// collection keeps its own order). Else — another chain (the specials), a
    /// season-only list, no navigation at all — the series' chain around the
    /// pick, or the season on screen when that list never came: a navigator
    /// that does not know the episode would leave it with neither previous
    /// nor next.
    static func decide(
        _ row: EpisodePanelRow, current navigator: EpisodeNavigator?,
        series: [EpisodeReference], season: [EpisodeReference]
    ) -> Self {
        if row.isCurrent { return .closeOnly }
        let ref = EpisodeRef(id: row.id, title: row.title)
        if let navigator, navigator(row.id) != nil {
            return .play(ref, navigator, startSeconds: row.resumeSeconds)
        }
        let chain = seriesEpisodeChain(containing: row.id, in: series)
        let rebuilt = buildEpisodeNavigation(for: row.id, in: chain.isEmpty ? season : chain).navigator
        return .play(ref, rebuilt ?? { _ in (nil, nil) }, startSeconds: row.resumeSeconds)
    }
}

// MARK: - Loading

/// The seasons and episodes behind the panel. Nothing is asked before the
/// first `open`: the film's own opening never pays for it. What it holds is
/// shown at once at the next opening on the same episode, refreshed behind
/// (10 s client cache); another episode on screen keeps the seasons alone.
@MainActor
final class EpisodePanelLoader {
    private let api: any LibraryAPI
    private let userId: String
    var onChange: (() -> Void)?

    private(set) var target: EpisodePanelTarget?
    private(set) var seasons: [EpisodePanelSeason] = []
    private(set) var selectedSeasonId: String?
    /// The whole series, for previous / next around a pick (`EpisodePanelPick`).
    private(set) var seriesRefs: [EpisodeReference] = []
    private var episodes: [String: [BaseItemDto]] = [:]
    private var failed = false
    private(set) var seriesTask: Task<Void, Never>?
    private(set) var seasonTask: Task<Void, Never>?

    init(api: any LibraryAPI, userId: String) {
        self.api = api
        self.userId = userId
    }

    /// The button was pressed: the season of the episode on screen.
    func open(_ target: EpisodePanelTarget) {
        if target.seriesId != self.target?.seriesId {
            seasons = []
            seriesRefs = []
        }
        // Another episode on screen: the one just left has moved, and its held
        // card would open it where it stood before.
        if target != self.target { episodes = [:] }
        self.target = target
        selectedSeasonId = target.seasonId ?? season(numbered: target.seasonNumber)
        loadSeason()
        loadSeries()
    }

    func select(seasonId: String) {
        guard seasonId != selectedSeasonId || phase == .failed else { return }
        selectedSeasonId = seasonId
        loadSeason()
    }

    func retry() {
        loadSeason()
        loadSeries()
    }

    func cancel() {
        seriesTask?.cancel()
        seasonTask?.cancel()
    }

    var phase: EpisodePanelPhase {
        guard let held = selectedSeasonId.flatMap({ episodes[$0] }) else { return failed ? .failed : .loading }
        return held.contains { $0.locationType != .virtual } ? .list : .empty
    }

    func rows(playhead: Double?) -> [EpisodePanelRow] {
        guard let target, let held = selectedSeasonId.flatMap({ episodes[$0] }) else { return [] }
        return held.compactMap { EpisodePanelRow(episode: $0, currentId: target.episodeId, playhead: playhead) }
    }

    private func season(numbered number: Int?) -> String? {
        (seasons.first { $0.number == number } ?? seasons.first)?.id
    }

    private func loadSeries() {
        guard let seriesId = target?.seriesId else { return }
        seriesTask?.cancel()
        seriesTask = Task { [weak self, api, userId] in
            async let refs = try? api.getSeriesEpisodeRefs(seriesId: seriesId, userId: userId)
            let found = try? await api.getSeasons(seriesId: seriesId, userId: userId)
            if let self, !Task.isCancelled {
                if let found {
                    self.seasons = found.compactMap { season in
                        season.id.map { EpisodePanelSeason(id: $0, name: season.name, number: season.indexNumber) }
                    }
                }
                if self.selectedSeasonId == nil {
                    // An episode that does not name its season.
                    self.selectedSeasonId = self.season(numbered: self.target?.seasonNumber)
                    if self.selectedSeasonId == nil { self.failed = true } else { self.loadSeason() }
                }
                self.onChange?()
            }
            let chain = await refs
            guard let self, !Task.isCancelled, let chain else { return }
            self.seriesRefs = chain
        }
    }

    private func loadSeason() {
        seasonTask?.cancel()
        failed = false
        defer { onChange?() }
        guard let seriesId = target?.seriesId, let seasonId = selectedSeasonId else { return }
        seasonTask = Task { [weak self, api, userId] in
            let found = try? await api.getEpisodes(seriesId: seriesId, seasonId: seasonId, userId: userId)
            // Another season was picked, or the panel's series changed.
            guard let self, !Task.isCancelled else { return }
            if let found { self.episodes[seasonId] = found } else { self.failed = true }
            self.onChange?()
        }
    }
}

#if os(tvOS)
// MARK: - The panel

/// The words of the panel, localized by the presenter (a UIKit view hosted in
/// the player inherits no app environment).
struct EpisodePanelStrings {
    let title: String
    let current: String
    let watched: String
    let loading: String
    let empty: String
    let failed: String
    let retry: String
    let unnamedEpisode: String
    let unnamedSeason: String
}

struct EpisodePanelColors {
    let accent: UIColor
    let fill: UIColor
    let onFill: UIColor
}

/// Everything one render of the panel shows.
struct EpisodePanelContent {
    let seasons: [EpisodePanelSeason]
    let selectedSeasonId: String?
    let rows: [EpisodePanelRow]
    let phase: EpisodePanelPhase
    let strings: EpisodePanelStrings
    let colors: EpisodePanelColors
    /// The card's second line, in words.
    let detail: (EpisodePanelRow.Detail) -> String
    let images: [String: URL]
    let imageToken: String?
}

/// The lower part of the screen while « Épisodes » is open: the player's bar,
/// buttons and chapters step aside (`VLCStreamPresenter.setEpisodePanelShown`),
/// the title and the film stay. UIKit for the reason `TVLiveChannelStrip` is:
/// focus must START on the episode on screen.
final class TVEpisodePanel: UIView {
    var onPickEpisode: ((String) -> Void)?
    var onPickSeason: ((String) -> Void)?
    var onRetry: (() -> Void)?

    /// Its top on the 1080 pt screen is 500: the film above stays clear.
    static let height: CGFloat = 580
    /// Stills are fetched for the cards within this many places of the focus.
    private static let imageReach = 6
    private static let cardSpacing: CGFloat = 30

    private let seasonScroll = UIScrollView()
    private let seasonStack = UIStackView()
    private let cardScroll = UIScrollView()
    private let cardStack = UIStackView()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let retryButton = UIButton(type: .system)
    /// Between the pills and the cards, full width: Up from any card reaches
    /// the season shown, Down from any pill the card last stood on.
    private let guide = UIFocusGuide()
    private(set) var cards: [TVEpisodeCard] = []
    private var pills: [TVEpisodeSeasonPill] = []
    private weak var lastFocusedCard: TVEpisodeCard?
    private var images: [String: URL] = [:]
    private var imageToken: String?
    /// One-shot, set at opening: the focus goes to the episode on screen as
    /// soon as its card exists.
    var wantsCardFocus = false

    override static var layerClass: AnyClass { CAGradientLayer.self }

    /// `margin`: the HUD's own page margin from the screen's edge.
    init(margin: CGFloat) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityContainerType = .list
        if let gradient = layer as? CAGradientLayer {
            gradient.colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.withAlphaComponent(0.9).cgColor]
            gradient.locations = [0, 0.3]
        }
        for (scroll, stack, spacing) in [(seasonScroll, seasonStack, 16), (cardScroll, cardStack, Self.cardSpacing)] {
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.showsHorizontalScrollIndicator = false
            scroll.clipsToBounds = false // the focused element's growth and ring
            scroll.contentInset = UIEdgeInsets(top: 0, left: margin, bottom: 0, right: margin)
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.axis = .horizontal
            stack.spacing = spacing
            scroll.addSubview(stack)
            addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
            ])
        }

        statusLabel.font = .systemFont(ofSize: 28, weight: .medium)
        statusLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        statusLabel.numberOfLines = 2
        spinner.color = .white
        spinner.hidesWhenStopped = true
        retryButton.addTarget(self, action: #selector(retryTapped), for: .primaryActionTriggered)
        let status = UIStackView(arrangedSubviews: [spinner, statusLabel, retryButton])
        status.translatesAutoresizingMaskIntoConstraints = false
        status.alignment = .center
        status.spacing = 32
        addSubview(status)
        addLayoutGuide(guide)

        NSLayoutConstraint.activate([
            seasonScroll.topAnchor.constraint(equalTo: topAnchor, constant: 96),
            seasonScroll.heightAnchor.constraint(equalToConstant: TVEpisodeSeasonPill.height),
            cardScroll.topAnchor.constraint(equalTo: topAnchor, constant: 190),
            cardScroll.heightAnchor.constraint(equalToConstant: TVEpisodeCard.height),
            status.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin),
            status.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -margin),
            status.centerYAnchor.constraint(equalTo: cardScroll.topAnchor, constant: TVEpisodeCard.stillSize.height / 2),
            guide.leadingAnchor.constraint(equalTo: leadingAnchor),
            guide.trailingAnchor.constraint(equalTo: trailingAnchor),
            // Clear of a focused pill, which grows: a guide it overlaps is
            // no longer « below » it, and Down skipped it (simulator, 29/12).
            guide.topAnchor.constraint(equalTo: seasonScroll.bottomAnchor, constant: 10),
            guide.bottomAnchor.constraint(equalTo: cardScroll.topAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    // MARK: Focus

    private var focusedView: UIView? {
        (cards as [UIView] + pills + [retryButton]).first { $0.isFocused && !$0.isHidden && $0.window != nil }
    }

    private var currentCard: TVEpisodeCard? { cards.first { $0.isCurrent } ?? cards.first }
    private var selectedPill: TVEpisodeSeasonPill? { pills.first { $0.isSelected } ?? pills.first }
    /// Under the pills: the card last stood on, else the one on screen, else « Réessayer ».
    private var belowPills: UIView? {
        if !retryButton.isHidden { return retryButton }
        return lastFocusedCard.flatMap { cards.contains($0) ? $0 : nil } ?? currentCard
    }

    /// What the presenter's `preferredFocusEnvironments` answers while the
    /// panel is open: where the viewer stands, else the episode on screen —
    /// the season shown while its card is on its way.
    var preferredViews: [UIView] {
        [(wantsCardFocus ? nil : focusedView) ?? belowPills ?? selectedPill].compactMap { $0 }
    }

    /// Called from the presenter's `didUpdateFocus`.
    func focusMoved(to next: UIView?) {
        if let card = next as? TVEpisodeCard, cards.contains(card) {
            wantsCardFocus = false
            lastFocusedCard = card
            loadImages(around: card)
        } else if next === retryButton {
            wantsCardFocus = false
        }
        updateGuide(focused: next)
    }

    private func updateGuide(focused: UIView?) {
        let target = focused is TVEpisodeSeasonPill ? belowPills : selectedPill
        guide.preferredFocusEnvironments = [target].compactMap { $0 }
        guide.isEnabled = target != nil
    }

    // MARK: Rendering

    /// The same episodes in the same order are updated in place: the card the
    /// viewer stands on keeps its focus through a refresh.
    func render(_ content: EpisodePanelContent) {
        let (rows, phase, strings) = (content.rows, content.phase, content.strings)
        accessibilityLabel = strings.title
        images = content.images
        imageToken = content.imageToken
        renderSeasons(content.seasons, selected: content.selectedSeasonId, strings: strings, colors: content.colors)

        if cards.map(\.episodeId) != rows.map(\.id) {
            cards.forEach { $0.removeFromSuperview() }
            cards = rows.map { row in
                let card = TVEpisodeCard(episodeId: row.id)
                card.addTarget(self, action: #selector(cardChosen(_:)), for: .primaryActionTriggered)
                cardStack.addArrangedSubview(card)
                return card
            }
            layoutIfNeeded()
            reveal(currentCard, in: cardScroll)
        }
        for (card, row) in zip(cards, rows) {
            card.apply(row: row, detail: row.detail.map(content.detail), strings: strings, accent: content.colors.accent)
        }
        loadImages(around: cards.first(where: \.isFocused) ?? currentCard)

        if phase == .loading { spinner.startAnimating() } else { spinner.stopAnimating() }
        statusLabel.isHidden = phase == .list
        statusLabel.text = switch phase {
        case .loading: strings.loading
        case .empty: strings.empty
        case .failed: strings.failed
        case .list: nil
        }
        retryButton.isHidden = phase != .failed
        Self.styleCapsule(retryButton, title: strings.retry)
        updateGuide(focused: focusedView)
    }

    private func renderSeasons(_ seasons: [EpisodePanelSeason], selected: String?,
                               strings: EpisodePanelStrings, colors: EpisodePanelColors) {
        // One season: nothing to choose.
        let shown = seasons.count > 1 ? seasons : []
        let rebuilt = pills.map(\.seasonId) != shown.map(\.id)
        if rebuilt {
            pills.forEach { $0.removeFromSuperview() }
            pills = shown.map { season in
                let pill = TVEpisodeSeasonPill(seasonId: season.id)
                pill.addTarget(self, action: #selector(seasonChosen(_:)), for: .primaryActionTriggered)
                seasonStack.addArrangedSubview(pill)
                return pill
            }
        }
        for (pill, season) in zip(pills, shown) {
            pill.apply(title: season.name ?? strings.unnamedSeason, isSelected: season.id == selected, colors: colors)
        }
        if rebuilt {
            layoutIfNeeded()
            reveal(selectedPill, in: seasonScroll)
        }
    }

    /// Scrolls the row so `view` stands at its start, as far as the row goes.
    func revealCurrent() {
        lastFocusedCard = nil
        reveal(currentCard, in: cardScroll)
        reveal(selectedPill, in: seasonScroll)
    }

    private func reveal(_ view: UIView?, in scroll: UIScrollView) {
        let start = -scroll.contentInset.left
        let end = max(start, scroll.contentSize.width + scroll.contentInset.right - scroll.bounds.width)
        let wanted = view.map { $0.frame.minX - scroll.contentInset.left } ?? start
        scroll.contentOffset = CGPoint(x: min(max(wanted, start), end), y: 0)
    }

    private func loadImages(around card: TVEpisodeCard?) {
        guard let card, let center = cards.firstIndex(of: card) else { return }
        for (index, each) in cards.enumerated() {
            each.loadStill(abs(index - center) <= Self.imageReach ? images[each.episodeId] : nil, token: imageToken)
        }
    }

    @objc private func cardChosen(_ sender: TVEpisodeCard) { onPickEpisode?(sender.episodeId) }

    @objc private func seasonChosen(_ sender: TVEpisodeSeasonPill) {
        wantsCardFocus = false
        lastFocusedCard = nil
        onPickSeason?(sender.seasonId)
    }

    @objc private func retryTapped() {
        // The button leaves with the failure: the focus goes to what lands.
        wantsCardFocus = true
        onRetry?()
    }

    /// The panel's titled buttons, « Épisodes » in the control bar included: a
    /// translucent capsule, the white platter under focus — a titled button
    /// draws none of its own (`liveReturnButton`).
    static func styleCapsule(_ button: UIButton, title: String, symbol: String? = nil) {
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 28, bottom: 14, trailing: 28)
        config.image = symbol.flatMap {
            UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold))
        }
        config.imagePadding = 12
        var text = AttributedString(title)
        text.uiKit.font = .systemFont(ofSize: 27, weight: .bold)
        config.attributedTitle = text
        config.titleLineBreakMode = .byClipping
        config.cornerStyle = .capsule
        button.configuration = config
        button.configurationUpdateHandler = { button in
            guard var config = button.configuration else { return }
            config.background.backgroundColor = button.isFocused ? .white : UIColor.white.withAlphaComponent(0.17)
            config.baseForegroundColor = button.isFocused ? .black : .white
            button.configuration = config
        }
        button.accessibilityLabel = title
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
}

/// One season above the cards: the shown one filled with the accent.
final class TVEpisodeSeasonPill: UIButton {
    static let height: CGFloat = 54
    let seasonId: String
    private let label = UILabel()
    private var accent: UIColor = .white

    init(seasonId: String) {
        self.seasonId = seasonId
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = Self.height / 2
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 25, weight: .semibold)
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 32),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -32)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    func apply(title: String, isSelected: Bool, colors: EpisodePanelColors) {
        self.isSelected = isSelected
        accent = colors.accent
        label.text = title
        label.textColor = isSelected ? colors.onFill : .white
        backgroundColor = isSelected ? colors.fill : UIColor(white: 0.2, alpha: 0.82)
        accessibilityLabel = title
        accessibilityTraits = isSelected ? [.button, .selected] : .button
        if isFocused { applyFocus(true) }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = isFocused
        coordinator.addCoordinatedAnimations({ self.applyFocus(focused) })
    }

    private func applyFocus(_ focused: Bool) {
        transform = focused ? CGAffineTransform(scaleX: CinemaTVFocus.cardScale, y: CinemaTVFocus.cardScale) : .identity
        layer.borderWidth = focused ? CinemaTVFocus.cardRingWidth : 0
        // White on the season shown: its fill is the accent already.
        layer.borderColor = (isSelected ? .white : accent).cgColor
        layer.shadowColor = accent.cgColor
        layer.shadowRadius = CinemaTVFocus.haloRadius
        layer.shadowOpacity = focused ? Float(CinemaTVFocus.haloOpacity) : 0
        layer.shadowOffset = .zero
    }
}

/// One episode: its still (progress bar, watched tick), « N. Title », and
/// « En cours », what is left or the duration. Only the still grows with the
/// focus, so the words never move.
final class TVEpisodeCard: UIButton {
    static let stillSize = CGSize(width: 400, height: 225)
    static let height: CGFloat = 310

    let episodeId: String
    private(set) var isCurrent = false
    /// Carries the ring and the halo, which a clipping view would cut.
    private let still = UIView()
    private let picture = UIImageView()
    private let placeholder = UIImageView(image: UIImage(systemName: "play.rectangle"))
    private let track = UIView()
    private let bar = UIView()
    private var barWidth: NSLayoutConstraint?
    private let tick = UIImageView()
    private let captionLabel = UILabel()
    private let detailLabel = UILabel()
    private var accent: UIColor = .white
    private var stillURL: URL?
    private var stillTask: Task<Void, Never>?

    init(episodeId: String) {
        self.episodeId = episodeId
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for view in [still, picture, placeholder, track, bar, tick, captionLabel, detailLabel] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isUserInteractionEnabled = false
        }
        still.layer.cornerRadius = 24
        addSubview(still)
        picture.backgroundColor = UIColor(white: 0.16, alpha: 1)
        picture.contentMode = .scaleAspectFill
        picture.layer.cornerRadius = 24
        picture.clipsToBounds = true
        still.addSubview(picture)
        placeholder.tintColor = UIColor.white.withAlphaComponent(0.4)
        placeholder.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 54, weight: .regular)
        still.addSubview(placeholder)
        track.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        track.layer.cornerRadius = 3.5
        track.clipsToBounds = true
        still.addSubview(track)
        track.addSubview(bar)
        tick.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 32, weight: .semibold)
                .applying(UIImage.SymbolConfiguration(paletteColors: [.white, UIColor.black.withAlphaComponent(0.75)])))
        still.addSubview(tick)
        captionLabel.font = .systemFont(ofSize: 27, weight: .medium)
        captionLabel.textColor = .white
        addSubview(captionLabel)
        detailLabel.font = .systemFont(ofSize: 22, weight: .medium)
        addSubview(detailLabel)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.stillSize.width),
            heightAnchor.constraint(equalToConstant: Self.height),
            still.topAnchor.constraint(equalTo: topAnchor),
            still.leadingAnchor.constraint(equalTo: leadingAnchor),
            still.trailingAnchor.constraint(equalTo: trailingAnchor),
            still.heightAnchor.constraint(equalToConstant: Self.stillSize.height),
            picture.topAnchor.constraint(equalTo: still.topAnchor),
            picture.bottomAnchor.constraint(equalTo: still.bottomAnchor),
            picture.leadingAnchor.constraint(equalTo: still.leadingAnchor),
            picture.trailingAnchor.constraint(equalTo: still.trailingAnchor),
            placeholder.centerXAnchor.constraint(equalTo: still.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: still.centerYAnchor),
            track.leadingAnchor.constraint(equalTo: still.leadingAnchor, constant: 18),
            track.trailingAnchor.constraint(equalTo: still.trailingAnchor, constant: -18),
            track.bottomAnchor.constraint(equalTo: still.bottomAnchor, constant: -14),
            track.heightAnchor.constraint(equalToConstant: 7),
            bar.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            bar.topAnchor.constraint(equalTo: track.topAnchor),
            bar.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            tick.topAnchor.constraint(equalTo: still.topAnchor, constant: 12),
            tick.trailingAnchor.constraint(equalTo: still.trailingAnchor, constant: -12),
            captionLabel.topAnchor.constraint(equalTo: still.bottomAnchor, constant: 16),
            captionLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            captionLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: captionLabel.bottomAnchor, constant: 4),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    deinit { stillTask?.cancel() }

    func apply(row: EpisodePanelRow, detail: String?, strings: EpisodePanelStrings, accent: UIColor) {
        isCurrent = row.isCurrent
        self.accent = accent
        captionLabel.text = row.caption(unnamedFormat: strings.unnamedEpisode)
        detailLabel.text = detail
        detailLabel.textColor = row.isCurrent ? .white : UIColor.white.withAlphaComponent(0.7)
        tick.isHidden = !row.isWatched
        track.isHidden = row.progress == nil
        bar.backgroundColor = accent
        barWidth?.isActive = false
        barWidth = bar.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: max(0.001, row.progress ?? 0))
        barWidth?.isActive = true
        accessibilityLabel = [captionLabel.text, row.isCurrent ? nil : detail, row.isWatched ? strings.watched : nil]
            .compactMap { $0 }.joined(separator: ", ")
        accessibilityValue = row.isCurrent ? strings.current : nil
        accessibilityTraits = row.isCurrent ? [.button, .selected] : .button
        if isFocused { applyFocus(true) }
    }

    /// The still, through the shared authenticated fetch (Nuke's disk cache). nil — no image, or far from the focus — drops
    /// the fetch and the picture.
    func loadStill(_ url: URL?, token: String?) {
        guard url != stillURL else { return }
        stillTask?.cancel()
        stillURL = url
        picture.image = nil
        placeholder.isHidden = false
        guard let url else { return }
        stillTask = Task { [weak self] in
            guard let data = await AuthenticatedImageFetch.data(from: url, token: token),
                  let image = UIImage(data: data), !Task.isCancelled,
                  let self, self.stillURL == url else { return }
            self.picture.image = image
            self.placeholder.isHidden = true
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = isFocused
        coordinator.addCoordinatedAnimations({ self.applyFocus(focused) })
    }

    private func applyFocus(_ focused: Bool) {
        still.transform = focused
            ? CGAffineTransform(scaleX: CinemaTVFocus.cardScale, y: CinemaTVFocus.cardScale) : .identity
        still.layer.borderWidth = focused ? CinemaTVFocus.cardRingWidth : 0
        still.layer.borderColor = accent.cgColor
        still.layer.shadowColor = accent.cgColor
        still.layer.shadowRadius = CinemaTVFocus.haloRadius
        still.layer.shadowOpacity = focused ? Float(CinemaTVFocus.haloOpacity) : 0
        still.layer.shadowOffset = .zero
        layer.zPosition = focused ? 1 : 0
    }
}
#endif
