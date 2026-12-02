import Foundation
import Observation
import OSLog
import CinemaxKit
import JellyfinAPI

private let logger = Logger(subsystem: "com.cinemax", category: "AdminLiveTv")

/// Administration → « TV en direct »: the server's channel sources (list, add
/// an M3U list, remove). HDHomeRun sources already on the server are listed
/// and removable, not addable here. Compiled on both platforms: iOS draws it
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

    init(channelRefreshDelay: Duration = .seconds(30)) {
        self.channelRefreshDelay = channelRefreshDelay
    }

    var isEmpty: Bool {
        !isLoading && errorMessage == nil && sources.isEmpty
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
