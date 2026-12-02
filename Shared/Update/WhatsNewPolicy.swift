import Foundation
import CinemaxKit

/// Decides whether the first launch on a new version shows « Quoi de neuf ».
///
/// Sits next to `OnboardingPolicy`, whose job it mirrors: both answer a
/// question asked once at launch, both are pure so the routing is locked by
/// tests rather than by reading SwiftUI, and **neither may ever answer at the
/// same time as the other** — see the `isFirstRun` rule below.
enum WhatsNewPolicy {
    /// What a launch should do about the reel.
    enum Outcome: Equatable {
        /// Show nothing and leave the stamp alone. The state of every launch
        /// that is not the first one on a new version.
        case nothing
        /// Show these pages, then stamp the installed version.
        case show([WhatsNewPage])
        /// Stamp the installed version WITHOUT showing anything.
        ///
        /// Load-bearing, and the half that is easy to forget: a genuine first
        /// run, and a version that ships no pages at all (a pure bug-fix
        /// release), must both move the stamp forward. Otherwise the next
        /// version's launch would hand the user everything accumulated since —
        /// including the announcements for a version they started on, which is
        /// exactly the "greeted as a newcomer" failure `shouldStampSeen` exists
        /// to prevent on the onboarding side.
        case stampOnly
    }

    /// - Parameters:
    ///   - lastSeenVersion: `whatsNew.lastSeenVersion`, or `nil` on an install
    ///     that has never stamped one. **`nil` is NOT "first run"** — it is
    ///     also every install upgrading from a build that predates this
    ///     feature, and showing them what is new is the entire point. The two
    ///     are told apart by `isFirstRun`, never by this being absent.
    ///   - installed: this build's version. `nil` (unreadable) resolves to
    ///     `.nothing`: an app that does not know its own version cannot claim
    ///     anything is new in it.
    ///   - isFirstRun: `OnboardingPolicy.shouldShow(...)` — somebody meeting
    ///     the app for the first time. They get the welcome and nothing else:
    ///     the news of a version they have never known is not news, it is
    ///     noise in front of somebody still trying to reach their server.
    ///   - resolve: adapts the pages to this install BEFORE the empty test
    ///     (`WhatsNewCatalogue.resolvingOffers`) — a version whose only page
    ///     does not apply here is a silent stamp.
    static func decide(
        lastSeenVersion: String?,
        installed: ServerVersion?,
        isFirstRun: Bool,
        catalogue: [WhatsNewRelease] = WhatsNewCatalogue.releases,
        resolve: ([WhatsNewPage]) -> [WhatsNewPage] = { $0 }
    ) -> Outcome {
        guard let installed else { return .nothing }
        if isFirstRun { return .stampOnly }

        let lastSeen = lastSeenVersion.flatMap(ServerVersion.init)
        // Already caught up — or ahead of this build, which happens on a
        // downgrade and must not replay anything.
        if let lastSeen, lastSeen >= installed { return .nothing }

        let pages = resolve(WhatsNewCatalogue.pages(since: lastSeen, upTo: installed, in: catalogue))
        return pages.isEmpty ? .stampOnly : .show(pages)
    }

    /// The value to write into `whatsNew.lastSeenVersion` once the reel has
    /// been shown or skipped. The INSTALLED version, never the newest release
    /// in the catalogue: a catalogue entry written ahead of its release (the
    /// ordinary way a version is prepared) would otherwise silence the very
    /// announcement it was written for.
    static func stamp(installed: ServerVersion?) -> String? {
        installed?.description
    }
}

/// When the launch may decide its reel (`AppNavigation.decideWhatsNew`).
/// Pure; the caller polls `step` until it is no longer `.wait` or `timeout`
/// has passed.
///
/// Owner's ruling (02/12): an unknown Live TV status is never read as « no
/// Live TV » — so while a « TV » page is a candidate, the launch waits for
/// Live TV's first answer for the account actually on (its menu loaded: a
/// previous account's « par bibliothèque » must not silence the next one's
/// reel). Signed out there is no account, hence nothing to decide: the
/// decision is deferred to the sign-in — never stamped, never shown against
/// a menu that is not the user's.
enum WhatsNewLaunchWait {
    enum Step: Equatable { case decide, wait, `defer` }

    /// Long enough for a LAN or tunnel answer, short enough to stay a launch
    /// — and, with one `pollInterval`, under the rating request's launch
    /// delay (`ReviewPromptPolicy.afterLaunchDelay`), which is withdrawn only
    /// if the reel is already up.
    static let timeout: Duration = .seconds(4)
    static let pollInterval: Duration = .milliseconds(100)

    /// How long a decided reel waits for the main window to be free before
    /// it is owed to the next foreground (`presentationStep`).
    static let presentationGrace: Duration = .seconds(2)

    /// A first run needs no account and no menu: decided at once — it is a
    /// silent stamp (`WhatsNewPolicy.decide`), signed out included, so a
    /// newcomer who leaves before signing in is never later greeted with
    /// every page since the beginning.
    static func step(
        isFirstRun: Bool, pages: [WhatsNewPage], isAuthenticated: Bool, menuProfileMatches: Bool,
        liveTvStatus: LiveTvStatus
    ) -> Step {
        if isFirstRun { return .decide }
        guard isAuthenticated else { return .defer }
        guard menuProfileMatches else { return .wait }
        return pages.contains { $0.offer == .liveTvTab } && liveTvStatus == .unknown ? .wait : .decide
    }

    /// Whether a decided reel may come up now: never over a player, another
    /// modal or the update alert (it is then owed to the next foreground or
    /// launch, not stamped).
    static func mayPresent(otherPresentationUp: Bool, updateAlertUp: Bool) -> Bool {
        !otherPresentationUp && !updateAlertUp
    }

    /// A decided reel, polled: shown as soon as it may be; waiting while
    /// something is in the way (a cover sliding out counts as « in the
    /// way » for an instant); owed — `.defer` — only once
    /// `presentationGrace` has passed.
    static func presentationStep(mayPresent: Bool, deadlinePassed: Bool) -> Step {
        if mayPresent { return .decide }
        return deadlinePassed ? .defer : .wait
    }
}
