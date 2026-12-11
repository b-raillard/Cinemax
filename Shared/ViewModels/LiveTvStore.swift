import Foundation
import JellyfinAPI
import CinemaxKit
import OSLog

private let logger = Logger(subsystem: "com.cinemax", category: "LiveTv")

/// What the active account's Live TV is, as far as this session knows.
/// `.unknown` (nothing read yet, signed out, a failed first read) is never
/// `.absent` (the server answered: no right, or no channel): the « TV » tab a
/// user asked for shows its empty state on `.absent` only. `.capped` = an
/// age-capped profile (R4), which never sees « TV » at all.
enum LiveTvStatus: Equatable, Sendable {
    case unknown, available, absent, capped
}

/// Who sees Live TV. Pure: every input is passed in.
///
/// Owner's rulings: nothing is stored (R1) — the tab appears only once the
/// server has CONFIRMED Live TV in this session; an age-capped account never
/// sees it (R4), the cap being Seerr's own reading (`SeerrAccess.isAgeCapped`:
/// the device cap OR the server's `maxParentalRating`).
enum LiveTvAvailability {
    /// policyAllows nil = account not loaded; channelCount nil = not asked / failed;
    /// ageCapped = SeerrAccess.isAgeCapped(deviceMaxAge:policy:) (app cap OR server maxParentalRating, R4).
    /// The cap ⇒ `.capped`, whatever else; a definite no (policy off, an empty list) ⇒ `.absent` at once;
    /// the policy's yes with a channel count ⇒ `.available`. Anything else is an unknown: `.available`
    /// only when this session already CONFIRMED yes (in memory — a flaky foreground must not pull the
    /// tab from the bar; nothing stored, R1), else `.unknown`.
    ///
    /// An unknown POLICY (`nil`, the account not loaded yet) is an unknown like a
    /// failed channel read: it keeps a confirmed yes and never makes one.
    nonisolated static func status(
        policyAllows: Bool?, ageCapped: Bool, channelCount: Int?, confirmedThisSession: Bool
    ) -> LiveTvStatus {
        if ageCapped { return .capped }
        if policyAllows == false || channelCount == 0 { return .absent }
        if policyAllows == true, channelCount != nil { return .available }
        return confirmedThisSession ? .available : .unknown
    }

    /// Whether the « TV » tab's content exists: `status(…) == .available`.
    nonisolated static func decide(
        policyAllows: Bool?, ageCapped: Bool, channelCount: Int?, confirmedThisSession: Bool
    ) -> Bool {
        status(policyAllows: policyAllows, ageCapped: ageCapped,
               channelCount: channelCount, confirmedThisSession: confirmedThisSession) == .available
    }

    /// Ask the server at all? No request without the right or under a cap.
    nonisolated static func shouldProbe(policyAllows: Bool?, ageCapped: Bool) -> Bool {
        policyAllows == true && !ageCapped
    }
}

/// Whether the server has a programme guide at all, read from what the store
/// already holds — never a request of its own, never one per channel. Pure.
///
/// A channel carrying a current programme (the list asks for it) or any
/// programme on air = a guide. No channel with one AND an airing answer that
/// is empty = no guide. Anything short of that (no list, no airing answer
/// yet) is unknown, which never reads as « no guide ». Known limit: a guide
/// with nothing on air on any channel at this minute reads as none.
enum LiveTvGuidePresence: Equatable {
    case unknown, present, absent

    static func read(channels: [LiveChannel], airingLoaded: Bool, airing: [LiveProgramme]) -> Self {
        if !airing.isEmpty || channels.contains(where: { $0.programTitle != nil || $0.programEnd != nil }) {
            return .present
        }
        return airingLoaded && !channels.isEmpty ? .absent : .unknown
    }
}

/// How many of the channels have a programme on air right now — the admin
/// screens' status line under the guide block (« N chaînes sur M ont un
/// programme en ce moment. »). Read from what the store already holds, never
/// a request of its own (and never the guides' mapping options), as the
/// server answered AT THE READ — no clock of its own, so the count never
/// drifts between two reads: a channel counts when the list carried a current
/// programme for it, or when the airing list (`getAiringPrograms`, on air when
/// read) has one for it. The screens re-read the store when they show, after
/// a source change, after a linking run and at the end of the guide refresh.
/// Pure.
struct LiveTvGuideCoverage: Equatable, Sendable {
    /// Channels with a programme on air when the lists were read.
    let airing: Int
    /// Every channel of the list.
    let total: Int

