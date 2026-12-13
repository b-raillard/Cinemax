import Foundation
import CinemaxKit
import JellyfinAPI

/// The step machine of the Live TV setup assistant (channels → guide →
/// summary). Pure: no I/O, so a table can pin every transition.
struct LiveTvSetupFlow: Equatable {
    enum Step: Equatable {
        case channels, guide, summary, done

        /// « Étape n sur 3 »; nil on the done page, which has no header.
        var number: Int? {
            switch self {
            case .channels: 1
            case .guide: 2
            case .summary: 3
            case .done: nil
            }
        }
    }
    enum GuideChoice: Equatable { case address, none }
    enum Result: Equatable {
        /// List + guide.
        case complete
        /// « Sans guide » chosen.
        case channelsOnly
        /// List added, guide not — a retry is offered.
        case guideFailed(message: String)
        /// List added, an unreadable guide is still on the server — no retry.
        case guideStillListed(message: String)
        /// The server took the list but found no channel in it, and the
        /// tuner could not be taken back (or named): it stays, said so — no
        /// guide, no retry, « Terminé » leads to the sources list.
        case noChannels(message: String)
    }

    /// The end page of a list kept WITHOUT channels: never « La TV est prête ».
    var endsWithoutChannels: Bool {
        if case .noChannels = result { return true }
        return false
    }

    /// The end page's title.
    static func doneTitleKey(_ result: Result?) -> String {
        if case .noChannels = result { return "admin.liveTv.setup.noChannels.title" }
        return "admin.liveTv.setup.done.title"
    }

    var step: Step = .channels
    var address = ""
    var name = ""
    var tunerCount = 0
    var verdict: LiveTvListVerdict?
    var guideAddress = ""
    var guideChoice: GuideChoice = .address
    /// The guide address shown was read from the list itself.
    var guideWasFoundInList = false
    private(set) var sourceAdded = false
    var result: Result?

