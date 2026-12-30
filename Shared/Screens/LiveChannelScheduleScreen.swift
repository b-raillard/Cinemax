import SwiftUI
import JellyfinAPI
import CinemaxKit

// MARK: - Schedule model

/// One channel's guide, from now to the end of tomorrow, as « Programme de la
/// chaîne » shows it. Pure: the clock and the calendar are passed in.
enum LiveSchedule {
    enum Day: Hashable, Sendable {
        case today, tomorrow
    }

    enum State: Equatable, Sendable {
        /// On air; `progress` is 0 when a bound is unknown.
        case onAir(progress: Double)
        case later
    }

    /// nil = ended (the row is dropped). An unknown bound is never a reason
    /// to drop a programme (`LiveTvPage.isAiring`'s rule): an unknown start
    /// that has not ended reads as on air.
    static func state(of programme: LiveProgramme, now: Date) -> State? {
        if let end = programme.end, end <= now { return nil }
        if let start = programme.start, start > now { return .later }
        let progress = LivePlaybackPolicy.programProgress(start: programme.start, end: programme.end, now: now)
        return .onAir(progress: progress ?? 0)
    }

    /// The day a programme belongs to: the day it STARTS — the one on air
    /// since yesterday (23:30 → 00:30) is today's, and so is an unknown
    /// start. nil past the end of tomorrow.
    static func day(of programme: LiveProgramme, now: Date, calendar: Calendar) -> Day? {
        guard let start = programme.start else { return .today }
        let today = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return .today }
        if start < tomorrow { return .today }
        if start <= LiveTvCachePolicy.endOfTomorrow(now: now, calendar: calendar) { return .tomorrow }
        return nil
    }

    /// The programmes not ended, grouped by day in `programmes`' own order
    /// (the server sorts by start); an empty day has no section.
    /// A programme id listed twice is kept once, at its first place (`ForEach`
    /// on a duplicated id is undefined — the choice of `LiveTvChannels.unique`).
    static func sections(_ programmes: [LiveProgramme], now: Date, calendar: Calendar) -> [(Day, [LiveProgramme])] {
        var today: [LiveProgramme] = []
        var tomorrow: [LiveProgramme] = []
        var seen = Set<String>()
        for programme in programmes where state(of: programme, now: now) != nil && seen.insert(programme.id).inserted {
            switch day(of: programme, now: now, calendar: calendar) {
            case .today: today.append(programme)
            case .tomorrow: tomorrow.append(programme)
            case nil: break
            }
        }
        var result: [(Day, [LiveProgramme])] = []
        if !today.isEmpty { result.append((.today, today)) }
        if !tomorrow.isEmpty { result.append((.tomorrow, tomorrow)) }
        return result
    }

    /// The programme on air now (the first one), nil when none is.
    static func onAirId(_ programmes: [LiveProgramme], now: Date) -> String? {
        programmes.first { if case .onAir = state(of: $0, now: now) { true } else { false } }?.id
    }

    /// When the screen reads again: just after the programme on air ends
    /// (`LiveTvRefresh.nextDelay`), but never later than the next local
    /// midnight — there « Demain » becomes « Aujourd'hui » and the read's
    /// horizon (`endOfTomorrow`) moves a day, which an overnight programme
    /// would otherwise hold back for hours.
    static func nextReadDelay(_ programmes: [LiveProgramme], now: Date, calendar: Calendar) -> TimeInterval {
        let guide = LiveTvRefresh.nextDelay(airing: programmes, now: now)
        guard let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        else { return guide }
        return min(guide, midnight.timeIntervalSince(now))
    }

    /// Cancellation of the read: Swift's, or URLSession's own
    /// (`URLError(.cancelled)`, what a cancelled task's request throws).
    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// The screen's one read: the channel, from now to the end of tomorrow
    /// in `calendar` — never further.
    static func load(
        channelId: String, userId: String, api: any LiveTvAPI, now: Date, calendar: Calendar
    ) async throws -> [LiveProgramme] {
        try await api.getChannelPrograms(
            channelId: channelId, userId: userId,
            until: LiveTvCachePolicy.endOfTomorrow(now: now, calendar: calendar))
    }
}