    static func read(channels: [LiveChannel], airing: [LiveProgramme]) -> Self {
        let onAir = Set(airing.map(\.channelId))
        let count = channels.filter { channel in
            onAir.contains(channel.id) || channel.programTitle != nil || channel.programEnd != nil
        }.count
        return Self(airing: count, total: channels.count)
    }
}

/// The active account's Live TV: whether the « TV » tab shows, the channel
/// list (the ONE channel order, `getLiveTvChannels`) and what is on air now.
/// A process singleton (`AppNavigation.sharedLiveTv`), refreshed by the root
/// at launch, every foreground, a cap change and an account change.
@MainActor
@Observable
final class LiveTvStore {
    /// `.unknown` at start and while signed out; after `reset(using:)`,
    /// `.capped` when the new account's cap is known locally, else `.unknown`.
    /// Written only by `apply(status:)`.
    private(set) var status: LiveTvStatus = .unknown
    /// The tab's content exists: `status == .available`.
    var isAvailable: Bool { status == .available }
    /// The last answer that was not `.unknown`, forgotten by `reset()` (a new
    /// account knows nothing yet). Written only by `apply(status:)`.
    private(set) var lastKnownStatus: LiveTvStatus = .unknown
    /// The « TV » page shows its empty state (« Retirer du menu »): the server
    /// said no — or a later read failed after that no (a failed read after
    /// `.absent` is `.unknown` by the formula; a flaky foreground must not
    /// flip the empty state to the generic error). Never on a plain unknown.
    var showsAbsentState: Bool {
        status == .absent || (status == .unknown && lastKnownStatus == .absent)
    }
    private(set) var channels: [LiveChannel] = []
    private(set) var airing: [LiveProgramme] = []
    /// A guide answer exists (an empty one = the server has no guide).
    private(set) var airingLoaded = false
    /// Whether the server has a guide (`LiveTvGuidePresence`): the TV page's
    /// and the schedule's « Aucun programme » (no guide, or nothing announced now).
    var guidePresence: LiveTvGuidePresence {
        LiveTvGuidePresence.read(channels: channels, airingLoaded: airingLoaded, airing: airing)
    }

    /// The ONE owner of the channels' pending favourite state: every surface
    /// that shows or changes a channel's star reads and writes through it
    /// (the list, the player, the tiles' menus), never a toggle of its own —
    /// which is why `LiveFavouriteToggle`'s init is fileprivate.
    let favourites: LiveFavouriteToggle
    /// The server's guide refresh, watched for the whole process (the admin
    /// screens start it; its end drops the Live TV caches and re-reads this
    /// store even after they are gone).
    let guideRefresh = LiveTvGuideRefreshMonitor()
    /// The channels' linking to the guides (manual and automatic runs, the
    /// one-operation-at-a-time state, the note), for the whole process: a
    /// screen shown again sees a run still going and its outcome.
    let guideLinker = LiveTvGuideLinker()

    /// Called on every real flip of `isAvailable` (never for an equal write).
    /// Wired to the menu by the root (`LiveTvMenuLink.connect`).
    @ObservationIgnored var onAvailabilityChanged: @MainActor (Bool) -> Void = { _ in }
    /// Called on every real change of `status` (never for an equal write) —
    /// what the menu needs beyond availability: `.capped` hides a requested
    /// « TV », `.absent` lets it stay with its empty state. Wired to the
    /// menu's cap input by the root (`LiveTvMenuLink.connect`).
    @ObservationIgnored var onStatusChanged: @MainActor (LiveTvStatus) -> Void = { _ in }

