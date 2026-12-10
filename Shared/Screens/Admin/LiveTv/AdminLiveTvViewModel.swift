import Foundation
import Observation
import OSLog
import CinemaxKit
import JellyfinAPI

private let logger = Logger(subsystem: "com.cinemax", category: "AdminLiveTv")

/// Administration → « TV en direct »: the server's channel sources (list, add
/// an M3U list, remove) and its programme guides (list, add an XMLTV guide
/// and link the channels to it by name, remove). HDHomeRun sources already on
/// the server are listed and removable, not addable here. Compiled on both platforms: iOS draws it
/// in `AdminLiveTvScreen` (iOS only); Apple TV gets its own page in Réglages
/// → « TV en direct » (library hub, lot 6) — the one admin exception on tvOS.
@MainActor @Observable
final class AdminLiveTvViewModel {
    var sources: [LiveTvSource] = []
    /// Starts TRUE (admin loading-state RULE): a `false` start drew the empty
    /// state for a frame before the spinner.
    var isLoading = true
    var errorMessage: String?

    // Add form
    var showAddSheet = false
    var draftAddress = ""
    var draftName = ""
    var draftTunerCount = 0
    /// Set by a submit with an address that cannot be sent; cleared by editing it.
    var addressProblem: LiveTvSourceAddress.Problem?
    var addErrorMessage: String?
    var isAdding = false
    /// A source was added during this visit: the screen says where its
    /// channels will show up.
    var didAddSource = false

    // Removal
    var pendingRemoval: LiveTvSource?
    var isRemoving = false
    var removeErrorMessage: String?

    // Guides
    var guides: [LiveTvGuide] = []
    /// The guides could not be read — the sources are shown all the same.
    var guidesErrorMessage: String?
    var showAddGuideSheet = false
    /// The form was closed (« Annuler », Apple TV's Menu) while its add was
    /// still running: the add's outcome must come as a toast.
    private(set) var addGuideFormClosedEarly = false
    var draftGuideAddress = ""
    var guideAddressProblem: LiveTvSourceAddress.Problem?
    var addGuideErrorMessage: String?
    /// nil = no guide add in flight.
    var guideAddStep: GuideAddStep?
    var isAddingGuide: Bool { guideAddStep != nil }
    /// The guide whose channels « Relier les chaînes » is linking again.
    var relinkingGuideId: String?
    /// Its progress (`.linking` only).
    var relinkStep: GuideAddStep?
    /// One guide operation at a time: an add, or a re-link.
    var isGuideBusy: Bool { isAddingGuide || relinkingGuideId != nil }
    /// What the last add or re-link linked, for the note under the guides.
    var guideLinkResult: GuideLinkResult?
    var pendingGuideRemoval: LiveTvGuide?
    var isRemovingGuide = false
    var removeGuideErrorMessage: String?
    /// The process's guide-refresh watch (`LiveTvStore.guideRefresh`, set by
    /// the screen before its first load; a test keeps its own). It outlives
    /// this screen: leaving mid-refresh must not skip the end's cache drop.
    var guideMonitor: LiveTvGuideRefreshMonitor
    /// The server's guide refresh as last polled; nil = not watched.
    var guideRefresh: LiveTvGuideRefreshReading.Phase? { guideMonitor.phase }
    var guideRefreshTask: Task<Void, Never>? { guideMonitor.task }
    /// The « Le guide se charge… » line: a refresh is watched AND the server
    /// has a guide (a source change runs the same task without one).
    var showsGuideRefresh: Bool { guideRefresh != nil && !guides.isEmpty }

    enum GuideAddStep: Equatable {
        /// `POST /LiveTv/ListingProviders`, then the server reading the guide.
        case adding
        /// Posting link number `done` (1-based) of `total`.
        case linking(done: Int, total: Int)
    }

    struct GuideLinkResult: Equatable {
        /// Server channels fed by the guide: the links the server already
        /// held plus the ones just posted.
        var linked = 0
        /// Every server channel the guide could feed.
        var total = 0
        /// Link POSTs that failed.
        var failed = 0
        /// The guide's channels could not be read (the guide is kept).
        var unreadable = false
        /// Right after an add (« Guide ajouté, mais… ») or a re-link.
        var afterAdd = true
    }

