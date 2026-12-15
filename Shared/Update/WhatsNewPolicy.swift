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
    /// silent stamp (`WhatsNewAccountOffers.decide`), signed out included, so a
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

/// Owner, 02/12: « chaque profil une fois ». The reel stays once per INSTALL
/// (`whatsNew.lastSeenVersion`); its MENU offers (the hub and « TV » pages,
/// `WhatsNewMenuOffers.isMenuOffer`) are ALSO owed once per account — the
/// server + user key the menu profile is stored under — so the first profile
/// to open a new version no longer consumes them for everyone. Pure, but for
/// the two storage helpers at the bottom (a `defaults:` seam).
///
/// Storage: `whatsNew.offersSeenByAccount`, a dictionary account key → the
/// installed version stamped when that account saw (or was silently
/// stamped for) its offers; `whatsNew.offersBaseline`, the version of the
/// install's FIRST run, written once — an install met at ≥ 2.9.0 never
/// showed the reel, so its accounts owe nothing from before it. An upgraded
/// install has no baseline: its accounts owe every menu offer up to the
/// installed version (in practice, 2.9.0's two).
enum WhatsNewAccountOffers {
    /// What the launch does. `pages` empty: nothing shown, the stamps are
    /// written at once. Otherwise they are written when the reel closes —
    /// never for a reel that could not be presented.
    struct Decision: Equatable {
        /// The reel, its menu pages UNRESOLVED (the pager reads the menu live):
        /// the install's pages since its stamp, then the menu offers this
        /// account still owes that are not among them (older, so after).
        let pages: [WhatsNewPage]
        let stampsInstall: Bool
        let stampsAccount: Bool
        /// A first run: `whatsNew.offersBaseline` is written if absent.
        let setsBaseline: Bool
        /// The account's « TV » offer was decided against an UNKNOWN Live TV
        /// status: held back, still owed (`whatsNew.liveTvOfferOwed`) — the
        /// next decision point decides it again; a known answer settles it.
        var liveTvStillOwed = false
        /// The reel carries the install's own pages: its last page may invite
        /// to rate the app. A profile's short reel never does (fix round 1, M6).
        var offersRating = false

        static let none = Self(pages: [], stampsInstall: false, stampsAccount: false, setsBaseline: false)
    }

    /// The stamps a presented reel writes when it closes: the install's,
    /// and the account it was decided for — captured at decision time, never
    /// whichever account is on at close.
    struct OwedStamps: Equatable {
        let install: Bool
        /// The account the reel was decided for (`nil` signed out).
        let account: String?
        /// Its version stamp moves (it was behind).
        let stampsAccount: Bool
        /// What `whatsNew.liveTvOfferOwed` says for it afterwards.
        let liveTvStillOwed: Bool
    }

    /// - Parameters:
    ///   - resolveInstall: the install-dependent resolution of the install's
    ///     pages (`WhatsNewCatalogue.resolvingOffers`).
    ///   - resolveMenu: the menu's reading (`WhatsNewMenuOffers.resolving`) —
    ///     used ONLY to tell whether anything would be shown. A page counts as
    ///     applicable when it resolves at all for this menu, « ✓ Activé » and
    ///     announcements included.
    static func decide( // swiftlint:disable:this function_parameter_count
        lastSeenVersion: String?, accountStamp: String?, baseline: String?, installed: ServerVersion?,
        isFirstRun: Bool, isSignedIn: Bool, liveTvOwed: Bool = false, liveTvKnown: Bool = true,
        catalogue: [WhatsNewRelease] = WhatsNewCatalogue.releases,
        platform: WhatsNewPlatform = .current,
        resolveInstall: ([WhatsNewPage]) -> [WhatsNewPage] = { $0 },
        resolveMenu: ([WhatsNewPage]) -> [WhatsNewPage] = { $0 }
    ) -> Decision {
        guard let installed else { return .none }
        // The account is stamped only when behind: never rewritten at every
        // launch, never lowered by a downgrade (as the install's stamp).
        let accountBehind = isSignedIn && (accountStamp.flatMap(ServerVersion.init).map { $0 < installed } ?? true)
        if isFirstRun {
            return Decision(pages: [], stampsInstall: true, stampsAccount: accountBehind, setsBaseline: true)
        }
        var reel: [WhatsNewPage] = []
        var stampsInstall = false
        let lastSeen = lastSeenVersion.flatMap(ServerVersion.init)
        if lastSeen.map({ $0 < installed }) ?? true {
            reel = resolveInstall(WhatsNewCatalogue.pages(since: lastSeen, upTo: installed, in: catalogue, platform: platform))
            stampsInstall = true
        }
        let installPages = reel.count
        // The account's own offers, after the install's pages.
        if isSignedIn {
            let owed = owedPages(accountStamp: accountStamp, baseline: baseline, installed: installed,
                                 liveTvOwed: liveTvOwed, catalogue: catalogue, platform: platform)
            for page in owed where !reel.contains(where: { $0.id == page.id }) { reel.append(page) }
        }
        // Any « TV » page decided for an account while Live TV is UNKNOWN —
        // the install reel's own included (fix round 2: on a 2.8 → 2.9
        // upgrade it is the first profile's only chance) — is held back and
        // stays owed to that account (I1). The install stamp still moves:
        // the reel is not replayed, the hub page never shown twice.
        var liveTvStillOwed = false
        if isSignedIn && !liveTvKnown && reel.contains(where: { $0.offer == .liveTvTab }) {
            reel.removeAll { $0.offer == .liveTvTab }
            liveTvStillOwed = true
        }
        let shown = resolveMenu(reel)
        return Decision(pages: shown.isEmpty ? [] : reel, stampsInstall: stampsInstall,
                        stampsAccount: accountBehind, setsBaseline: false, liveTvStillOwed: liveTvStillOwed,
                        offersRating: installPages > 0 && !shown.isEmpty)
    }