    /// This session has seen a definite yes and no definite no since. In
    /// memory only (R1); forgotten by `reset()`.
    @ObservationIgnored private var confirmedThisSession = false
    /// Bumped by `reset()`: an answer for the account being left is dropped.
    @ObservationIgnored private var generation = 0
    /// Bumped by every `refresh` / `refreshAiring`: only the latest pass writes.
    /// Read by `favourites` to tell a list read after its write from one before.
    @ObservationIgnored fileprivate var refreshPass = 0
    @ObservationIgnored private var airingPass = 0

    init() {
        favourites = LiveFavouriteToggle()
        favourites.store = self
    }

    /// Policy → channels → `status`. The policy is the signed-in user's
    /// as `refreshCurrentUser` last read it (`maxParentalRating` included);
    /// the device cap is read from `appState.settingsDefaults`.
    func refresh(using appState: AppState) async {
        refreshPass &+= 1
        let pass = (generation: generation, refresh: refreshPass)
        guard let userId = appState.currentUserId, !userId.isEmpty else {
            apply(status: .unknown)
            return
        }
        let policy = Self.currentPolicy(appState)
        let policyAllows = policy?.enableLiveTvAccess
        Self.rememberServerCap(appState, policy: policy)
        let ageCapped = Self.knownCap(appState)

        var channelCount: Int?
        var fresh: [LiveChannel]?
        if LiveTvAvailability.shouldProbe(policyAllows: policyAllows, ageCapped: ageCapped) {
            do {
                let answer = try await appState.apiClient.getLiveTvChannels(userId: userId)
                channelCount = answer.count
                fresh = answer
            } catch {
                logger.notice("Live TV ▸ channel list unreadable, last known kept")
            }
            guard isCurrent(pass), appState.currentUserId == userId else { return }
        }

        let answer = Self.debugForcingAbsent(LiveTvAvailability.status(
            policyAllows: policyAllows, ageCapped: ageCapped,
            channelCount: channelCount, confirmedThisSession: confirmedThisSession))
        let available = answer == .available
        if available, let fresh, channels != fresh { channels = fresh }
        if available, fresh != nil { favourites.listArrived(fromPass: pass.refresh) }
        apply(status: answer)
    }

    /// A DEBUG build maps `.available` to `.absent` under the
    /// `-debug.liveTvForceAbsent YES` launch argument (bench only: the « TV »
    /// empty state without touching the server). Compiled out of Release.
    private static func debugForcingAbsent(_ status: LiveTvStatus) -> LiveTvStatus {
        #if DEBUG
        if status == .available, UserDefaults.standard.bool(forKey: "debug.liveTvForceAbsent") { return .absent }
        #endif
        return status
    }

    /// What is on air now — asked only while Live TV is available. A failure
    /// keeps what was last shown.
    func refreshAiring(using appState: AppState) async {
        guard isAvailable, let userId = appState.currentUserId, !userId.isEmpty else { return }
        airingPass &+= 1
        let pass = (generation: generation, airing: airingPass)
        do {
            let answer = try await appState.apiClient.getAiringPrograms(userId: userId)
            guard generation == pass.generation, airingPass == pass.airing,
                  isAvailable, appState.currentUserId == userId else { return }
            if airing != answer { airing = answer }
            if !airingLoaded { airingLoaded = true }
        } catch {
            logger.notice("Live TV ▸ airing programmes unreadable, last known kept")
        }
    }

    /// Sign-out / account switch: everything back to `.unknown`, the session's
    /// confirmation forgotten, any answer in flight dropped. Given the app
    /// state, the account now signed in is `.capped` AT ONCE when its cap is
    /// known without the network (`knownCap`) — straight from `.capped` to
    /// `.capped` for a capped account, never through `.unknown`, so a
    /// requested « TV » never shows to a capped profile (R4) while the
    /// follow-up `refresh` is on its way.
    func reset(using appState: AppState? = nil) {
        generation &+= 1
        // The guide-refresh watch belonged to the session left: dropped
        // whole — no read, no end action, no toast on the next session.
        guideRefresh.cancel()
        guideLinker.cancel()
        confirmedThisSession = false
        lastKnownStatus = .unknown
        let capped = appState.map(Self.knownCap) ?? false
        apply(status: capped ? .capped : .unknown)
    }

