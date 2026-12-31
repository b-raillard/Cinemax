import CinemaxKit
import Foundation

/// Who a page's content was read for: one account, under one age cap.
///
/// A page keeps what it shows while the server is away (`ServerAbsence`), and
/// nothing then would take away what another account, or another cap, had let
/// through. The ONE rule: content read for a scope is shown to that scope
/// only (`ContentLoads`).
struct ContentScope: Equatable {
    let account: String
    let maxContentAge: Int

    @MainActor
    init(_ appState: AppState, defaults: UserDefaults? = nil) {
        account = "\(appState.activeServerId ?? "-")|\(appState.currentUserId ?? "-")"
        maxContentAge = (defaults ?? appState.settingsDefaults).integer(forKey: SettingsKey.privacyMaxContentAge)
    }
}

/// The loads of one page, and the ONE decision each ends on: show the answer,
/// keep what is on screen, empty it, or say what failed. The page only does it.
struct ContentLoads {
    /// One load, from its first request to its answer.
    struct Pass {
        fileprivate let number: Int
        let scope: ContentScope
        /// What is on screen was read for another scope: it goes NOW, before
        /// the first request.
        let replacesAnother: Bool
    }

    enum Verdict: Equatable {
        /// The answer is for whoever is looking, « nothing » included.
        case show
        /// Nobody there: the page stays, under the sign that says so.
        case keep
        /// Read for another account or age cap: all of the page goes, and it
        /// asks again when next seen.
        case clear
        /// A newer load owns the page: this one writes nothing.
        case drop
        /// The page's error state.
        case fail
    }

    /// The scope of the load under way, or of the last one.
    private(set) var current: ContentScope?
    private var number = 0

    mutating func begin(_ scope: ContentScope) -> Pass {
        defer { current = scope }
        number += 1
        return Pass(number: number, scope: scope, replacesAnother: current.map { $0 != scope } ?? false)
    }

    /// `now`: read when the answer lands, never before. `hasContent`: the page
    /// shows something that loaded, be it « nothing here ».
    func verdict(of pass: Pass, failure: (any Error)? = nil, hasContent: Bool = true, now: ContentScope) -> Verdict {
        if pass.number != number { return .drop }
        if pass.scope != now { return .clear }
        guard let failure else { return .show }
        return hasContent && ServerOutage(failure) != nil ? .keep : .fail
    }
}