    /// How a watched guide refresh ended.
    enum GuideRefreshOutcome: Equatable {
        case completed, failed
        /// Nothing to announce: never seen running within the wait limit, or
        /// no guide on the server.
        case notSeen
    }

    /// What the watch does once the refresh ends — wired by the screen with
    /// process singletons only (it may run after the screen is gone): drop the
    /// guide caches (`invalidateLiveTvGuide`), re-read the channels and the
    /// airing list, toast. nil (a test) does nothing.
    @ObservationIgnored var onGuideRefreshEnded: (@MainActor @Sendable (GuideRefreshOutcome) async -> Void)?
    /// The signed-in session (`AppState.activeAccountKey`, server + user),
    /// wired by the screen: the watch stops by itself once it changes. nil (a
    /// test) checks nothing.
    @ObservationIgnored var currentSession: LiveTvGuideRefreshMonitor.SessionNow?

    /// The scheduled task that rebuilds the channel list and the guide.
    nonisolated static let refreshGuideTaskKey = "RefreshGuide"

    // Channel re-read after a change
    /// Re-reads the app's channel list (`LiveTvStore.refresh`), wired by the
    /// screen. `nil` (a test, a host that wires nothing) schedules nothing.
    @ObservationIgnored var refreshChannels: (@MainActor @Sendable () async -> Void)?
    /// Drops the client's cached channel list (`LiveTvAPI.invalidateLiveTvChannels`),
    /// wired by the screen and called before EACH re-read: the immediate read
    /// caches (60 s) the server's answer from before it finished the change,
    /// and the delayed read would otherwise be served from that cache.
    @ObservationIgnored var invalidateChannels: (@MainActor @Sendable () -> Void)?
    /// The ONE re-read after an add or a removal: now, then once more after
    /// `channelRefreshDelay` — the server reads a new list, and rebuilds the
    /// guide after a removal, in the background, so the first read often
    /// predates the change. A newer change cancels it and starts its own; leaving
    /// the screen does not (the second read is what brings the « TV » tab).
    @ObservationIgnored private(set) var channelRefreshTask: Task<Void, Never>?
    private let channelRefreshDelay: Duration

    init(
        channelRefreshDelay: Duration = .seconds(30),
        guideRefreshPollInterval: Duration = .seconds(5),
        guideRefreshWaitLimit: Int = 12
    ) {
        self.channelRefreshDelay = channelRefreshDelay
        self.guideMonitor = LiveTvGuideRefreshMonitor(pollInterval: guideRefreshPollInterval,
                                                      waitLimit: guideRefreshWaitLimit)
    }

    /// Nothing at all on the server — no source and no guide (a guide left
    /// without a source is still listed, so it can be removed).
    var isEmpty: Bool {
        !isLoading && errorMessage == nil && sources.isEmpty && guides.isEmpty
    }

    /// Who sees the screen: an administrator whose policy ALSO grants Live TV
    /// management — the server refuses the calls otherwise. An absent policy or
    /// flag reads as no.
    static func canManage(_ policy: UserPolicy?) -> Bool {
        LiveTvSettingsVisibility.canManage(policy)
    }

    /// Where the post-add note sends the user: the « TV » tab when the bar
    /// holds it, else the custom menu (iPhone and iPad, or a customised Apple TV
    /// menu, R2). Built from the labels the app shows, so it cannot drift.
    static func addedNotePlace(tabIDs: [String], loc: LocalizationManager) -> String {
        if tabIDs.contains(MenuEntry.liveTvID) {
            return loc.localized("admin.liveTv.add.where.tab", loc.localized("tab.liveTV"))
        }
        return loc.localized("admin.liveTv.add.where.menu", loc.localized("tab.settings"),
                             loc.localized("settings.interface"), loc.localized("settings.interface.menu"))
    }

    // MARK: - How a source reads (both screens)

    /// The row's glyph: a list for M3U, an antenna for a tuner.
    static func icon(for kind: LiveTvSource.Kind) -> String {
        switch kind {
        case .m3u: "list.bullet.rectangle"
        case .hdHomeRun, .other: "antenna.radiowaves.left.and.right"
        }
    }