    /// The cap is a LOCAL fact (R4): the device cap is read from the app's
    /// defaults, the server's `maxParentalRating` from the policy
    /// `refreshCurrentUser` last read — no request. Applies `.capped` at once
    /// when it says so, superseding a refresh in flight that started
    /// uncapped; otherwise changes nothing (the next `refresh` decides).
    /// Called by the root right after `restoreSession`, on a cap change and
    /// on every user record read (`onCurrentUserRefreshed`, synchronously).
    func applyKnownCap(using appState: AppState) {
        Self.rememberServerCap(appState, policy: Self.currentPolicy(appState))
        guard Self.knownCap(appState) else { return }
        refreshPass &+= 1
        apply(status: .capped)
    }

    /// Whether the signed-in account is capped by what is known without the
    /// network: the device cap, and the server's — from the policy when the
    /// user record is read, else from the account's LAST KNOWN server cap
    /// (`LiveTvCapMemory`; `currentUser` is in memory only, so at launch and at
    /// every switch the record is read after the reset). Fail closed: an
    /// account last seen capped stays capped until an answer says otherwise.
    /// A never-seen account with an unread policy counts as NO server cap
    /// (`docs/rules/live-tv.md`, « who sees the tab »).
    static func knownCap(_ appState: AppState) -> Bool {
        guard let userId = appState.currentUserId, !userId.isEmpty else { return false }
        if let policy = currentPolicy(appState) { return isAgeCapped(appState, policy: policy) }
        let remembered = appState.activeAccountKey.map {
            LiveTvCapMemory.isServerCapped($0, defaults: appState.settingsDefaults)
        } ?? false
        return remembered || isAgeCapped(appState, policy: nil)
    }

    /// A READ policy (never an unread one) records the account's server cap,
    /// true or false.
    private static func rememberServerCap(_ appState: AppState, policy: UserPolicy?) {
        guard let policy, let key = appState.activeAccountKey else { return }
        LiveTvCapMemory.record(policy.maxParentalRating != nil, for: key, defaults: appState.settingsDefaults)
    }

    /// The signed-in user's policy, as `refreshCurrentUser` last read it —
    /// nil when the record is not read yet or belongs to the account left.
    static func currentPolicy(_ appState: AppState) -> UserPolicy? {
        let user = appState.currentUser
        return user?.id != nil && user?.id == appState.currentUserId ? user?.policy : nil
    }

    // MARK: Private

    private static func isAgeCapped(_ appState: AppState, policy: UserPolicy?) -> Bool {
        SeerrAccess.isAgeCapped(
            deviceMaxAge: appState.settingsDefaults.integer(forKey: SettingsKey.privacyMaxContentAge),
            policy: policy)
    }

    private func isCurrent(_ pass: (generation: Int, refresh: Int)) -> Bool {
        generation == pass.generation && refreshPass == pass.refresh
    }

    /// The one writer of `status` (hence `isAvailable`). Anything but
    /// `.available` clears the lists (a capped or refused profile keeps nothing
    /// of the channels) and the confirmation — a later failed read must not
    /// bring the tab back. `onStatusChanged` fires on a real change of the
    /// status, `onAvailabilityChanged` on a real flip of `isAvailable`.
    private func apply(status newStatus: LiveTvStatus) {
        let available = newStatus == .available
        confirmedThisSession = available
        if !available {
            favourites.forgetAll()
            if !channels.isEmpty { channels = [] }
            if !airing.isEmpty { airing = [] }
            if airingLoaded { airingLoaded = false }
        }
        if newStatus != .unknown, lastKnownStatus != newStatus { lastKnownStatus = newStatus }
        guard status != newStatus else { return }
        let wasAvailable = isAvailable
        status = newStatus
        onStatusChanged(newStatus)
        if wasAvailable != available { onAvailabilityChanged(available) }
    }
}

// MARK: - The last known server cap