    /// The menu-offer pages an account still owes, unresolved: those of the
    /// releases after its stamp — or, unstamped, after the install's
    /// baseline — up to the installed version, plus its « TV » page when
    /// that offer was held back (`liveTvOwed`). Also the launch wait's
    /// candidates (a « TV » page among them waits for Live TV's answer).
    static func owedPages(
        accountStamp: String?, baseline: String?, installed: ServerVersion?, liveTvOwed: Bool = false,
        catalogue: [WhatsNewRelease] = WhatsNewCatalogue.releases, platform: WhatsNewPlatform = .current
    ) -> [WhatsNewPage] {
        guard let installed else { return [] }
        let base = baseline.flatMap(ServerVersion.init)
        let since = accountStamp.flatMap(ServerVersion.init) ?? base
        var owed: [WhatsNewPage] = []
        if since.map({ $0 < installed }) ?? true {
            owed = WhatsNewCatalogue.pages(since: since, upTo: installed, in: catalogue, platform: platform)
                .filter { $0.offer.map(WhatsNewMenuOffers.isMenuOffer) ?? false }
        }
        if liveTvOwed {
            let tv = WhatsNewCatalogue.pages(since: base, upTo: installed, in: catalogue, platform: platform)
                .filter { $0.offer == .liveTvTab }
            for page in tv where !owed.contains(where: { $0.id == page.id }) { owed.append(page) }
        }
        return owed
    }

    // MARK: Storage

    static func stamp(for account: String, in defaults: UserDefaults) -> String? {
        stamps(in: defaults)[account]
    }

    static func setStamp(_ version: String, for account: String, in defaults: UserDefaults) {
        var all = stamps(in: defaults)
        all[account] = version
        defaults.set(all, forKey: SettingsKey.whatsNewOffersSeenByAccount)
    }

    static func baseline(in defaults: UserDefaults) -> String? {
        defaults.string(forKey: SettingsKey.whatsNewOffersBaseline)
    }

    static func setBaselineIfAbsent(_ version: String, in defaults: UserDefaults) {
        guard baseline(in: defaults) == nil else { return }
        defaults.set(version, forKey: SettingsKey.whatsNewOffersBaseline)
    }

    /// `whatsNew.liveTvOfferOwed`: the accounts whose « TV » offer was held
    /// back against an unknown Live TV status — their version stamp says the
    /// hub was seen, this list says « TV » is still owed.
    static func liveTvOwed(for account: String, in defaults: UserDefaults) -> Bool {
        defaults.stringArray(forKey: SettingsKey.whatsNewLiveTvOfferOwed)?.contains(account) ?? false
    }

    static func setLiveTvOwed(_ owed: Bool, for account: String, in defaults: UserDefaults) {
        var all = defaults.stringArray(forKey: SettingsKey.whatsNewLiveTvOfferOwed) ?? []
        guard all.contains(account) != owed else { return }
        if owed { all.append(account) } else { all.removeAll { $0 == account } }
        if all.isEmpty {
            defaults.removeObject(forKey: SettingsKey.whatsNewLiveTvOfferOwed)
        } else {
            defaults.set(all, forKey: SettingsKey.whatsNewLiveTvOfferOwed)
        }
    }

    /// An account leaving this device for good (`AppState.onAccountForgotten`):
    /// its offer stamp and its owed « TV » offer go with it.
    static func forget(_ account: String, in defaults: UserDefaults) {
        var all = stamps(in: defaults)
        if all.removeValue(forKey: account) != nil {
            if all.isEmpty {
                defaults.removeObject(forKey: SettingsKey.whatsNewOffersSeenByAccount)
            } else {
                defaults.set(all, forKey: SettingsKey.whatsNewOffersSeenByAccount)
            }
        }
        setLiveTvOwed(false, for: account, in: defaults)
    }

    private static func stamps(in defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: SettingsKey.whatsNewOffersSeenByAccount) as? [String: String] ?? [:]
    }
}
