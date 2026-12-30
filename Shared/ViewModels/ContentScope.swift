import Foundation

/// Who a page's content was read for: one account, under one age cap.
///
/// A page keeps what it shows while the server is away (`ServerAbsence`), and
/// nothing then would take away what another account, or another cap, had let
/// through. The ONE rule: content read for a scope is shown to that scope
/// only. Each page asks at the start of a load, before the first request —
/// and says itself how it empties.
struct ContentScope: Equatable {
    let account: String
    let maxContentAge: Int

    @MainActor
    init(_ appState: AppState, defaults: UserDefaults? = nil) {
        account = "\(appState.activeServerId ?? "-")|\(appState.currentUserId ?? "-")"
        maxContentAge = (defaults ?? appState.settingsDefaults).integer(forKey: SettingsKey.privacyMaxContentAge)
    }

    /// Whether an answer asked for under this scope may still be shown.
    @MainActor
    func isStillCurrent(_ appState: AppState, defaults: UserDefaults? = nil) -> Bool {
        self == Self(appState, defaults: defaults)
    }
}

/// The scope a page's content belongs to.
struct ContentScopeKeeper {
    private(set) var current: ContentScope?

    /// Moves to the scope of the load that starts. `true`: what is on screen
    /// was read for another one, and must go now.
    mutating func enter(_ scope: ContentScope) -> Bool {
        defer { current = scope }
        guard let current else { return false }
        return current != scope
    }
}