    /// Every verdict moves on, and a guide address found in the list pre-fills
    /// an EMPTY field only.
    mutating func channelsChecked(_ verdict: LiveTvListVerdict) {
        self.verdict = verdict
        let found: String?
        switch verdict {
        case .read(_, let address), .serverWillCheck(let address):
            found = address
        }
        if let found, guideAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guideAddress = found
            guideWasFoundInList = true
        }
        step = .guide
    }

    /// A new choice after a partial result drops that stale `.guideFailed`:
    /// the summary offers the add again, not the partial block.
    mutating func guideChosen(_ choice: GuideChoice) {
        guideChoice = choice
        if case .guideFailed = result { result = nil }
        step = .summary
    }

    mutating func back() {
        switch step {
        case .summary: step = .guide
        case .guide: if !sourceAdded { step = .channels }
        case .channels, .done: break
        }
    }

    var canGoBack: Bool {
        switch step {
        case .summary: true
        case .guide: !sourceAdded
        case .channels, .done: false
        }
    }

    mutating func sourceWasAdded() { sourceAdded = true }

    /// The list address, typed: the verdict goes, and a CHANGED address also
    /// drops a guide address found in the previous list (« Trouvé dans la
    /// liste » would name another list's guide) — never one the user typed.
    mutating func setListAddress(_ value: String) {
        let changed = value != address
        address = value
        verdict = nil
        if changed, guideWasFoundInList {
            guideAddress = ""
            guideWasFoundInList = false
        }
    }

    /// A new add starts: a partial result from the previous try is stale.
    mutating func addStarted() { result = nil }

    mutating func sourceWasRefused() {
        step = .channels
        verdict = nil
    }

    mutating func finished(_ result: Result) {
        self.result = result
        switch result {
        case .complete, .channelsOnly, .guideStillListed, .noChannels: step = .done
        case .guideFailed: step = .summary
        }
    }

    /// What « Tout ajouter » must still do — nothing once the flow is done.
    var pendingWork: (addSource: Bool, addGuide: Bool) {
        guard step != .done else { return (false, false) }
        return (!sourceAdded, guideChoice == .address)
    }

    /// The summary's main button: everything, the guide alone once the list
    /// is on the server, or — the list added and « Sans guide » chosen since —
    /// nothing left to add but closing the flow.
    static func summaryButtonKey(_ work: (addSource: Bool, addGuide: Bool)) -> String {
        if work.addSource { return "admin.liveTv.setup.addAll" }
        return work.addGuide ? "admin.liveTv.setup.addGuideOnly" : "admin.liveTv.setup.partial.continue"
    }

    /// Whether a swipe down may NOT close the assistant: while an add runs,
    /// or once anything is typed (the sibling forms' rule) — never on the
    /// done page. « Annuler » stays the way out (disabled only while adding).
    func refusesSwipeDismiss(isAdding: Bool) -> Bool {
        guard step != .done else { return false }
        return isAdding || !address.isEmpty || !name.isEmpty || !guideAddress.isEmpty
    }

    /// The summary's lines, addresses masked through `displayed`.
    func summaryAddress() -> String {
        LiveTvSourceAddress.displayed(address.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func summaryGuideAddress() -> String? {
        let trimmed = guideAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard guideChoice == .address, !trimmed.isEmpty else { return nil }
        return LiveTvSourceAddress.displayed(trimmed)
    }
}

/// After the list add: does the server list channels from it? Jellyfin
/// 10.11 SAVES a 200 body that is not a list (an HTML page) as an M3U tuner
/// with zero channels (bench, 13/12), so « Tout ajouter » alone no longer
/// proves anything once step 1 lets such a body through (`.serverWillCheck`).
/// The add queues the guide refresh (`RefreshGuide`; a run in progress is
/// cancelled and re-queued — measured), and the channels of a valid list are
/// listed by the time that run COMPLETES (measured: 2 channels at the end of
/// a ~3 s run, 4 runs out of 4; the HTML page: 0, 3 out of 3). So « none » is
/// said only from that point. Pure: `LiveTvSetupModel` polls, this decides.
enum LiveTvSetupChannelCheck {
    enum Verdict: Equatable {
        /// A channel is listed: go on.
        case found
        /// The run that followed the add completed and nothing is listed.
        case none
        case keepWaiting
        /// Cannot be told (a failed run, the bound reached, nothing readable):
        /// never « none » — today's ending.
        case undetermined
    }

    /// One read of the `RefreshGuide` task.
    struct TaskRead: Equatable {
        let isRunning: Bool
        let end: Date?
        let result: LiveTvGuideRefreshReading.LastResult?

        init(isRunning: Bool, end: Date?, result: LiveTvGuideRefreshReading.LastResult?) {
            self.isRunning = isRunning
            self.end = end
            self.result = result
        }

        nonisolated init(_ task: TaskInfo) {
            isRunning = task.state == .running || task.state == .cancelling
            end = task.lastExecutionResult?.endTimeUtc
            result = switch task.lastExecutionResult?.status {
            case .completed?: .completed
            case .failed?, .aborted?: .failed
            case .cancelled?: .cancelled
            case nil: nil
            }
        }
    }

    /// The task as read just BEFORE the add.
    struct Baseline: Equatable {
        let end: Date?
        let wasRunning: Bool
    }

    /// A list the device read to its end WITH entries is not checked: the
    /// device saw them, the server reads the same address. Every other read —
    /// « Le serveur vérifiera… », « 0 chaîne trouvée », none — is.
    nonisolated static func applies(to verdict: LiveTvListVerdict?) -> Bool {
        if case .read(let channels, _)? = verdict, channels > 0 { return false }
        return true
    }

    /// `count` is read AFTER `task`, so a completed run's channels are in it.
    /// A run already going at the add (`baseline.wasRunning`) is cancelled by
    /// it — but one that ended on its own just before the POST would carry a
    /// new end too: then only a run SEEN running after the add counts.
    nonisolated static func verdict(count: Int?, task: TaskRead?, baseline: Baseline,
                                    sawRunningAfterAdd: Bool) -> Verdict {
        if let count, count > 0 { return .found }
        guard let task, !task.isRunning else { return .keepWaiting }
        guard let end = task.end, end != baseline.end,
              sawRunningAfterAdd || !baseline.wasRunning else { return .keepWaiting }
        switch task.result {
        // The run completed but the count could not be read (no user, a
        // refused or untrusted list): nothing more will tell — at once.
        case .completed?: return count == 0 ? .none : .undetermined
        case .failed?: return .undetermined
        case .cancelled?, nil: return .keepWaiting
        }
    }
}

/// What Menu does on the Apple TV assistant (`LiveTvSetupTVPages`), and the
/// « ‹ TV en direct » row with it. Pure, so the table is tested on both
/// platforms.
enum LiveTvSetupTVBack {
    enum Action: Equatable { case stepBack, closeAssistant, ignore }

    /// Nothing moves while an add runs; one step back where the flow allows
    /// it; otherwise — step 1, the done page, the guide step once the list
    /// is on the server — the assistant closes onto the sources list.
    nonisolated static func action(step: LiveTvSetupFlow.Step, canGoBack: Bool, isAdding: Bool) -> Action {
        if isAdding { return .ignore }
        switch step {
        case .channels, .done: return .closeAssistant
        case .guide, .summary: return canGoBack ? .stepBack : .closeAssistant
        }
    }

    #if os(tvOS)
    /// Whether the assistant closes as its content goes away (`onDisappear`).
    /// Menu, « Terminé », another category or an account change have already
    /// moved the page off `.setup`; the bar to another tab has not. On the
    /// DONE page that left the tvOS bar held (`holdsTabBar`) until the user
    /// came back and pressed « Terminé » — « TV » never arrived (reproduced
    /// 12/12, Apple TV simulator). Mid-flow the hold stays: the assistant
    /// must survive the return to the tab.
    nonisolated static func closesOnDisappear(step: LiveTvSetupFlow.Step, page: LiveTvSourcesTVPage.Page?) -> Bool {
        step == .done && page == .setup
    }
    #endif

    /// Applies the decision to a live model: a step back through the model,
    /// the assistant closed through `close`, nothing during an add. What the
    /// Apple TV pages hand to `SettingsNavCoordinator`'s back slot.
    @MainActor static func perform(on model: LiveTvSetupModel, close: () -> Void) {
        switch action(step: model.flow.step, canGoBack: model.flow.canGoBack, isAdding: model.isAdding) {
        case .stepBack: model.back()
        case .closeAssistant: close()
        case .ignore: break
        }
    }
}

/// Runs the assistant: validation, the device-side read of the list, and the
/// two server calls of « Tout ajouter ».
@MainActor @Observable
final class LiveTvSetupModel {
    private(set) var flow = LiveTvSetupFlow()
    private(set) var isChecking = false
    private(set) var isAdding = false
    private(set) var addressProblem: LiveTvSourceAddress.Problem?
    private(set) var guideAddressProblem: LiveTvSourceAddress.Problem?
    /// Under the address field: not a list, or refused by the server.
    private(set) var listError: String?
    /// After the list add, waiting to see whether the server lists channels
    /// from it (`LiveTvSetupChannelCheck`): « Recherche des chaînes… ».
    private(set) var isCheckingChannels = false
    @ObservationIgnored private(set) var checkTask: Task<Void, Never>?

    @ObservationIgnored private let reader: any LiveTvListReading
    /// The channel check's poll: every `channelCheckInterval`, at most
    /// `channelCheckLimit` reads (~1 min), then « undetermined ».
    @ObservationIgnored private let channelCheckInterval: Duration
    @ObservationIgnored private let channelCheckLimit: Int

    /// The server's channel count, read fresh (`channelCounter`); a test
    /// scripts it.
    typealias ChannelCounter = @MainActor () async throws -> Int

    /// What both screens hand to `addEverything`: the channel list read from
    /// the CLIENT (its cache dropped first — the store's read right after
    /// the add may have cached the server's answer from before it), never
    /// `LiveTvStore.channels`, which an age-capped or refused account keeps
    /// empty. It throws — so the check ends « undetermined », never « none » —
    /// with no user, and for an account whose OWN list may be empty while the
    /// server has channels (`trustsChannelCount`).
    static func channelCounter(_ client: any LiveTvAPI, userId: String?, trusted: Bool) -> ChannelCounter {
        {
            guard trusted, let userId, !userId.isEmpty else { throw JellyfinError.notConnected }
            client.invalidateLiveTvChannels()
            return try await client.getLiveTvChannels(userId: userId).count
        }
    }

    /// The account's channel list stands for the server's only when its
    /// policy grants Live TV access and no age cap applies (device or server,
    /// `LiveTvStore.knownCap`): a manager without access, or capped, may be
    /// answered an EMPTY list — unmeasured — which would take back a valid
    /// tuner. Unknown policy = not trusted.
    nonisolated static func trustsChannelCount(policyAllowsLiveTv: Bool?, ageCapped: Bool) -> Bool {
        policyAllowsLiveTv == true && !ageCapped
    }

    /// The counter for the signed-in account (both screens).
    static func channelCounter(appState: AppState) -> ChannelCounter {
        channelCounter(appState.apiClient, userId: appState.currentUserId,
                       trusted: trustsChannelCount(
                           policyAllowsLiveTv: LiveTvStore.currentPolicy(appState)?.enableLiveTvAccess,
                           ageCapped: LiveTvStore.knownCap(appState)))
    }

    init(reader: any LiveTvListReading = LiveTvListReader(),
         channelCheckInterval: Duration = .seconds(1), channelCheckLimit: Int = 60) {
        self.reader = reader
        self.channelCheckInterval = channelCheckInterval
        self.channelCheckLimit = channelCheckLimit
    }

    func setAddress(_ value: String) {
        guard !isAdding, !flow.sourceAdded else { return }
        flow.setListAddress(value)
        addressProblem = nil
        listError = nil
    }

    func setName(_ value: String) {
        guard !isAdding, !flow.sourceAdded else { return }
        flow.name = value
    }

    func setTunerCount(_ value: Int) {
        guard !isAdding, !flow.sourceAdded else { return }
        flow.tunerCount = value
    }

    func setGuideAddress(_ value: String) {
        guard !isAdding else { return }
        flow.guideAddress = value
        flow.guideWasFoundInList = false
        guideAddressProblem = nil
    }

    func continueFromChannels(loc: LocalizationManager) {
        guard !isChecking, !isAdding, flow.step == .channels else { return }
        let address: String
        switch LiveTvSourceAddress.validated(flow.address) {
        case .success(let value): address = value
        case .failure(let problem):
            addressProblem = problem
            return
        }
        addressProblem = nil
        listError = nil
        isChecking = true
        let reader = reader
        checkTask = Task { [weak self] in
            let verdict = await reader.read(address)
            guard let self, !Task.isCancelled else { return }
            isChecking = false
            flow.channelsChecked(verdict)
        }
    }

    func chooseGuide(_ choice: LiveTvSetupFlow.GuideChoice) {
        guard !isAdding else { return }
        if choice == .address {
            switch LiveTvSourceAddress.validated(flow.guideAddress) {
            case .success: guideAddressProblem = nil
            case .failure(let problem):
                guideAddressProblem = problem
                return
            }
        }
        guideAddressProblem = nil
        flow.guideChosen(choice)
    }

    func back() {
        guard !isAdding else { return }
        cancelCheck()
        flow.back()
    }

    /// Leaving the assistant.
    func cancel() { cancelCheck() }

    private func cancelCheck() {
        checkTask?.cancel()
        isChecking = false
    }

    func addEverything(viewModel: AdminLiveTvViewModel, using apiClient: any AdminAPI,
                       countChannels: ChannelCounter, loc: LocalizationManager) async {
        guard !isAdding, flow.step == .summary else { return }
        isAdding = true
        defer { isAdding = false }
        flow.addStarted()
        listError = nil
        guideAddressProblem = nil
        let work = flow.pendingWork
        // Captured before the first await: what the summary showed is what is sent.
        let guideAddress = flow.guideAddress
        let session = viewModel.currentSession?()
        func sameSession() -> Bool { viewModel.currentSession?() == session }
        if work.addSource {
            // Read BEFORE the add: the refresh it queues must end after this.
            let refresh = LiveTvSetupChannelCheck.applies(to: flow.verdict)
                ? await Self.refreshBaseline(using: apiClient) : nil
            let outcome = await viewModel.addSource(address: flow.address, name: flow.name,
                                                    tunerCount: flow.tunerCount, using: apiClient, loc: loc)
            // Signed out, or another account or server, while the list was
            // added: the guide is not added in the next session, and nothing
            // lands on a screen that belongs to it.
            guard sameSession() else { return }
            switch outcome {
            case .added(let id):
                if let refresh {
                    isCheckingChannels = true
                    let verdict = await checkChannels(taskId: refresh.taskId, baseline: refresh.baseline,
                                                      using: apiClient, countChannels: countChannels)
                    isCheckingChannels = false
                    guard sameSession() else { return }
                    if verdict == .none {
                        await takeBackEmptySource(id: id, viewModel: viewModel, using: apiClient,
                                                  sameSession: sameSession, loc: loc)
                        return
                    }
                }
                flow.sourceWasAdded()
            case .refused(let message):
                flow.sourceWasRefused()
                listError = message
                return
            case .invalid(let problem):
                flow.sourceWasRefused()
                addressProblem = problem
                return
            }
        }
        guard work.addGuide else {
            flow.finished(.channelsOnly)
            return
        }
        switch await viewModel.addGuide(address: guideAddress, using: apiClient, loc: loc) {
        case .added:
            flow.finished(.complete)
        case .failed(let message, let stillListed):
            flow.finished(stillListed ? .guideStillListed(message: message) : .guideFailed(message: message))
        case .invalid(let problem):
            guideAddressProblem = problem
            flow.back()
        }
    }

    /// The `RefreshGuide` task as it stands before the add; nil (no such
    /// task, an error) = no check.
    private static func refreshBaseline(
        using apiClient: any AdminAPI
    ) async -> (taskId: String, baseline: LiveTvSetupChannelCheck.Baseline)? {
        guard let tasks = try? await apiClient.getScheduledTasks(includeHidden: true),
              let task = tasks.first(where: { $0.key == AdminLiveTvViewModel.refreshGuideTaskKey }),
              let id = task.id else { return nil }
        let read = LiveTvSetupChannelCheck.TaskRead(task)
        return (id, .init(end: read.end, wasRunning: read.isRunning))
    }

    /// Polls the task, then the count, until `LiveTvSetupChannelCheck`
    /// decides — the first read at once, then every `channelCheckInterval`,
    /// at most `channelCheckLimit` reads. A read that fails is a read that
    /// says nothing.
    private func checkChannels(taskId: String, baseline: LiveTvSetupChannelCheck.Baseline,
                               using apiClient: any AdminAPI,
                               countChannels: ChannelCounter) async -> LiveTvSetupChannelCheck.Verdict {
        var sawRunning = false
        for poll in 0..<channelCheckLimit {
            if poll > 0 {
                do { try await Task.sleep(for: channelCheckInterval) } catch { return .undetermined }
            }
            let task = (try? await apiClient.getScheduledTask(id: taskId)).map(LiveTvSetupChannelCheck.TaskRead.init)
            if task?.isRunning == true { sawRunning = true }
            let count = try? await countChannels()
            let verdict = LiveTvSetupChannelCheck.verdict(count: count, task: task, baseline: baseline,
                                                          sawRunningAfterAdd: sawRunning)
            if verdict != .keepWaiting { return verdict }
        }
        return .undetermined
    }

    /// The server found no channel in the list just added: the tuner THIS
    /// add created (its id from the POST's answer — never guessed) is taken
    /// back, and step 1 says so with the address kept, the shape of a
    /// refused list. Not taken back (no id, the removal failed): it stays,
    /// and the end page says so and leads to the sources list.
    private func takeBackEmptySource(id: String?, viewModel: AdminLiveTvViewModel, using apiClient: any AdminAPI,
                                     sameSession: () -> Bool, loc: LocalizationManager) async {
        if let id {
            let removed = await viewModel.withdrawSetupSource(id: id, using: apiClient, loc: loc)
            guard sameSession() else { return }
            if removed {
                flow.sourceWasRefused()
                listError = loc.localized("admin.liveTv.setup.noChannels")
                return
            }
        }
        // The list behind must not promise channels the server did not find.
        viewModel.didAddSource = false
        flow.sourceWasAdded()
        flow.finished(.noChannels(message: loc.localized("admin.liveTv.setup.noChannels.stillListed")))
    }

    /// After `.guideFailed`: keep the list, drop the guide.
    func continueWithoutGuide() {
        guard !isAdding else { return }
        flow.finished(.channelsOnly)
    }
}