    /// « Liste M3U », « HDHomeRun », or the server's own name for the type.
    static func typeLabel(for kind: LiveTvSource.Kind, loc: LocalizationManager) -> String {
        switch kind {
        case .m3u: loc.localized("admin.liveTv.type.m3u")
        case .hdHomeRun: "HDHomeRun"
        case .other(let name): name.isEmpty ? loc.localized("admin.liveTv.type.unknown") : name
        }
    }

    /// « Flux illimités » at 0 (Jellyfin's no-limit), else the counted line.
    static func streamsLabel(_ count: Int, loc: LocalizationManager) -> String {
        count == 0 ? loc.localized("admin.liveTv.streams.unlimited") : loc.counted("admin.liveTv.streams", count)
    }

    /// The removal dialog's message: the name, or the SHOWN address (no query,
    /// no credentials) when the source has none; a tuner's adds that it can
    /// only be re-added from the web.
    static func removalMessage(for source: LiveTvSource, loc: LocalizationManager) -> String {
        let name = source.displayName
        let message = loc.localized("admin.liveTv.remove.message", name)
        guard source.kind != .m3u else { return message }
        return message + "\n\n" + loc.localized("admin.liveTv.remove.notReAddable")
    }

    // MARK: - Load

    func load(using apiClient: any AdminAPI, loc: LocalizationManager) async {
        isLoading = sources.isEmpty
        errorMessage = nil
        defer { isLoading = false }
        do {
            sources = try await apiClient.getLiveTvSources()
        } catch {
            logger.error("Live TV sources load failed: \(error, privacy: .public)")
            errorMessage = loc.userFacingMessage(for: error)
            return
        }
        await loadGuides(using: apiClient, loc: loc)
        // A refresh already running (an add made a moment ago, the server's
        // own daily run) is shown too: the state comes from the server, not
        // from what this screen started.
        if !guideMonitor.isWatching {
            await followGuideRefresh(.resume, using: apiClient)
        }
    }

    /// The guides alone; a failure leaves the sources on screen.
    func loadGuides(using apiClient: any AdminAPI, loc: LocalizationManager) async {
        do {
            guides = try await apiClient.getLiveTvGuides()
            guidesErrorMessage = nil
        } catch {
            logger.error("Live TV guides load failed: \(error, privacy: .public)")
            guidesErrorMessage = loc.userFacingMessage(for: error)
        }
    }

    // MARK: - Add

    /// The streams count one step up or down, held to the iOS `Stepper`'s
    /// range (0 = « Illimité », Jellyfin's no-limit) — the Apple TV form's
    /// − / + buttons, which clamp rather than disable (a disabled button
    /// would drop the focus).
    nonisolated static func steppedTunerCount(_ current: Int, by delta: Int) -> Int {
        min(max(current + delta, 0), 99)
    }

    /// Opens a fresh form — ignored while an add is in flight: resetting the
    /// drafts then would rewrite the form of the request still running (Apple
    /// TV can leave the form with Menu and come back to « Ajouter une source »).
    func beginAdd() {
        guard !isAdding else { return }
        draftAddress = ""
        draftName = ""
        draftTunerCount = 0
        addressProblem = nil
        addErrorMessage = nil
        showAddSheet = true
    }

    /// Adds the drafted M3U list, then reloads. `false` keeps the form open
    /// with its error. The server queues its own guide refresh on an add.
    func add(using apiClient: any AdminAPI, loc: LocalizationManager) async -> Bool {
        addErrorMessage = nil
        let address: String
        switch LiveTvSourceAddress.validated(draftAddress) {
        case .success(let value):
            address = value
            addressProblem = nil
        case .failure(let problem):
            addressProblem = problem
            return false
        }
        isAdding = true
        defer { isAdding = false }
        do {
            try await apiClient.addLiveTvM3USource(url: address, name: draftName, tunerCount: draftTunerCount)
        } catch JellyfinError.liveTvSourceUnreadable {
            addErrorMessage = loc.localized("admin.liveTv.add.unreadable")
            return false
        } catch {
            logger.error("Live TV source add failed: \(error, privacy: .public)")
            addErrorMessage = loc.userFacingMessage(for: error)
            return false
        }
        didAddSource = true
        showAddSheet = false
        await load(using: apiClient, loc: loc)
        scheduleChannelRefresh()
        return true
    }