/// Each account's server age cap (`policy.maxParentalRating`) as last READ on
/// this device — the CAP only, never anything about Live TV (R1). `AppState`
/// keeps the user record in memory, so without it a profile capped on the
/// server only would see a « TV » it asked for at every launch, sign-in and
/// switch until its record arrived (and indefinitely offline). A set of
/// account keys (`serverId|userId`) under `SettingsKey.liveTvServerCapped`:
/// present = capped. Written by `LiveTvStore` from every read policy;
/// forgotten with the account's other data (`AppState.forgetAccountData`,
/// `removeServer`).
enum LiveTvCapMemory {
    static func isServerCapped(_ accountKey: String, defaults: UserDefaults) -> Bool {
        keys(defaults).contains(accountKey)
    }

    static func record(_ capped: Bool, for accountKey: String, defaults: UserDefaults) {
        var set = keys(defaults)
        let changed = capped ? set.insert(accountKey).inserted : set.remove(accountKey) != nil
        if changed { write(set, defaults) }
    }

    static func forget(_ accountKey: String, defaults: UserDefaults) {
        record(false, for: accountKey, defaults: defaults)
    }

    static func forgetServer(_ serverId: String, defaults: UserDefaults) {
        let set = keys(defaults)
        let kept = set.filter { !$0.hasPrefix(serverId + "|") }
        if kept.count != set.count { write(kept, defaults) }
    }

    private static func keys(_ defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: SettingsKey.liveTvServerCapped) ?? [])
    }

    private static func write(_ set: Set<String>, _ defaults: UserDefaults) {
        if set.isEmpty {
            defaults.removeObject(forKey: SettingsKey.liveTvServerCapped)
        } else {
            defaults.set(set.sorted(), forKey: SettingsKey.liveTvServerCapped)
        }
    }
}

// MARK: - The menu's Live TV inputs

/// How the root ties Live TV to the bar (`AppNavigation.bootstrap()` calls it;
/// the tests call the same function). Both objects are process singletons:
/// captured strongly.
@MainActor
enum LiveTvMenuLink {
    /// The menu's two status inputs follow the store — availability (the
    /// Apple TV default bar, the editor row) and the cap (R4: a requested
    /// « TV » is hidden) — and are seeded at once: `bootstrap` can re-run
    /// with the store already answered.
    static func connect(_ liveTv: LiveTvStore, to menu: MenuConfigStore) {
        liveTv.onAvailabilityChanged = { available in menu.setLiveTvAvailable(available) }
        liveTv.onStatusChanged = { status in menu.setLiveTvCapped(status == .capped) }
        menu.setLiveTvAvailable(liveTv.isAvailable)
        menu.setLiveTvCapped(liveTv.status == .capped)
    }

    /// The menu's manager input: `LiveTvSettingsVisibility.canManage` of the
    /// signed-in user's policy (nil — not read yet, another account's — is
    /// no). Fed by the root wherever the user record or the account changes.
    static func syncCanManage(_ menu: MenuConfigStore, appState: AppState) {
        menu.setLiveTvCanManage(LiveTvSettingsVisibility.canManage(LiveTvStore.currentPolicy(appState)))
    }
}

// MARK: - Favourite stars

/// What a UIKit surface (the live player) needs to show and flip a channel's
/// star: the ONE owner (`LiveTvStore.favourites`) and the session objects its
/// `toggle` takes. Built by the player's entry points from the objects they
/// already hold, so the player, the page and the list can never disagree.
@MainActor
struct LivePlayerFavourites {
    let store: LiveTvStore
    let appState: AppState
    let toasts: ToastCenter
    let loc: LocalizationManager

    func isFavorite(_ channel: LiveChannel) -> Bool {
        store.favourites.isFavorite(channel)
    }

    /// The owner's toggle: the star flips at once, a failure is put back and
    /// toasted (the toast window sits above the player), a success re-reads
    /// the store's list — returns once all of that is done.
    func toggle(_ channel: LiveChannel) async {
        await store.favourites.toggle(channel, using: appState, toasts: toasts, loc: loc)
    }
}

