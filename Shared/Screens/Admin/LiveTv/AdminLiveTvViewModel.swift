import Foundation
import Observation
import OSLog
import CinemaxKit
import JellyfinAPI

private let logger = Logger(subsystem: "com.cinemax", category: "AdminLiveTv")

/// Administration → « TV en direct »: the server's channel sources (list, add
/// an M3U list, remove) and its programme guides (list, add an XMLTV guide,
/// remove). The channels are linked to the guides by name automatically —
/// after a guide add, and for every listed guide after a source add or
/// removal; « Actualiser les programmes » reruns it by hand. HDHomeRun sources already on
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

    /// The setup assistant (channels → guide → summary), offered only while
    /// nothing is configured (`beginSetup`).
    var showSetupAssistant = false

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
    /// The process's linking owner (`LiveTvStore.guideLinker`, set by the
    /// screen before its first load; a test keeps its own): every re-link
    /// run (« Actualiser les programmes », the automatic run after a source
    /// change), the « one guide operation at a time » state and the note
    /// under the guides. It outlives this screen, so a screen shown again
    /// sees a run still going — and its outcome.
    var guideLinker = LiveTvGuideLinker()
    /// The guide whose channels are being linked again (manual or automatic).
    var relinkingGuideId: String? { guideLinker.linkingGuideId }
    /// Its progress (`.linking` only).
    var relinkStep: GuideAddStep? { guideLinker.step }
    /// The automatic run after a source change is going through the guides.
    var isAutoLinking: Bool { guideLinker.isAutoLinking }
    /// One guide operation at a time, for the whole process: an add, a
    /// re-link, or the automatic run.
    var isGuideBusy: Bool { isAddingGuide || guideLinker.isBusy }
    /// What the last add or linking found, for the note under the guides.
    var guideLinkResult: GuideLinkResult? {
        get { guideLinker.result }
        set { guideLinker.result = newValue }
    }
    /// The automatic linking after a source change, exposed so a test awaits it.
    var autoLinkTask: Task<Void, Never>? { guideLinker.autoTask }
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
        /// The guide's links being written — in ONE write, so no « n of N ».
        case linking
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
    /// wired by the screen: the watch stops by itself once it changes, and so
    /// does an add or a removal (`stillIn`). nil (a test) checks nothing.
    @ObservationIgnored var currentSession: LiveTvGuideRefreshMonitor.SessionNow?

    /// Whether the session is still `session` — read at the start of an add
    /// or a removal, checked after each of its awaits. The API client is ONE
    /// object repointed in place on an account or server switch, so a call
    /// made after the change goes to the NEW session: once it changed, the
    /// operation stops — no further read, no write (TV-3, 16/12).
    func stillIn(_ session: String?) -> Bool {
        currentSession.map { $0() == session } ?? true
    }

    /// Runs an add or a removal, then announces its outcome (toast, page
    /// change) — in the session that asked for it only: after a switch or a
    /// sign-out the server may well have done it, but « Source ajoutée » in
    /// another account speaks of nothing that account did (24/12). The one
    /// way a screen announces these four operations.
    func announcing<Outcome>(_ operation: () async -> Outcome, _ announce: (Outcome) -> Void) async {
        let session = currentSession?()
        let outcome = await operation()
        guard stillIn(session) else { return }
        announce(outcome)
    }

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

    /// Bumped by every `load`: only the latest one writes (`isCurrent`).
    @ObservationIgnored private var loadGeneration = 0
    /// A load has run to its end (a list or an error) at least once.
    @ObservationIgnored private(set) var hasLoaded = false

    /// What is on screen is a finished read: « Configurer »'s request is
    /// decided on nothing else (`LiveTvSetupArrival.decision`).
    var isLoaded: Bool { hasLoaded && !isLoading }

    /// Reads the sources, then the guides. ONE load at a time, the latest
    /// wins: an older load still in flight writes nothing — no data, no
    /// error, no `isLoading` — over a newer one, and a CANCELLED load (its
    /// task gone, or the request answered -999) writes no data and no error;
    /// if it is still the latest and a read has finished before, it only
    /// stops the loader, which would otherwise stay up for good (an iOS pull
    /// on the empty list swaps the container to its loader, which can cancel
    /// the refresh); a model that never finished a read keeps it (the next
    /// appearance's `.task` loads again). On Apple TV
    /// the sources page appears, disappears and appears again within ~12 ms
    /// when « Configurer » brings Réglages forward: the first run's -999
    /// used to land as « Une erreur est survenue » over the second run's
    /// list (12/12).
    func load(using apiClient: any AdminAPI, loc: LocalizationManager) async {
        loadGeneration &+= 1
        let generation = loadGeneration
        func isLatest() -> Bool { generation == loadGeneration }
        func isCurrent() -> Bool { isLatest() && !Task.isCancelled }
        // A never-loaded model keeps its loader: stopping it would draw
        // « Aucune source / Configurer la TV » over a server nobody has read.
        func endCancelled() { if isLatest(), hasLoaded { isLoading = false } }
        isLoading = sources.isEmpty
        errorMessage = nil
        let fetched: [LiveTvSource]
        do {
            fetched = try await apiClient.getLiveTvSources()
        } catch {
            guard isCurrent(), !Self.isCancellation(error) else { return endCancelled() }
            logger.error("Live TV sources load failed: \(error, privacy: .public)")
            errorMessage = loc.userFacingMessage(for: error)
            isLoading = false
            hasLoaded = true
            return
        }
        guard isCurrent() else { return endCancelled() }
        sources = fetched
        await loadGuides(using: apiClient, loc: loc, isCurrent: isCurrent)
        guard isCurrent() else { return endCancelled() }
        isLoading = false
        hasLoaded = true
        // A refresh already running (an add made a moment ago, the server's
        // own daily run) is shown too: the state comes from the server, not
        // from what this screen started.
        if !guideMonitor.isWatching {
            await followGuideRefresh(.resume, using: apiClient)
        }
    }

    /// A request that was cancelled rather than answered: never an error to show.
    nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    /// The guides alone; a failure leaves the sources on screen.
    func loadGuides(using apiClient: any AdminAPI, loc: LocalizationManager) async {
        await loadGuides(using: apiClient, loc: loc, isCurrent: { true })
    }

    private func loadGuides(using apiClient: any AdminAPI, loc: LocalizationManager,
                            isCurrent: () -> Bool) async {
        do {
            let fetched = try await apiClient.getLiveTvGuides()
            guard isCurrent() else { return }
            guides = fetched
            guidesErrorMessage = nil
        } catch {
            guard isCurrent(), !Self.isCancellation(error) else { return }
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

    /// Opens the setup assistant — only while nothing is configured (no
    /// source, no guide, loaded without error) and no add is in flight.
    func beginSetup() {
        guard isEmpty, !isAdding, !isGuideBusy else { return }
        showSetupAssistant = true
    }

    /// What adding a source BY VALUE came to (the setup assistant's entry; the
    /// form's `add` maps it back onto its drafts).
    enum SourceAddOutcome: Equatable {
        /// `id`: the tuner the server saved, from its answer (nil if none).
        case added(id: String?)
        case invalid(LiveTvSourceAddress.Problem)
        /// Already user-facing (« liste illisible » or a mapped error).
        case refused(message: String)
    }

    /// A validated source about to be saved.
    private struct PendingSource {
        let address: String
        let name: String
        let tunerCount: Int
    }

    /// What adding a guide BY VALUE came to.
    enum GuideAddOutcome: Equatable {
        /// Includes « saved, linking failed » — the list's note says it.
        case added
        case invalid(LiveTvSourceAddress.Problem)
        /// `stillListed`: saved, unreadable, and the rollback failed too.
        case failed(message: String, stillListed: Bool)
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
        // The form closes at the save, before the reload (`onSaved`).
        let outcome = await performAddSource(PendingSource(address: address, name: draftName, tunerCount: draftTunerCount),
                                             using: apiClient, loc: loc, onSaved: { self.showAddSheet = false })
        switch outcome {
        case .added: return true
        case .refused(let message):
            addErrorMessage = message
            return false
        case .invalid(let problem):
            addressProblem = problem
            return false
        }
    }

    /// Adds an M3U list by value: touches none of the form's drafts, problems
    /// or sheet flag. Same sequence as `add`.
    func addSource(address: String, name: String, tunerCount: Int,
                   using apiClient: any AdminAPI, loc: LocalizationManager) async -> SourceAddOutcome {
        switch LiveTvSourceAddress.validated(address) {
        case .success(let value):
            return await performAddSource(PendingSource(address: value, name: name, tunerCount: tunerCount),
                                          using: apiClient, loc: loc, onSaved: {})
        case .failure(let problem):
            return .invalid(problem)
        }
    }

    /// The one sequence behind both entries. `onSaved` runs right after the
    /// server accepted the source, BEFORE the reload. Another session by the
    /// time the POST answers: added (where it was sent), nothing more.
    private func performAddSource(_ source: PendingSource,
                                  using apiClient: any AdminAPI, loc: LocalizationManager,
                                  onSaved: () -> Void) async -> SourceAddOutcome {
        isAdding = true
        defer { isAdding = false }
        let session = currentSession?()
        let id: String?
        do {
            id = try await apiClient.addLiveTvM3USource(url: source.address, name: source.name, tunerCount: source.tunerCount)
        } catch JellyfinError.liveTvSourceUnreadable {
            return .refused(message: loc.localized("admin.liveTv.add.unreadable"))
        } catch {
            logger.error("Live TV source add failed: \(error, privacy: .public)")
            return .refused(message: loc.userFacingMessage(for: error))
        }
        guard stillIn(session) else { return .added(id: id) }
        didAddSource = true
        onSaved()
        await load(using: apiClient, loc: loc)
        // The linking below would read the NEW session and link its guides.
        guard stillIn(session) else { return .added(id: id) }
        scheduleChannelRefresh()
        linkGuidesAfterSourceChange(using: apiClient)
        return .added(id: id)
    }

    /// The setup assistant takes back the tuner its add created — `id` is the
    /// one the server answered to that POST, never another — because the
    /// server lists no channel from it. Then reloads, so the list behind the
    /// assistant is empty again (« Configurer la TV »), and drops the « your
    /// channels will appear » note of the add. No guide refresh is started:
    /// the tuner gave no channel, nothing stale is left to clear. `false` =
    /// still on the server (logged; the assistant says so). `stillCurrent`
    /// false after the DELETE (sign-out, another account or server): removed,
    /// but nothing is written into this screen (review I-3).
    func withdrawSetupSource(id: String, using apiClient: any AdminAPI, loc: LocalizationManager,
                             stillCurrent: () -> Bool) async -> Bool {
        do {
            try await apiClient.removeLiveTvSource(id: id)
        } catch {
            logger.error("Live TV setup: removing the source with no channel failed: \(error, privacy: .public)")
            return false
        }
        guard stillCurrent() else { return true }
        didAddSource = false
        await load(using: apiClient, loc: loc)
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
        let session = currentSession?()
        do {
            try await apiClient.removeLiveTvSource(id: source.id)
        } catch {
            logger.error("Live TV source removal failed: \(error, privacy: .public)")
            removeErrorMessage = loc.userFacingMessage(for: error)
            return false
        }
        // Another session by now: removed, nothing started on the next one.
        guard stillIn(session) else { return true }
        // The « channels will appear » note was about an add; it would read
        // as wrong right after a removal.
        didAddSource = false
        await startGuideRefresh(using: apiClient, session: session)
        guard stillIn(session) else { return true }
        await load(using: apiClient, loc: loc)
        guard stillIn(session) else { return true }
        scheduleChannelRefresh()
        linkGuidesAfterSourceChange(using: apiClient)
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
    /// the linking failed (« Actualiser les programmes » retries it).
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
        // The form closes at the save, before the reload (`onSaved`).
        let outcome = await performAddGuide(validatedAddress: address, using: apiClient, loc: loc,
                                            onSaved: { self.showAddGuideSheet = false })
        switch outcome {
        case .added: return true
        case .failed(let message, _):
            addGuideErrorMessage = message
            return false
        case .invalid(let problem):
            guideAddressProblem = problem
            return false
        }
    }

    /// Adds an XMLTV guide by value (same sequence as `addGuide`): touches
    /// none of the form's drafts, problems, message or sheet flag. A busy guide
    /// operation answers `.failed` with the generic message.
    func addGuide(address: String, using apiClient: any AdminAPI, loc: LocalizationManager) async -> GuideAddOutcome {
        switch LiveTvSourceAddress.validated(address) {
        case .success(let value):
            guard !isGuideBusy else { return .failed(message: loc.localized("error.generic"), stillListed: false) }
            return await performAddGuide(validatedAddress: value, using: apiClient, loc: loc, onSaved: {})
        case .failure(let problem):
            return .invalid(problem)
        }
    }

    /// The one sequence behind both entries; the caller has checked the guide
    /// operation is not busy. `onSaved` runs once the guide is saved and read,
    /// BEFORE the guides reload. Another session after an await: it stops
    /// there — the guide stays where it was added (an unreadable one still
    /// listed, said so), nothing is read, linked or started on the next one.
    private func performAddGuide(validatedAddress address: String, using apiClient: any AdminAPI,
                                 loc: LocalizationManager, onSaved: () -> Void) async -> GuideAddOutcome {
        guideAddStep = .adding
        // The note and the busy flag are the process's: an add that outlives
        // its session (`LiveTvStore.reset`) writes neither.
        let addToken = guideLinker.beginGuideAdd()
        defer {
            guideAddStep = nil
            // A source change that waited for this add starts now.
            guideLinker.endGuideAdd(addToken)
        }
        let session = currentSession?()
        let stillCurrent = { [self] in stillIn(session) }
        let guide: LiveTvGuide
        do {
            guide = try await apiClient.addLiveTvXmltvGuide(url: address)
        } catch {
            return .failed(message: Self.guideAddMessage(for: error, loc: loc), stillListed: false)
        }
        guard stillCurrent() else { return .added }
        let channels: LiveTvGuideChannels
        do {
            channels = try await apiClient.getLiveTvGuideChannels(guideId: guide.id)
        } catch JellyfinError.liveTvGuideUnreadable {
            // The rollback would delete on the NEXT server: the guide stays.
            guard stillCurrent() else {
                return .failed(message: loc.localized("admin.liveTv.guide.add.unreadableStillListed"), stillListed: true)
            }
            var message = loc.localized("admin.liveTv.guide.add.unreadable")
            var stillListed = false
            // Saved but unusable (an unreachable address is saved without
            // being read): taken back off. If THAT fails, the guide is still
            // listed — said so, or a retry would add a second one.
            do { try await apiClient.removeLiveTvGuide(id: guide.id) } catch {
                logger.error("Live TV guide rollback failed: \(error, privacy: .public)")
                message = loc.localized("admin.liveTv.guide.add.unreadableStillListed")
                stillListed = true
            }
            if stillCurrent() { await loadGuides(using: apiClient, loc: loc) }
            return .failed(message: message, stillListed: stillListed)
        } catch {
            guard stillCurrent() else { return .added }
            logger.error("Live TV guide channels read failed after an add: \(error, privacy: .public)")
            if guideLinker.owns(addToken) { guideLinkResult = GuideLinkResult(unreadable: true, afterAdd: true) }
            onSaved()
            await loadGuides(using: apiClient, loc: loc)
            // The add queued the server's refresh itself.
            if stillCurrent() { await followGuideRefresh(.expect, using: apiClient) }
            return .added
        }
        // Nothing is written once `stillCurrent` turns false, and
        // `linkLiveTvGuideChannels` takes the client ONCE: its configuration
        // read and its POST go to the same server.
        let linked = await Self.postLinks(channels, guideId: guide.id, using: apiClient,
                                          stillCurrent: stillCurrent, step: { self.guideAddStep = $0 })
        guard stillCurrent() else { return .added }
        if guideLinker.owns(addToken) { guideLinkResult = linked.result }
        onSaved()
        await loadGuides(using: apiClient, loc: loc)
        guard stillCurrent() else { return .added }
        // Nothing posted: the add's own queued refresh is all there is.
        await followGuideRefresh(linked.posted > 0 ? .start : .expect, using: apiClient)
        return .added
    }

    /// « Actualiser les programmes » on a guide already on the server — the
    /// discreet manual fallback of the automatic linking, run by the process's
    /// `guideLinker` (`LiveTvGuideLinker.relink`).
    func relinkGuide(_ guide: LiveTvGuide, using apiClient: any AdminAPI) async {
        guard !isGuideBusy else { return }
        await guideLinker.relink(guide, request: linkRequest(using: apiClient))
    }

    /// The automatic linking after a source was added or removed — every
    /// guide listed NOW, through the process's `guideLinker`
    /// (`linkAfterSourceChange`). Never on a mere load (the mapping-options
    /// read of a large guide takes up to ~100 s). Nothing when no guide or no
    /// source is listed. The session is read HERE, synchronously: a run that
    /// starts later (after a previous one, or deferred behind a guide add)
    /// is dropped if the session changed meanwhile.
    func linkGuidesAfterSourceChange(using apiClient: any AdminAPI) {
        guard !sources.isEmpty, !guides.isEmpty else { return }
        guideLinker.linkAfterSourceChange(linkRequest(using: apiClient))
    }

    /// What a linking run needs, from process singletons only (it may
    /// outlive this screen): the guides listed now, the session now, how to
    /// follow the server's refresh, and how to re-read the store when no
    /// refresh will (the status line).
    private func linkRequest(using apiClient: any AdminAPI) -> LiveTvGuideLinker.Request {
        let watch = refreshWatch
        let onEnded = onGuideRefreshEnded
        return LiveTvGuideLinker.Request(
            apiClient: apiClient, guides: guides, session: currentSession?(), currentSession: currentSession,
            follow: { mode in await watch.follow(mode, announces: true, using: apiClient) },
            reread: { await onEnded?(.notSeen) })
    }

    /// Several guides, one note, truthful: a failure — partial included —
    /// stays visible over a later success, and a later « nothing matched »
    /// never hides an earlier success.
    nonisolated static func reportedResult(_ current: GuideLinkResult?, then next: GuideLinkResult) -> GuideLinkResult {
        guard let current else { return next }
        func failed(_ result: GuideLinkResult) -> Bool { result.unreadable || result.failed > 0 }
        if failed(current) { return current }
        if failed(next) { return next }
        return next.linked == 0 ? current : next
    }

    /// Writes the matcher's links in ONE save of the guide
    /// (`linkLiveTvGuideChannels`; a per-channel POST made the server download
    /// every tuner's whole list again — 200 links, 200 downloads), reporting
    /// `.linking` while it runs; nothing is written once `stillCurrent` is
    /// false. All or nothing: a refused write fails every link it carried.
    /// The result reads as after an add (`afterAdd`'s default; a re-link sets
    /// it false); `posted` = the links this write added (a refresh is started
    /// only for them; links the fresh configuration already held count as
    /// linked, not posted).
    static func postLinks(
        _ channels: LiveTvGuideChannels, guideId: String, using apiClient: any AdminAPI,
        stillCurrent: () -> Bool, step: (GuideAddStep) -> Void
    ) async -> (result: GuideLinkResult, posted: Int) {
        let links = GuideChannelMatcher.links(for: channels)
        var posted = 0
        var held = 0
        if !links.isEmpty, stillCurrent() {
            step(.linking)
            do {
                let outcome = try await apiClient.linkLiveTvGuideChannels(guideId: guideId, links: links)
                posted = outcome.written
                held = outcome.alreadyHeld
            } catch {
                logger.error("Live TV guide links write failed: \(error, privacy: .public)")
            }
        }
        let result = GuideLinkResult(
            linked: GuideChannelMatcher.alreadyLinkedCount(channels) + posted + held,
            total: channels.tunerChannels.count,
            failed: links.count - posted - held)
        return (result, posted)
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

    /// The short « Ajouter une source » form's outcome: a success always as a
    /// toast, a failure in the form — or as a toast once nobody sees that form
    /// (iOS « Annuler » during the add; on Apple TV Menu, another tab, or the
    /// page rebuilt with the bar): it was said nowhere (24/12).
    static func announceSourceAdd(ok: Bool, formShown: Bool, viewModel: AdminLiveTvViewModel,
                                  toasts: ToastCenter, loc: LocalizationManager) {
        if ok {
            toasts.success(loc.localized("admin.liveTv.add.success"))
        } else if !formShown {
            // Already mapped (`userFacingMessage`, or « list unreadable »).
            toasts.error(viewModel.addErrorMessage ?? loc.localized("error.generic"))
        }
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

    /// The progress line while the links are written.
    static func guideAddProgress(_ step: GuideAddStep?, loc: LocalizationManager) -> String? {
        guard step == .linking else { return nil }
        return loc.localized("admin.liveTv.guide.add.linking")
    }

    /// A guide row while its channels are linked again (manual or automatic):
    /// « Association des programmes… », else — during the mapping-options
    /// read — « Lecture du guide… ». nil when the row is not being linked.
    static func guideRowProgress(relinking: Bool, step: GuideAddStep?, loc: LocalizationManager) -> String? {
        guard relinking else { return nil }
        return guideAddProgress(step, loc: loc) ?? loc.localized("admin.liveTv.guide.reading")
    }

    /// Whether the status line may show at all: a guide AND a source listed
    /// here (a removed last source hides it at once, before the store's
    /// channel list catches up with the server).
    var showsGuideCoverage: Bool { !guides.isEmpty && !sources.isEmpty }

    /// The status line under the guide block: « N chaînes sur M ont un
    /// programme en ce moment. », from what `LiveTvStore` already holds
    /// (`LiveTvGuideCoverage`). nil — the line hidden — without a guide or
    /// without a channel.
    static func guideCoverageMessage(hasGuide: Bool, coverage: LiveTvGuideCoverage, loc: LocalizationManager) -> String? {
        guideCoverageMessage(hasGuide: hasGuide, coverage: coverage, languageCode: loc.languageCode) { loc.localized($0) }
    }

    /// The same, from a table lookup (a test pins the French table).
    nonisolated static func guideCoverageMessage(
        hasGuide: Bool, coverage: LiveTvGuideCoverage, languageCode: String, table: (String) -> String
    ) -> String? {
        guard hasGuide, coverage.total > 0 else { return nil }
        let key = LocalizationManager.usesSingular(coverage.airing, languageCode: languageCode)
            ? "admin.liveTv.guide.coverage.one" : "admin.liveTv.guide.coverage"
        return String(format: table(key), coverage.airing, coverage.total)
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
        let session = currentSession?()
        do {
            try await apiClient.removeLiveTvGuide(id: guide.id)
        } catch {
            logger.error("Live TV guide removal failed: \(error, privacy: .public)")
            removeGuideErrorMessage = loc.userFacingMessage(for: error)
            return false
        }
        // Another session by now: nothing read or watched on the next one.
        guard stillIn(session) else { return true }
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
        await refreshWatch.follow(mode, announces: !guides.isEmpty, using: apiClient)
    }

    /// The process's watch and what its end does — process singletons only,
    /// so a linking run that outlives the screen can still follow the refresh.
    var refreshWatch: RefreshWatch {
        RefreshWatch(monitor: guideMonitor, currentSession: currentSession, onEnded: onGuideRefreshEnded)
    }

    struct RefreshWatch: Sendable {
        let monitor: LiveTvGuideRefreshMonitor
        let currentSession: LiveTvGuideRefreshMonitor.SessionNow?
        let onEnded: LiveTvGuideRefreshMonitor.EndAction?

        /// `announces` = a guide is on the server (its end is toasted).
        /// The session is read BEFORE the tasks: changed by the time they
        /// answer, nothing is started or watched (the task id is the same on
        /// every server).
        @MainActor
        func follow(_ mode: GuideRefreshFollow, announces: Bool, using apiClient: any AdminAPI) async {
            let session = currentSession?()
            do {
                let tasks = try await apiClient.getScheduledTasks(includeHidden: true)
                if let currentSession, currentSession() != session { return }
                guard let task = tasks.first(where: { $0.key == AdminLiveTvViewModel.refreshGuideTaskKey }),
                      let id = task.id else {
                    logger.notice("RefreshGuide task not found; the guide loads on the next scheduled run")
                    return
                }
                let running = task.state == .running || task.state == .cancelling
                if mode == .resume, !running { return }
                if mode == .start, !running { try await apiClient.startTask(id: id) }
                // No guide (a source change, the last guide removed, the daily
                // run): the caches are still re-read at the end, nothing is said.
                monitor.watch(.init(taskId: id, baselineEnd: task.lastExecutionResult?.endTimeUtc,
                                    sawRunning: running, announces: announces, session: session),
                              using: apiClient, currentSession: currentSession, onEnded: onEnded)
            } catch {
                // A run cancelled (a newer source change, a reset) is no failure.
                if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
                logger.error("RefreshGuide read failed: \(error, privacy: .public)")
            }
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

    /// The server was set up from another device (`LiveTvSetupFollow`): the
    /// channels, the whole list and a refresh in progress are read as after an
    /// add made here.
    func sourcesWereAddedElsewhere(using apiClient: any AdminAPI, loc: LocalizationManager) async {
        scheduleChannelRefresh()
        await load(using: apiClient, loc: loc)
    }

    /// The other device adds its guide AFTER its list: reads the guides until
    /// one shows (at most `limit` reads: « Sans guide » is a choice too). The
    /// refresh that fills it may be over by then — a short one lasts 3 s —, so
    /// what a refresh's end re-reads is read at once, a run in progress is
    /// watched for `settle` more turns (the links start another), and read
    /// again at the last one. The guides too, every turn: the other device
    /// takes an unreadable one back. Never `.expect`: « Le guide se charge… » would
    /// stay a minute over a guide already there (seen 24/12).
    func followGuideAddedElsewhere(
        using apiClient: any AdminAPI, limit: Int = 24, settle: Int = 12,
        sleep: @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(5)) }
    ) async {
        let session = currentSession?()
        func isCurrent() -> Bool { stillIn(session) && !Task.isCancelled }
        for read in 0..<limit {
            if read > 0 { do { try await sleep() } catch { return } }
            guard isCurrent() else { return }
            await rereadGuides(using: apiClient, isCurrent: isCurrent)
            guard isCurrent() else { return }
            if !guides.isEmpty { break }
        }
        guard !guides.isEmpty else { return }
        await onGuideRefreshEnded?(.notSeen)
        for _ in 0..<settle {
            guard isCurrent() else { return }
            if !guideMonitor.isWatching { await followGuideRefresh(.resume, using: apiClient) }
            do { try await sleep() } catch { return }
            guard isCurrent() else { return }
            await rereadGuides(using: apiClient, isCurrent: isCurrent)
        }
        guard isCurrent(), !guideMonitor.isWatching else { return }
        await onGuideRefreshEnded?(.notSeen)
    }

    /// A read nobody asked for: a failure says nothing, and never writes over
    /// a guide operation running here.
    private func rereadGuides(using apiClient: any AdminAPI, isCurrent: () -> Bool) async {
        guard !isGuideBusy, let fetched = try? await apiClient.getLiveTvGuides(), isCurrent(), !isGuideBusy else { return }
        guides = fetched
        guidesErrorMessage = nil
    }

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
    /// Nothing is started once the session is no longer `session`.
    private func startGuideRefresh(using apiClient: any AdminAPI, session: String?) async {
        do {
            let tasks = try await apiClient.getScheduledTasks(includeHidden: true)
            guard stillIn(session) else { return }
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

/// The channels' linking to the guides, for the whole PROCESS — one per app,
/// held by `LiveTvStore.guideLinker` (a test's view model keeps its own),
/// beside the refresh watch. It owns every re-link run — the automatic one
/// after a source change and « Actualiser les programmes » — the « one guide
/// operation at a time » state (a guide add in flight included, from any
/// screen) and the note under the guides, so a screen shown again sees a run
/// still going and its outcome instead of starting a second one beside it.
/// `LiveTvStore.reset` (sign-out, account or server switch) cancels it whole.
@MainActor @Observable
final class LiveTvGuideLinker {
    typealias LinkResult = AdminLiveTvViewModel.GuideLinkResult

    /// What a run needs, built by a view model from process singletons only.
    struct Request: Sendable {
        let apiClient: any AdminAPI
        /// The guides listed when the request was made.
        let guides: [LiveTvGuide]
        /// The session the request was made in, read when it was made.
        let session: String?
        let currentSession: LiveTvGuideRefreshMonitor.SessionNow?
        /// Follows the server's guide refresh (`.start` after posted links).
        let follow: @MainActor @Sendable (AdminLiveTvViewModel.GuideRefreshFollow) async -> Void
        /// Re-reads the Live TV store when no refresh will (the status line).
        let reread: @MainActor @Sendable () async -> Void

        /// Still the session the request was made in (nil = nothing to check).
        @MainActor func isCurrent() -> Bool {
            currentSession.map { $0() == session } ?? true
        }
    }

    /// The note under the guides: what the last add or linking found.
    var result: LinkResult?
    private(set) var linkingGuideId: String?
    private(set) var step: AdminLiveTvViewModel.GuideAddStep?
    private(set) var isAutoLinking = false
    private(set) var isGuideAddInFlight = false
    var isBusy: Bool { isGuideAddInFlight || linkingGuideId != nil || isAutoLinking }
    @ObservationIgnored private(set) var autoTask: Task<Void, Never>?
    /// A source change that landed while a guide add or a manual run ran.
    @ObservationIgnored private var pending: Request?
    /// Bumped by `cancel`: a run of the session left touches nothing.
    @ObservationIgnored private var generation = 0

    /// Sign-out, account or server switch: everything dropped, the run in
    /// flight stopped before its next read or POST, no note, no refresh.
    func cancel() {
        generation &+= 1
        autoTask?.cancel()
        autoTask = nil
        pending = nil
        result = nil
        linkingGuideId = nil
        step = nil
        isAutoLinking = false
        isGuideAddInFlight = false
    }

    /// A guide add starts (any screen): the busy state, and a token that
    /// tells whether the session it started in is still this one (`owns`).
    func beginGuideAdd() -> Int {
        isGuideAddInFlight = true
        return generation
    }

    /// Its end: the busy flag cleared and a deferred run started — only for
    /// an add of THIS session (a `cancel` since — sign-out, account or server
    /// switch — already cleared the flag, and a new session's add may hold it).
    func endGuideAdd(_ token: Int) {
        guard owns(token) else { return }
        isGuideAddInFlight = false
        startPending()
    }

    /// No `cancel` since `token` was taken: the add may still write the note.
    func owns(_ token: Int) -> Bool { token == generation }

    /// The automatic run after a source change: every guide of the request,
    /// one after the other. A newer change cancels the run in flight and
    /// starts after it; a guide add or a manual run in flight defers it to
    /// its end; a request whose session is no longer the current one is
    /// dropped when it would start.
    func linkAfterSourceChange(_ request: Request) {
        let previous = autoTask
        previous?.cancel()
        let gen = generation
        autoTask = Task { [self] in
            await previous?.value
            guard !Task.isCancelled, generation == gen, request.isCurrent() else { return }
            if isGuideAddInFlight || linkingGuideId != nil {
                pending = request
                return
            }
            await runAll(request, generation: gen)
        }
    }

    /// « Actualiser les programmes »: one guide, then the same end as the
    /// automatic run. Refused while another guide operation runs.
    func relink(_ guide: LiveTvGuide, request: Request) async {
        guard !isBusy else { return }
        defer { startPending() }
        let gen = generation
        let stillCurrent = { [self] in generation == gen && request.isCurrent() }
        guard let outcome = await linkChannels(of: guide, request: request, stillCurrent: stillCurrent) else { return }
        if let linked = outcome.result { result = linked }
        await finish(posted: outcome.posted, request: request)
    }

    private func startPending() {
        guard let request = pending, !isBusy else { return }
        pending = nil
        linkAfterSourceChange(request)
    }

    private func runAll(_ request: Request, generation gen: Int) async {
        let stillCurrent = { [self] in !Task.isCancelled && generation == gen && request.isCurrent() }
        isAutoLinking = true
        defer { if generation == gen { isAutoLinking = false } }
        var reported: LinkResult?
        var posted = 0
        for guide in request.guides {
            guard let outcome = await linkChannels(of: guide, request: request, stillCurrent: stillCurrent) else {
                return
            }
            posted += outcome.posted
            if let linked = outcome.result { reported = AdminLiveTvViewModel.reportedResult(reported, then: linked) }
        }
        if let reported { result = reported }
        await finish(posted: posted, request: request)
    }

    /// Links accepted: the server's refresh is started (if idle) and its end
    /// re-reads the store. Nothing posted: no second refresh — a running one
    /// is joined, and the store is re-read now.
    private func finish(posted: Int, request: Request) async {
        if posted > 0 {
            await request.follow(.start)
        } else {
            await request.follow(.resume)
            await request.reread()
        }
    }

    /// One guide: its mapping options read, the matcher's links posted, with
    /// the row's progress. Never removes the guide: an unreadable one is
    /// reported (`unreadable`). A guide no longer listed once done (removed
    /// meanwhile, here or on the web) gives no note and counts no post. nil =
    /// given up (`stillCurrent` turned false: cancelled, reset, another
    /// session) — nothing to report.
    private func linkChannels(
        of guide: LiveTvGuide, request: Request, stillCurrent: () -> Bool
    ) async -> (result: LinkResult?, posted: Int)? {
        guard stillCurrent() else { return nil }
        let gen = generation
        linkingGuideId = guide.id
        step = nil
        defer {
            if generation == gen {
                linkingGuideId = nil
                step = nil
            }
        }
        var outcome: (result: LinkResult?, posted: Int)
        do {
            let channels = try await request.apiClient.getLiveTvGuideChannels(guideId: guide.id)
            guard stillCurrent() else { return nil }
            var linked = await AdminLiveTvViewModel.postLinks(
                channels, guideId: guide.id, using: request.apiClient, stillCurrent: stillCurrent,
                step: { self.step = $0 })
            linked.result.afterAdd = false
            outcome = (linked.result, linked.posted)
        } catch {
            guard stillCurrent() else { return nil }
            logger.error("Live TV guide channels read failed: \(error, privacy: .public)")
            outcome = (LinkResult(unreadable: true, afterAdd: false), 0)
        }
        guard stillCurrent() else { return nil }
        if let listed = try? await request.apiClient.getLiveTvGuides(), !listed.contains(where: { $0.id == guide.id }) {
            outcome = (nil, 0)
        }
        return stillCurrent() ? outcome : nil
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
        // What the server answered at the end (counts only): the evidence for
        // a status line that stays behind — a completed task does not prove
        // the programmes are on air yet.
        let coverage = LiveTvGuideCoverage.read(channels: liveTv.channels, airing: liveTv.airing)
        logger.notice("""
            Live TV guide refresh end re-read: \(coverage.airing, privacy: .public)/\(coverage.total, privacy: .public) \
            channels with a programme, \(liveTv.airing.count, privacy: .public) airing
            """)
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
        task?.cancel()
        finish()
    }

    /// The watch cleared — what `cancel` does WITHOUT cancelling the task —
    /// for the loop's own end: `cancel()` there cancelled the very task about
    /// to run the end action, whose channel and airing reads then failed at
    /// once (-999, the status line left on its old count; bench, fix round 3).
    private func finish() {
        run &+= 1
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
                    // Cleared first (a watch started by the action is a new
                    // one), never cancelled: the action runs in this task.
                    self.finish()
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