    // MARK: - Remove

    /// Removes the source, starts the guide refresh the server does not run on
    /// its own after a removal (its channels would stay listed until the next
    /// daily run — measured on 10.11), then reloads.
    func remove(_ source: LiveTvSource, using apiClient: any AdminAPI, loc: LocalizationManager) async -> Bool {
        isRemoving = true
        removeErrorMessage = nil
        defer { isRemoving = false }
        do {
            try await apiClient.removeLiveTvSource(id: source.id)
        } catch {
            logger.error("Live TV source removal failed: \(error, privacy: .public)")
            removeErrorMessage = loc.userFacingMessage(for: error)
            return false
        }
        // The « channels will appear » note was about an add; it would read
        // as wrong right after a removal.
        didAddSource = false
        await startGuideRefresh(using: apiClient)
        await load(using: apiClient, loc: loc)
        scheduleChannelRefresh()
        return true
    }

    // MARK: - Guides

    /// Opens a fresh guide form — ignored while a guide operation is in
    /// flight (`beginAdd`'s reason).
    func beginAddGuide() {
        guard !isGuideBusy else { return }
        addGuideFormClosedEarly = false
        draftGuideAddress = ""
        guideAddressProblem = nil
        addGuideErrorMessage = nil
        showAddGuideSheet = true
    }

    /// Adds the drafted XMLTV guide, links the server's channels to it by
    /// name (`GuideChannelMatcher`, never overwriting a link the server
    /// holds), then follows the guide refresh. `false` keeps the form open
    /// with its error. A guide the server says it CANNOT READ
    /// (`liveTvGuideUnreadable`) is removed again, so a retry starts clean;
    /// any other failure of the channel read (a timeout on a large guide, a
    /// one-off error) keeps the guide — saved and usable — and the note says
    /// the linking failed (« Relier les chaînes » retries it).
    func addGuide(using apiClient: any AdminAPI, loc: LocalizationManager) async -> Bool {
        addGuideErrorMessage = nil
        let address: String
        switch LiveTvSourceAddress.validated(draftGuideAddress) {
        case .success(let value):
            address = value
            guideAddressProblem = nil
        case .failure(let problem):
            guideAddressProblem = problem
            return false
        }
        guard !isGuideBusy else { return false }
        guideAddStep = .adding
        defer { guideAddStep = nil }
        let guide: LiveTvGuide
        do {
            guide = try await apiClient.addLiveTvXmltvGuide(url: address)
        } catch {
            addGuideErrorMessage = Self.guideAddMessage(for: error, loc: loc)
            return false
        }
        let channels: LiveTvGuideChannels
        do {
            channels = try await apiClient.getLiveTvGuideChannels(guideId: guide.id)
        } catch JellyfinError.liveTvGuideUnreadable {
            addGuideErrorMessage = loc.localized("admin.liveTv.guide.add.unreadable")
            // Saved but unusable (an unreachable address is saved without
            // being read): taken back off. If THAT fails, the guide is still
            // listed — said so, or a retry would add a second one.
            do { try await apiClient.removeLiveTvGuide(id: guide.id) } catch {
                logger.error("Live TV guide rollback failed: \(error, privacy: .public)")
                addGuideErrorMessage = loc.localized("admin.liveTv.guide.add.unreadableStillListed")
            }
            await loadGuides(using: apiClient, loc: loc)
            return false
        } catch {
            logger.error("Live TV guide channels read failed after an add: \(error, privacy: .public)")
            guideLinkResult = GuideLinkResult(unreadable: true, afterAdd: true)
            showAddGuideSheet = false
            await loadGuides(using: apiClient, loc: loc)
            // The add queued the server's refresh itself.
            await followGuideRefresh(.expect, using: apiClient)
            return true
        }
        guideLinkResult = await postLinks(channels, guideId: guide.id, afterAdd: true, using: apiClient) {
            self.guideAddStep = $0
        }
        showAddGuideSheet = false
        await loadGuides(using: apiClient, loc: loc)
        await followGuideRefresh(.start, using: apiClient)
        return true
    }