/// A channel's star, for EVERY surface — owned by `LiveTvStore.favourites`
/// (one per store, so one per app: `AppNavigation.sharedLiveTv`).
///
/// - A tap flips the flag AT ONCE (an override keyed by channel id), then
///   writes it. A tap while that channel's write is still out is QUEUED: the
///   flag follows the tap, and the running write sends the last wanted value
///   once it lands — two quick taps end on the last one, server included.
/// - A failure puts back what the server holds (the flag before the taps, or
///   the last value it accepted) and says so in a toast; the raw error is
///   only logged.
/// - After a success: `store.refresh` (the write already dropped the
///   `livetv-channels-` cache), then `.cinemaxFavoritesChanged` (its two
///   consumers ask for films and series only — a channel never reaches the
///   Favoris page nor Home).
/// - The override gives way to the FIRST channel list read that started
///   after the write landed (`listArrived`), whichever surface asked for it —
///   the toggle's own re-read, a superseding one (`keepFresh`, pull-to-
///   refresh, the root) — so a change made elsewhere afterwards shows. A
///   failed re-read keeps it until the next good one.
@MainActor
@Observable
final class LiveFavouriteToggle {
    @ObservationIgnored fileprivate weak var store: LiveTvStore?
    /// Channel id → the flag shown until a later list read takes over.
    private var overrides: [String: Bool] = [:]
    /// Ids whose write is out.
    @ObservationIgnored private var writing: Set<String> = []
    /// Id → the value the last tap during a write asked for.
    @ObservationIgnored private var queued: [String: Bool] = [:]
    /// Id → the store's refresh pass count when its write landed.
    @ObservationIgnored private var landedAfterPass: [String: Int] = [:]
    /// Bumped by `forgetAll`: a write still out from before touches nothing
    /// when it lands (another account's tap on the same channel is its own).
    @ObservationIgnored private var generation = 0

    fileprivate init() {}

    func isFavorite(_ channel: LiveChannel) -> Bool {
        overrides[channel.id] ?? channel.isFavorite
    }

    func toggle(_ channel: LiveChannel, using appState: AppState, toasts: ToastCenter, loc: LocalizationManager) async {
        let id = channel.id
        guard let store, !id.isEmpty,
              let userId = appState.currentUserId, !userId.isEmpty else { return }
        let before = overrides[id]
        let wanted = !isFavorite(channel)
        overrides[id] = wanted
        if writing.contains(id) {
            queued[id] = wanted          // the running write takes it up when it lands
            return
        }
        writing.insert(id)
        let generation = self.generation

        var target = wanted
        var accepted: Bool?
        var failed = false
        while true {
            do {
                try await appState.apiClient.setFavorite(itemId: id, userId: userId, favorite: target)
                accepted = target
            } catch {
                guard generation == self.generation else { return }
                logger.error("Live TV ▸ favourite write failed: \(error.localizedDescription, privacy: .public)")
                failed = true
                break
            }
            guard generation == self.generation else { return }
            guard appState.currentUserId == userId,
                  let next = queued.removeValue(forKey: id), next != target else { break }
            target = next
        }
        writing.remove(id)
        queued[id] = nil

        // Another account since: its list says nothing about this write.
        guard appState.currentUserId == userId else {
            overrides[id] = nil
            landedAfterPass[id] = nil
            return
        }
        if failed {
            toasts.error(loc.localized("liveTv.favourite.failed"))
            guard let accepted else {
                // Nothing reached the server: back to what was shown before
                // (an earlier write's override keeps its own hand-over).
                overrides[id] = before
                return
            }
            overrides[id] = accepted
        }
        landedAfterPass[id] = store.refreshPass
        await store.refresh(using: appState)
        NotificationCenter.default.post(name: .cinemaxFavoritesChanged, object: nil)
    }

    /// A channel list read by pass `pass` has just been applied: every
    /// override whose write landed before that pass started gives way to it.
    fileprivate func listArrived(fromPass pass: Int) {
        for (id, landed) in landedAfterPass where pass > landed && !writing.contains(id) {
            overrides[id] = nil
            landedAfterPass[id] = nil
        }
    }

    /// Sign-out, account change, Live TV gone: nothing pending survives.
    /// Every write still out is disowned (`generation`): it lands silently,
    /// and a new tap on the same channel starts its own write.
    fileprivate func forgetAll() {
        generation &+= 1
        if !overrides.isEmpty { overrides = [:] }
        writing = []
        queued = [:]
        landedAfterPass = [:]
    }
}
