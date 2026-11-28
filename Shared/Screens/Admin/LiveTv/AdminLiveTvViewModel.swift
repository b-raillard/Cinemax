#if os(iOS)
import Foundation
import Observation
import OSLog
import CinemaxKit
import JellyfinAPI

private let logger = Logger(subsystem: "com.cinemax", category: "AdminLiveTv")

/// Administration → « TV en direct »: the server's channel sources (list, add
/// an M3U list, remove). HDHomeRun sources already on the server are listed
/// and removable, not addable here.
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

    var isEmpty: Bool {
        !isLoading && errorMessage == nil && sources.isEmpty
    }

    /// Who sees the screen: an administrator whose policy ALSO grants Live TV
    /// management — the server refuses the calls otherwise. An absent policy or
    /// flag reads as no.
    static func canManage(_ policy: UserPolicy?) -> Bool {
        policy?.isAdministrator == true && policy?.enableLiveTvManagement == true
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

    func beginAdd() {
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
        return true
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
#endif