    /// « Relier les chaînes » on a guide already on the server: its channels
    /// read again, the matcher's links posted, the refresh followed — also the
    /// retry of an add whose linking failed.
    func relinkGuide(_ guide: LiveTvGuide, using apiClient: any AdminAPI) async {
        guard !isGuideBusy else { return }
        relinkingGuideId = guide.id
        relinkStep = nil
        defer {
            relinkingGuideId = nil
            relinkStep = nil
        }
        let channels: LiveTvGuideChannels
        do {
            channels = try await apiClient.getLiveTvGuideChannels(guideId: guide.id)
        } catch {
            logger.error("Live TV guide channels read failed: \(error, privacy: .public)")
            guideLinkResult = GuideLinkResult(unreadable: true, afterAdd: false)
            return
        }
        guideLinkResult = await postLinks(channels, guideId: guide.id, afterAdd: false, using: apiClient) {
            self.relinkStep = $0
        }
        await followGuideRefresh(.start, using: apiClient)
    }

    /// Posts the matcher's links ONE BY ONE (each makes the server cancel
    /// and re-queue its refresh), reporting `.linking(done:total:)` 1-based.
    private func postLinks(
        _ channels: LiveTvGuideChannels, guideId: String, afterAdd: Bool, using apiClient: any AdminAPI,
        step: (GuideAddStep) -> Void
    ) async -> GuideLinkResult {
        let links = GuideChannelMatcher.links(for: channels)
        var posted = 0
        for (index, link) in links.enumerated() {
            step(.linking(done: index + 1, total: links.count))
            do {
                try await apiClient.linkLiveTvGuideChannel(
                    guideId: guideId, tunerChannelId: link.tunerChannelId, guideChannelId: link.guideChannelId)
                posted += 1
            } catch {
                logger.error("Live TV guide link failed: \(error, privacy: .public)")
            }
        }
        return GuideLinkResult(
            linked: GuideChannelMatcher.alreadyLinkedCount(channels) + posted,
            total: channels.tunerChannels.count,
            failed: links.count - posted,
            afterAdd: afterAdd)
    }

    /// The note under the guides: how many channels the guide feeds (and,
    /// while the refresh runs, that it is loading), that nothing matched (the
    /// guide is kept), or that the linking FAILED — never « nothing matched »
    /// for links the server refused.
    static func guideLinkMessage(_ result: GuideLinkResult, refreshing: Bool, loc: LocalizationManager) -> String {
        guideLinkMessage(result, refreshing: refreshing, languageCode: loc.languageCode) { loc.localized($0) }
    }

    /// The same, from a table lookup — what a test pins to the French table
    /// without touching the app's language setting.
    nonisolated static func guideLinkMessage(
        _ result: GuideLinkResult, refreshing: Bool, languageCode: String, table: (String) -> String
    ) -> String {
        func plural(_ key: String, _ count: Int) -> String {
            LocalizationManager.usesSingular(count, languageCode: languageCode) ? key + ".one" : key
        }
        if result.unreadable || (result.linked == 0 && result.failed > 0) {
            return table(result.afterAdd ? "admin.liveTv.guide.linkFailed.added" : "admin.liveTv.guide.linkFailed")
        }
        guard result.linked > 0 else { return table("admin.liveTv.guide.noMatch") }
        var text = String(format: table(plural("admin.liveTv.guide.linked", result.linked)), result.linked, result.total)
        if result.failed > 0 {
            text += " " + String(format: table(plural("admin.liveTv.guide.someFailed", result.failed)), result.failed)
        }
        if refreshing { text += " " + table("admin.liveTv.guide.loadingNote") }
        return text
    }

    /// Closes the guide form; while its add runs, marks it so the outcome is
    /// toasted when it lands (iOS « Annuler », Apple TV Menu).
    func closeAddGuideForm() {
        if isAddingGuide { addGuideFormClosedEarly = true }
        showAddGuideSheet = false
    }