// MARK: - Destination

/// The push site's entry (`LiveTvDestination.schedule` carries an id and a
/// title): the channel as the store lists it now, else one rebuilt from the
/// id and the title — the schedule is read by id either way.
struct LiveChannelScheduleDestination: View {
    @Environment(LiveTvStore.self) private var store
    let channelId: String
    let title: String

    var body: some View {
        LiveChannelScheduleScreen(channel: store.channels.first { $0.id == channelId } ?? fallback)
    }

    private var fallback: LiveChannel {
        var dto = BaseItemDto()
        dto.id = channelId
        dto.name = title
        return LiveChannel(dto: dto)
    }
}

// MARK: - Screen

/// « Programme de la chaîne »: what airs on one channel from now to the end of
/// tomorrow, under « Aujourd'hui » / « Demain ». The programme on air plays
/// the CHANNEL (`PlayLink`, the zapping of the whole list); a later one opens
/// its synopsis — title, « Demain, 20:30 – 22:05 », overview, nothing else.
///
/// `.tvPushedScreen()` is applied at the push site (`LiveTvDestinationView`),
/// as for « Toutes les chaînes ». The synopsis presentation is hoisted here,
/// outside the lazy rows. While the screen is up the guide is re-read just
/// after the programme on air ends (`LiveTvRefresh.nextDelay`), and the clock
/// moves every `clockTick` with no request, so a progress bar advances and an
/// ended row leaves.
struct LiveChannelScheduleScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LiveTvStore.self) private var store
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif

    let channel: LiveChannel

    private enum Phase: Equatable {
        case loading
        case loaded
        /// The first read failed (a failed RE-read keeps what is shown).
        case failed(String)
    }

    private struct DaySection: Identifiable {
        let day: LiveSchedule.Day
        let programmes: [LiveProgramme]
        var id: LiveSchedule.Day { day }
    }

    @State private var programmes: [LiveProgramme] = []
    @State private var phase: Phase = .loading
    @State private var now = Date()
    @State private var synopsis: LiveProgrammeSynopsis?
    #if os(tvOS)
    /// The row tvOS focus is on.
    @FocusState private var focusedRow: String?
    /// The programme on air when a row last held focus: if focus drops while
    /// it has changed since, a programme boundary took the focused row away
    /// (the ended row left, the next one turned from a `Button` into a
    /// `PlayLink`), and focus goes back to the first row. A drop with no
    /// boundary is the user's own move (tab bar, a cover): left alone.
    @State private var focusOnAirId: String?
    #endif

    /// How often the clock moves between two reads.
    private static let clockTick: TimeInterval = 30

    var body: some View {
        ZStack {
            SeasonalBackdrop().ignoresSafeArea()
            content.serverAbsenceSign(hasContent: phase == .loaded) { await reload() }
        }
        .task { await keepFresh() }
        #if os(tvOS)
        .onChange(of: focusedRow) { _, row in rehomeFocusIfBoundary(focused: row) }
        .onChange(of: currentOnAirId) { _, onAir in
            // Deferred: a drop in the same update is seen first.
            Task { @MainActor in if focusedRow != nil { focusOnAirId = onAir } }
        }
        #endif
        #if os(iOS)
        .sheet(item: $synopsis) { item in
            LiveProgrammeSynopsisSheet(item: item)
                .environment(appState)
                .environment(loc)
                .environment(themeManager)
                .environment(store)
        }
        #else
        .fullScreenCover(item: $synopsis) { item in
            // A cover is its own presentation context: everything its
            // content reads is re-injected by hand.
            LiveProgrammeSynopsisSheet(item: item)
                .environment(appState)
                .environment(loc)
                .environment(themeManager)
                .environment(store)
        }
        #endif
    }

    #if os(tvOS)
    private var currentOnAirId: String? { LiveSchedule.onAirId(programmes, now: now) }

    private func rehomeFocusIfBoundary(focused row: String?) {
        if row != nil {
            focusOnAirId = currentOnAirId
            return
        }
        let onAirAtFocus = focusOnAirId
        Task { @MainActor in
            guard focusedRow == nil, onAirAtFocus != currentOnAirId else { return }
            focusedRow = LiveSchedule.sections(programmes, now: now, calendar: .current).first?.1.first?.id
        }
    }
    #endif

    // MARK: - States

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            // tvOS: a focus anchor in every state (Settings RULE on screens
            // pushed inside a cover) — with nothing focusable, focus stays on
            // the screen underneath, and Menu in Réglages' favourites cover
            // closed the whole cover instead of popping this page.
            LoadingStateView()
                .tvFocusAnchor()
        case .failed(let message):
            ErrorStateView(message: message, retryTitle: loc.localized("action.retry")) {
                Task { await reload() }
            }
        case .loaded:
            page(LiveSchedule.sections(programmes, now: now, calendar: .current))
        }
    }

    // MARK: - Page

    private func page(_ sections: [(LiveSchedule.Day, [LiveProgramme])]) -> some View {
        let channels = LiveTvChannels.unique(store.channels)
        let navigation = LiveChannelNavigation.buildAll(channels)[channel.id] ?? .empty
        let provider = channelProvider()
        return ScrollView {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                #if os(tvOS)
                Text(loc.localized("liveTv.schedule"))
                    .font(CinemaFont.headline(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                #endif
                channelHeader
                if sections.isEmpty {
                    // No guide on the server at all says so; « Pas de
                    // programme » is for a channel the guide has nothing on.
                    // Text only, on both platforms: the page also sits inside
                    // Réglages (favourites) and Apple TV's cover.
                    let noGuide = store.guidePresence == .absent
                    EmptyStateView(
                        systemImage: noGuide ? "calendar.badge.exclamationmark" : "calendar",
                        title: loc.localized(noGuide ? "liveTv.noGuide.title" : "liveTv.schedule.empty.title"),
                        subtitle: noGuide
                            ? LiveTvNoGuideText.subtitle(canManage: canManageLiveTv, loc: loc)
                            : loc.localized("liveTv.schedule.empty.subtitle")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, CinemaSpacing.spacing8)
                    // An empty guide (an M3U source without XMLTV) is the
                    // common case: same anchor as the loading state.
                    .tvFocusAnchor()
                } else {
                    ForEach(sections.map { DaySection(day: $0.0, programmes: $0.1) }) { section in
                        daySection(section.day, programmes: section.programmes,
                                   navigation: navigation, provider: provider)
                    }
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
        }
        #if os(iOS)
        .refreshable { await reload() }
        #endif
    }

    /// The channel: logo (or initials), name, number.
    private var channelHeader: some View {
        HStack(spacing: CinemaSpacing.spacing3) {
            LiveChannelLogoTile(name: channel.name, logoURL: logoURL,
                                initialsFont: initialsFont, cornerRadius: CinemaRadius.medium, logoInset: 0.1)
                .frame(width: logoSide)
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                Text(channel.name)
                    .font(channelNameFont)
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                if let number = channel.number, !number.isEmpty {
                    Text(number)
                        .font(metaFont)
                        .monospacedDigit()
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func daySection(
        _ day: LiveSchedule.Day, programmes: [LiveProgramme],
        navigation: LiveChannelNavigationResult, provider: @escaping LiveChannelProvider
    ) -> some View {
        let firstId = programmes.first?.id
        return VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            Text(dayLabel(day))
                .font(dayFont)
                .foregroundStyle(CinemaColor.onSurface)
                .accessibilityAddTraits(.isHeader)
            #if os(tvOS)
            LazyVStack(spacing: CinemaSpacing.spacing3) {
                ForEach(programmes, id: \.id) { programme in
                    row(programme, day: day, navigation: navigation, provider: provider)
                }
            }
            #else
            LazyVStack(spacing: 0) {
                ForEach(programmes, id: \.id) { programme in
                    VStack(spacing: 0) {
                        if programme.id != firstId { iOSSettingsDivider }
                        row(programme, day: day, navigation: navigation, provider: provider)
                    }
                }
            }
            .glassPanel(cornerRadius: CinemaRadius.extraLarge)
            #endif
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(
        _ programme: LiveProgramme, day: LiveSchedule.Day,
        navigation: LiveChannelNavigationResult, provider: @escaping LiveChannelProvider
    ) -> some View {
        Group {
            switch LiveSchedule.state(of: programme, now: now) {
            case .onAir(let progress):
                onAirRow(programme, progress: progress, navigation: navigation, provider: provider)
            case .later:
                laterRow(programme, day: day)
            case nil:
                EmptyView()
            }
        }
        #if os(tvOS)
        .focused($focusedRow, equals: programme.id)
        #endif
    }

    /// The programme on air: plays the CHANNEL, with the zapping of the
    /// whole list and a provider that re-reads it (the player's HUD and
    /// « Chaînes » panel), exactly like the tab's cards.
    private func onAirRow(
        _ programme: LiveProgramme, progress: Double,
        navigation: LiveChannelNavigationResult, provider: @escaping LiveChannelProvider
    ) -> some View {
        PlayLink(
            itemId: channel.id,
            title: LiveChannelNavigation.title(for: channel),
            previousEpisode: navigation.previous,
            nextEpisode: navigation.next,
            episodeNavigator: navigation.navigator,
            liveChannels: provider
        ) {
            rowChrome {
                HStack(spacing: CinemaSpacing.spacing3) {
                    VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                        HStack(spacing: CinemaSpacing.spacing2) {
                            liveBadge
                            if let range = timeRange(programme) {
                                Text(range)
                                    .font(metaFont)
                                    .monospacedDigit()
                                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                        }
                        Text(programmeTitle(programme))
                            .font(titleFont)
                            .foregroundStyle(CinemaColor.onSurface)
                            .fixedSize(horizontal: false, vertical: true)
                        if programme.start != nil, programme.end != nil {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .tint(themeManager.accent)
                                .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "play.fill")
                        .font(iconFont)
                        .foregroundStyle(themeManager.accent)
                        .accessibilityHidden(true)
                }
            }
        }
        #if os(tvOS)
        .buttonStyle(TVFilterRowButtonStyle(accent: themeManager.accent))
        .focusEffectDisabled()
        .hoverEffectDisabled()
        #else
        .buttonStyle(.plain)
        #endif
        // « Banc Direct, Journal, en direct ».
        .accessibilityLabel(String(format: loc.localized("liveTv.card.a11y"), channel.name, programmeTitle(programme)))
    }

    /// A later programme: its start time and title; opens the synopsis.
    private func laterRow(_ programme: LiveProgramme, day: LiveSchedule.Day) -> some View {
        let start = programme.start.map(timeText)
        return Button {
            synopsis = LiveProgrammeSynopsis(
                id: programme.id, title: programmeTitle(programme),
                when: whenText(programme, day: day), overview: programme.overview)
        } label: {
            rowChrome {
                HStack(alignment: .firstTextBaseline, spacing: CinemaSpacing.spacing3) {
                    Text(start ?? "")
                        .font(timeFont)
                        .monospacedDigit()
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .frame(minWidth: timeWidth, alignment: .leading)
                    Text(programmeTitle(programme))
                        .font(titleFont)
                        .foregroundStyle(CinemaColor.onSurface)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "info.circle")
                        .font(iconFont)
                        .foregroundStyle(CinemaColor.onSurfaceMuted)
                        .accessibilityHidden(true)
                }
            }
        }
        #if os(tvOS)
        .buttonStyle(TVFilterRowButtonStyle(accent: themeManager.accent))
        .focusEffectDisabled()
        .hoverEffectDisabled()
        #else
        .buttonStyle(.plain)
        #endif
        // « Journal, à 20:30 ».
        .accessibilityLabel(start.map {
            String(format: loc.localized("liveTv.schedule.later.a11y"), programmeTitle(programme), $0)
        } ?? programmeTitle(programme))
    }

    /// A row's padding and (tvOS) its opaque fill; full-width hit area.
    private func rowChrome<Inner: View>(@ViewBuilder _ inner: () -> Inner) -> some View {
        inner()
            #if os(tvOS)
            .padding(.horizontal, CinemaSpacing.spacing5)
            .padding(.vertical, CinemaSpacing.spacing4)
            .background(
                RoundedRectangle(cornerRadius: CinemaRadius.large)
                    .fill(CinemaColor.surfaceContainerHigh)
            )
            #else
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.vertical, CinemaSpacing.spacing3)
            .frame(minHeight: 44)
            #endif
            .contentShape(Rectangle())
    }

    /// « EN DIRECT » in the accent, after a dot.
    private var liveBadge: some View {
        HStack(spacing: CinemaSpacing.spacing1) {
            Circle()
                .fill(themeManager.accent)
                .frame(width: badgeDotSide, height: badgeDotSide)
            Text(loc.localized("player.live.badge"))
                .font(badgeFont)
                .tracking(0.6)
                .foregroundStyle(themeManager.accent)
                .lineLimit(1)
                .fixedSize()
        }
    }

    // MARK: - Text

    /// The programme's title; the channel's name for an untitled one.
    private func programmeTitle(_ programme: LiveProgramme) -> String {
        let title = programme.title.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? channel.name : programme.title
    }

    private func dayLabel(_ day: LiveSchedule.Day) -> String {
        switch day {
        case .today: loc.localized("liveTv.schedule.today")
        case .tomorrow: loc.localized("liveTv.schedule.tomorrow")
        }
    }

    /// A time in the app's language and the device's region (`loc.locale`).
    private func timeText(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(loc.locale))
    }

    /// « 20:30 – 22:05 », nil without both bounds.
    private func timeRange(_ programme: LiveProgramme) -> String? {
        guard let start = programme.start, let end = programme.end else { return nil }
        return String(format: loc.localized("liveTv.timeRange"), timeText(start), timeText(end))
    }

    /// « Demain, 20:30 – 22:05 ».
    private func whenText(_ programme: LiveProgramme, day: LiveSchedule.Day) -> String {
        let time = timeRange(programme) ?? programme.start.map(timeText)
        guard let time else { return dayLabel(day) }
        return String(format: loc.localized("liveTv.schedule.when"), dayLabel(day), time)
    }

    private var logoURL: URL? {
        channel.logoTag.map {
            appState.imageBuilder.imageURL(itemId: channel.id, imageType: .primary, maxWidth: 160, tag: $0)
        }
    }

    // MARK: - Data

    /// The list a live player re-reads. An error reads as an empty list: the
    /// player keeps what it has.
    private func channelProvider() -> LiveChannelProvider {
        let api = appState.apiClient
        guard let userId = appState.currentUserId else { return { [] } }
        return { (try? await api.getLiveTvChannels(userId: userId)) ?? [] }
    }

    /// One read. A failure before anything was shown is the error state; a
    /// failed re-read keeps the list on screen.
    private func reload() async {
        guard let userId = appState.currentUserId, !userId.isEmpty else { return }
        // The clock first: an ended row leaves now, not once a slow read answers.
        now = Date()
        do {
            let fresh = try await LiveSchedule.load(
                channelId: channel.id, userId: userId, api: appState.apiClient, now: Date(), calendar: .current)
            if programmes != fresh { programmes = fresh }
            // An empty schedule says « no guide » only once the store knows:
            // reached from Réglages, the airing list may not be read yet —
            // ONE read of it (never one per channel).
            if fresh.isEmpty, store.guidePresence == .unknown {
                await store.refreshAiring(using: appState)
            }
            phase = .loaded
        } catch let error where LiveSchedule.isCancellation(error) {
            return
        } catch {
            if phase != .loaded { phase = .failed(loc.userFacingMessage(for: error)) }
        }
        now = Date()
    }

    /// While the screen is up: read now, then again just after the programme
    /// on air ends — and at the latest at local midnight
    /// (`LiveSchedule.nextReadDelay`); in between, move the clock every
    /// `clockTick` without a request. Each read recomputes its horizon
    /// (`endOfTomorrow`) from the time it is made.
    private func keepFresh() async {
        await reload()
        var nextRead = nextReadDate()
        while !Task.isCancelled {
            let wait = min(Self.clockTick, max(1, nextRead.timeIntervalSinceNow))
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            now = Date()
            if Date() >= nextRead {
                await reload()
                nextRead = nextReadDate()
            }
        }
    }

    /// One clock for both terms, so a midnight read lands at midnight, never
    /// a hair before it (where the horizon would still be the old day's).
    private func nextReadDate() -> Date {
        let reference = Date()
        return reference.addingTimeInterval(
            max(1, LiveSchedule.nextReadDelay(programmes, now: reference, calendar: .current)))
    }

    /// Whether the account manages Live TV — the no-guide subtitle then says
    /// where a guide is added. Read from the account itself, not the menu
    /// store: Apple TV's favourites cover does not carry that one.
    private var canManageLiveTv: Bool {
        LiveTvSettingsVisibility.canManage(LiveTvStore.currentPolicy(appState))
    }

    // MARK: - Metrics

    private var horizontalPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    private var verticalPadding: CGFloat {
        #if os(tvOS)
        CinemaSpacing.spacing6
        #else
        CinemaSpacing.spacing4
        #endif
    }

    #if os(tvOS)
    private var channelNameFont: Font { .system(size: CinemaScale.pt(24), weight: .semibold) }
    private var dayFont: Font { .system(size: CinemaScale.pt(22), weight: .bold) }
    private var titleFont: Font { .system(size: CinemaScale.pt(20), weight: .medium) }
    private var timeFont: Font { .system(size: CinemaScale.pt(20), weight: .semibold) }
    private var metaFont: Font { .system(size: CinemaScale.pt(16), weight: .medium) }
    private var badgeFont: Font { .system(size: CinemaScale.pt(14), weight: .bold) }
    private var iconFont: Font { .system(size: CinemaScale.pt(18), weight: .semibold) }
    private var initialsFont: Font { .system(size: CinemaScale.pt(16), weight: .bold) }
    private var logoSide: CGFloat { CinemaScale.pt(64) }
    private var timeWidth: CGFloat { CinemaScale.pt(72) }
    private var badgeDotSide: CGFloat { CinemaScale.pt(8) }
    #else
    private var channelNameFont: Font { CinemaFont.dynamicHeadline(.small) }
    private var dayFont: Font { CinemaFont.dynamicLabel(.large).weight(.bold) }
    private var titleFont: Font { CinemaFont.dynamicLabel(.large).weight(.semibold) }
    private var timeFont: Font { CinemaFont.dynamicLabel(.large) }
    private var metaFont: Font { CinemaFont.dynamicLabel(.small) }
    private var badgeFont: Font { CinemaFont.dynamicLabel(.small).weight(.bold) }
    private var iconFont: Font { CinemaFont.dynamicLabel(.large) }
    private var initialsFont: Font { CinemaFont.label(.medium).weight(.bold) }
    private var logoSide: CGFloat { 48 }
    private var timeWidth: CGFloat { dynamicTypeSize.isAccessibilitySize ? 0 : CinemaScale.pt(52) }
    private var badgeDotSide: CGFloat { 6 }
    #endif
}

// MARK: - Synopsis

/// What the synopsis shows: the title, « Demain, 20:30 – 22:05 », the overview.
struct LiveProgrammeSynopsis: Identifiable, Equatable {
    let id: String
    let title: String
    let when: String
    let overview: String?
}

/// A later programme's synopsis — nothing else (no reminder, no recording).
/// iOS: a sheet, `.medium` / `.large`. tvOS: a full-screen cover with the ONE
/// cover chrome (header title + accent Done, `.focusSection()`), Menu
/// dismisses (`onExitCommand`, its own presentation context).
struct LiveProgrammeSynopsisSheet: View {
    let item: LiveProgrammeSynopsis
    @Environment(\.dismiss) private var dismiss
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        #if os(tvOS)
        tvOSBody
        #else
        iOSBody
        #endif
    }

    private var overview: String? {
        guard let text = item.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else { return nil }
        return text
    }

    #if os(iOS)
    private var iOSBody: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            HStack {
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: CinemaScale.pt(14), weight: .bold))
                        .foregroundStyle(themeManager.onAccentContainer)
                        .padding(10)
                        .background(themeManager.accentContainer)
                        .clipShape(Circle())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(loc.localized("action.done"))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                    Text(item.title)
                        .font(CinemaFont.dynamicHeadline(.medium))
                        .foregroundStyle(CinemaColor.onSurface)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(item.when)
                        .font(CinemaFont.dynamicLabel(.medium))
                        .monospacedDigit()
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                    if let overview {
                        Text(overview)
                            .font(CinemaFont.dynamicBody)
                            .foregroundStyle(CinemaColor.onSurface)
                            .padding(.top, CinemaSpacing.spacing2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(CinemaSpacing.spacing5)
        .background(CinemaColor.surface.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    #endif

    #if os(tvOS)
    private var tvOSBody: some View {
        ZStack {
            CinemaColor.surface.ignoresSafeArea()
            VStack(spacing: 0) {
                tvHeader
                ScrollView {
                    VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
                        Text(item.when)
                            .font(.system(size: CinemaScale.pt(20), weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                        if let overview {
                            // Focusable so the remote can reach and scroll a
                            // long overview (`EpisodeOverviewSheet`'s prose).
                            Text(overview)
                                .font(CinemaFont.body)
                                .frame(maxWidth: CinemaTVLayout.readingMaxWidth, alignment: .leading)
                                .tvFocusableProse()
                                .focusable()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, CinemaTVLayout.pagePadding)
                    .padding(.bottom, CinemaSpacing.spacing8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .tvCoverColorScheme()
        .onExitCommand { dismiss() }
    }

    private var tvHeader: some View {
        HStack(alignment: .center) {
            Text(item.title)
                .font(CinemaFont.headline(.large))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: CinemaSpacing.spacing6)
            CinemaButton(title: loc.localized("action.done"), style: .accent) {
                dismiss()
            }
            .frame(width: CinemaTVLayout.ctaWidth)
        }
        .padding(.horizontal, CinemaTVLayout.pagePadding)
        .padding(.top, CinemaSpacing.spacing8)
        .padding(.bottom, CinemaSpacing.spacing5)
        // The header is a section: Up from the prose reaches Done, and with
        // no overview Done is the only focusable.
        .focusSection()
    }
    #endif
}

private extension View {
    /// tvOS: focusable without a focus effect, so a state with no control
    /// still holds focus on this page. No-op on iOS.
    @ViewBuilder
    func tvFocusAnchor() -> some View {
        #if os(tvOS)
        self.focusable().focusEffectDisabled()
        #else
        self
        #endif
    }
}
