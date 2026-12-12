import Foundation
import CinemaxKit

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

    /// `.notAList` stays on the channels step; anything else moves on, and a
    /// guide address found in the list pre-fills an EMPTY field only.
    mutating func channelsChecked(_ verdict: LiveTvListVerdict) {
        self.verdict = verdict
        let found: String?
        switch verdict {
        case .notAList:
            return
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
        case .complete, .channelsOnly, .guideStillListed: step = .done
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
    @ObservationIgnored private(set) var checkTask: Task<Void, Never>?

    @ObservationIgnored private let reader: any LiveTvListReading

    init(reader: any LiveTvListReading = LiveTvListReader()) {
        self.reader = reader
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
            if verdict == .notAList {
                listError = loc.localized("admin.liveTv.setup.notAList")
            }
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

    func addEverything(viewModel: AdminLiveTvViewModel, using apiClient: any AdminAPI, loc: LocalizationManager) async {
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
        if work.addSource {
            let outcome = await viewModel.addSource(address: flow.address, name: flow.name,
                                                    tunerCount: flow.tunerCount, using: apiClient, loc: loc)
            // Signed out, or another account or server, while the list was
            // added: the guide is not added in the next session, and nothing
            // lands on a screen that belongs to it.
            guard viewModel.currentSession?() == session else { return }
            switch outcome {
            case .added:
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

    /// After `.guideFailed`: keep the list, drop the guide.
    func continueWithoutGuide() {
        guard !isAdding else { return }
        flow.finished(.channelsOnly)
    }
}