    /// An add whose form is no longer on screen: EVERY outcome as a toast —
    /// the link note (success, or « added but not linked »), or the error.
    static func announceGuideAdd(ok: Bool, viewModel: AdminLiveTvViewModel, toasts: ToastCenter, loc: LocalizationManager) {
        guard ok else {
            toasts.error(viewModel.addGuideErrorMessage ?? loc.localized("error.generic"))
            return
        }
        guard let result = viewModel.guideLinkResult else {
            toasts.success(loc.localized("admin.liveTv.guide.added"))
            return
        }
        let note = guideLinkMessage(result, refreshing: false, loc: loc)
        if result.unreadable || (result.linked == 0 && result.failed > 0) {
            toasts.error(note)
        } else {
            toasts.success(loc.localized("admin.liveTv.guide.added"), message: note)
        }
    }

    /// The progress line while the links are posted: « 1 sur N » to « N sur N ».
    static func guideAddProgress(_ step: GuideAddStep?, loc: LocalizationManager) -> String? {
        guard case .linking(let done, let total)? = step, total > 0 else { return nil }
        return loc.localized("admin.liveTv.guide.add.linking", min(max(done, 1), total), total)
    }

    /// « Le guide se charge… », with the server's percentage when it gives one.
    static func guideRefreshLabel(_ phase: LiveTvGuideRefreshReading.Phase, loc: LocalizationManager) -> String {
        if case .running(let percent?) = phase {
            return loc.localized("admin.liveTv.guide.refreshing.percent", Int(percent.rounded()))
        }
        return loc.localized("admin.liveTv.guide.refreshing")
    }

    /// The row's title: the shown address (no query, no credentials), else
    /// the guide's type for an account-based guide.
    nonisolated static func guideTitle(_ guide: LiveTvGuide) -> String {
        guide.displayAddress.isEmpty ? guide.type : guide.displayAddress
    }

    /// « Guide XMLTV », or the server's own name for the type.
    static func guideTypeLabel(_ guide: LiveTvGuide, loc: LocalizationManager) -> String {
        guide.isXmltv ? loc.localized("admin.liveTv.guide.type.xmltv")
            : (guide.type.isEmpty ? loc.localized("admin.liveTv.type.unknown") : guide.type)
    }

    static func guideRemovalMessage(_ guide: LiveTvGuide, loc: LocalizationManager) -> String {
        loc.localized("admin.liveTv.guide.remove.message", guideTitle(guide))
    }

    /// Removes a guide, then follows the refresh the server queues by itself;
    /// its end drops the Live TV caches and re-reads the store (the process
    /// watch, whatever screen is up by then).
    func removeGuide(_ guide: LiveTvGuide, using apiClient: any AdminAPI, loc: LocalizationManager) async -> Bool {
        isRemovingGuide = true
        removeGuideErrorMessage = nil
        defer { isRemovingGuide = false }
        do {
            try await apiClient.removeLiveTvGuide(id: guide.id)
        } catch {
            logger.error("Live TV guide removal failed: \(error, privacy: .public)")
            removeGuideErrorMessage = loc.userFacingMessage(for: error)
            return false
        }
        guideLinkResult = nil
        await loadGuides(using: apiClient, loc: loc)
        await followGuideRefresh(.expect, using: apiClient)
        return true
    }

    private static func guideAddMessage(for error: Error, loc: LocalizationManager) -> String {
        if case JellyfinError.liveTvGuideUnreadable = error {
            return loc.localized("admin.liveTv.guide.add.unreadable")
        }
        logger.error("Live TV guide add failed: \(error, privacy: .public)")
        return loc.userFacingMessage(for: error)
    }

    // MARK: - Guide refresh

    enum GuideRefreshFollow {
        /// After the links: start the task unless it already runs (the link
        /// POSTs re-queue it), then watch.
        case start
        /// After an add or a removal: the server queued it itself — watch.
        case expect
        /// When the screen shows: watch only a run already in progress.
        case resume
    }

    /// Reads the `RefreshGuide` task once and acts per `mode`. Best effort.
    func followGuideRefresh(_ mode: GuideRefreshFollow, using apiClient: any AdminAPI) async {
        do {
            let tasks = try await apiClient.getScheduledTasks(includeHidden: true)
            guard let task = tasks.first(where: { $0.key == Self.refreshGuideTaskKey }), let id = task.id else {
                logger.notice("RefreshGuide task not found; the guide loads on the next scheduled run")
                return
            }
            let running = task.state == .running || task.state == .cancelling
            if mode == .resume, !running { return }
            if mode == .start, !running { try await apiClient.startTask(id: id) }
            // No guide (a source change, the last guide removed, the daily
            // run): the caches are still re-read at the end, nothing is said.
            guideMonitor.watch(.init(taskId: id, baselineEnd: task.lastExecutionResult?.endTimeUtc,
                                     sawRunning: running, announces: !guides.isEmpty, session: currentSession?()),
                               using: apiClient, currentSession: currentSession, onEnded: onGuideRefreshEnded)
        } catch {
            logger.error("RefreshGuide read failed: \(error, privacy: .public)")
        }
    }

    nonisolated static func reading(_ task: TaskInfo, baselineEnd: Date?, sawRunning: Bool) -> LiveTvGuideRefreshReading.Phase {
        let lastResult: LiveTvGuideRefreshReading.LastResult? = switch task.lastExecutionResult?.status {
        case .completed?: .completed
        case .failed?, .aborted?: .failed
        case .cancelled?: .cancelled
        case nil: nil
        }
        return LiveTvGuideRefreshReading.phase(
            isRunning: task.state == .running || task.state == .cancelling,
            percent: task.currentProgressPercentage,
            last: .init(end: task.lastExecutionResult?.endTimeUtc, result: lastResult),
            baselineEnd: baselineEnd,
            sawRunning: sawRunning)
    }

    // MARK: - Channel re-read

    private func scheduleChannelRefresh() {
        guard let refresh = refreshChannels else { return }
        channelRefreshTask?.cancel()
        let delay = channelRefreshDelay
        let invalidate = invalidateChannels
        channelRefreshTask = Task {
            invalidate?()
            await refresh()
            do { try await Task.sleep(for: delay) } catch { return }
            invalidate?()
            await refresh()
        }
    }

    /// Best effort: a failure here never reports the removal as failed.
    private func startGuideRefresh(using apiClient: any AdminAPI) async {
        do {
            let tasks = try await apiClient.getScheduledTasks(includeHidden: true)
            guard let id = tasks.first(where: { $0.key == Self.refreshGuideTaskKey })?.id else {
                logger.notice("RefreshGuide task not found; channels refresh on the next scheduled run")
                return
            }
            try await apiClient.startTask(id: id)
        } catch {
            logger.error("RefreshGuide start failed: \(error, privacy: .public)")
        }
    }
}

/// What both screens do once a watched guide refresh ends: the guide caches
/// dropped (`invalidateLiveTvGuide`: channels, airing list, schedules), the
/// app's channel list and airing list re-read — so the « TV » tab fills
/// without a relaunch — then a toast when the run was seen.
@MainActor
enum AdminLiveTvGuideRefreshEnd {
    static func apply(
        _ outcome: AdminLiveTvViewModel.GuideRefreshOutcome,
        liveTv: LiveTvStore, appState: AppState, toasts: ToastCenter, loc: LocalizationManager
    ) async {
        appState.apiClient.invalidateLiveTvGuide()
        await liveTv.refresh(using: appState)
        await liveTv.refreshAiring(using: appState)
        switch outcome {
        case .completed: toasts.success(loc.localized("admin.liveTv.guide.refreshed"))
        case .failed: toasts.error(loc.localized("admin.liveTv.guide.refreshFailed"))
        case .notSeen: break
        }
    }
}

/// The server's `RefreshGuide` run, watched for the whole PROCESS — one per
/// app, held by `LiveTvStore.guideRefresh` (a test's view model keeps its
/// own). It outlives the admin screen on purpose: a guide removed, then the
/// « TV » tab opened at once, left the page on the old programmes for as long
/// as its next read was due (a programme's end — 15+ minutes on the
/// simulator), because the watch that drops the caches died with the screen.
/// Polls every `pollInterval` until `LiveTvGuideRefreshReading` says the run
/// ended (or `waitLimit` polls read « not running yet »), then calls the
/// `onEnded` it was handed (process singletons only). A second `watch` of the
/// task already watched (a screen shown again) joins it: one poll, one end.
@MainActor @Observable
final class LiveTvGuideRefreshMonitor {
    typealias Outcome = AdminLiveTvViewModel.GuideRefreshOutcome
    typealias EndAction = @MainActor @Sendable (Outcome) async -> Void
    /// The session now (`serverId|userId`), read at every poll.
    typealias SessionNow = @MainActor @Sendable () -> String?

    private(set) var phase: LiveTvGuideRefreshReading.Phase?
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var taskId: String?
    @ObservationIgnored private var session: String?
    @ObservationIgnored private var announces = false
    @ObservationIgnored private var onEnded: EndAction?
    /// Bumped by every new watch and by `cancel`: a poll of an older run
    /// never touches the state of a newer one.
    @ObservationIgnored private var run = 0
    private let pollInterval: Duration
    private let waitLimit: Int

    init(pollInterval: Duration = .seconds(5), waitLimit: Int = 12) {
        self.pollInterval = pollInterval
        self.waitLimit = waitLimit
    }

    var isWatching: Bool { task != nil }

    /// What a watch starts from: the task, its last end when read, whether
    /// it was already running, whether its end is announced (a guide on the
    /// server), and the session it belongs to (`serverId|userId`).
    struct Start {
        let taskId: String
        let baselineEnd: Date?
        let sawRunning: Bool
        let announces: Bool
        var session: String?
    }

    /// Sign-out, account or server switch (`LiveTvStore.reset`): the watch is
    /// dropped whole — no further read, no end action, no toast, no cache
    /// work on the next session; a later watch starts fresh.
    func cancel() {
        run &+= 1
        task?.cancel()
        task = nil
        taskId = nil
        session = nil
        announces = false
        onEnded = nil
        if phase != nil { phase = nil }
    }

    /// Starts polling, or JOINS the watch of the same task in the same
    /// session. `currentSession` is read at every poll: once it no longer
    /// names the session the watch started in, the watch stops by itself,
    /// silently.
    func watch(_ start: Start, using apiClient: any AdminAPI, currentSession: SessionNow? = nil, onEnded: EndAction?) {
        if task != nil, taskId == start.taskId, session == start.session {
            announces = announces || start.announces
            if let onEnded { self.onEnded = onEnded }
            return
        }
        cancel()
        let myRun = run
        let taskId = start.taskId
        let baselineEnd = start.baselineEnd
        let session = start.session
        self.taskId = taskId
        self.session = session
        self.announces = start.announces
        self.onEnded = onEnded
        phase = start.sawRunning ? .running(percent: nil) : .waiting
        let interval = pollInterval
        let waitLimit = waitLimit
        let sawRunning = start.sawRunning
        task = Task { [weak self] in
            var seen = sawRunning
            var waitingPolls = 0
            while !Task.isCancelled {
                guard let self, self.owns(myRun, session: session, currentSession) else { return }
                var phase = LiveTvGuideRefreshReading.Phase.waiting
                do {
                    let read = try await apiClient.getScheduledTask(id: taskId)
                    phase = AdminLiveTvViewModel.reading(read, baselineEnd: baselineEnd, sawRunning: seen)
                } catch {
                    logger.notice("RefreshGuide poll failed: \(error, privacy: .public)")
                }
                guard !Task.isCancelled, self.owns(myRun, session: session, currentSession) else { return }
                let outcome: Outcome?
                switch phase {
                case .running:
                    seen = true
                    waitingPolls = 0
                    outcome = nil
                case .waiting:
                    waitingPolls += 1
                    outcome = waitingPolls > waitLimit ? .notSeen : nil
                case .finished(let succeeded):
                    outcome = succeeded ? .completed : .failed
                }
                if let outcome {
                    let action = self.onEnded
                    let said = self.announces ? outcome : .notSeen
                    self.cancel()
                    await action?(said)
                    return
                }
                self.phase = phase
                do { try await Task.sleep(for: interval) } catch { return }
            }
        }
    }

    /// Still this run, and still its session; otherwise the watch is let go
    /// (dropped whole when it is still the current run).
    private func owns(_ myRun: Int, session: String?, _ currentSession: SessionNow?) -> Bool {
        guard run == myRun else { return false }
        if let currentSession, currentSession() != session {
            cancel()
            return false
        }
        return true
    }
}
