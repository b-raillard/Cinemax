import Foundation
import JellyfinAPI
import CinemaxKit
import OSLog

private let logger = Logger(subsystem: "com.cinemax", category: "LiveTv")

/// Who sees Live TV. Pure: every input is passed in.
///
/// Owner's rulings: nothing is stored (R1) — the tab appears only once the
/// server has CONFIRMED Live TV in this session; an age-capped account never
/// sees it (R4), the cap being Seerr's own reading (`SeerrAccess.isAgeCapped`:
/// the device cap OR the server's `maxParentalRating`).
enum LiveTvAvailability {
    /// policyAllows nil = account not loaded; channelCount nil = not asked / failed;
    /// ageCapped = SeerrAccess.isAgeCapped(deviceMaxAge:policy:) (app cap OR server maxParentalRating, R4).
    /// Unknown ⇒ true only when this session already CONFIRMED yes (in memory — a flaky foreground must
    /// not pull the tab from the bar; nothing stored, R1), else false. A definite no (policy off, cap, empty list) ⇒ false at once.
    ///
    /// An unknown POLICY (`nil`, the account not loaded yet) is an unknown like a
    /// failed channel read: it keeps a confirmed yes and never makes one.
    nonisolated static func decide(
        policyAllows: Bool?, ageCapped: Bool, channelCount: Int?, confirmedThisSession: Bool
    ) -> Bool {
        guard !ageCapped, policyAllows != false else { return false }
        if channelCount == 0 { return false }
        if policyAllows == true, channelCount != nil { return true }
        return confirmedThisSession
    }

    /// Ask the server at all? No request without the right or under a cap.
    nonisolated static func shouldProbe(policyAllows: Bool?, ageCapped: Bool) -> Bool {
        policyAllows == true && !ageCapped
    }
}

/// The active account's Live TV: whether the « TV » tab shows, the channel
/// list (the ONE channel order, `getLiveTvChannels`) and what is on air now.
/// A process singleton (`AppNavigation.sharedLiveTv`), refreshed by the root
/// at launch, every foreground, a cap change and an account change.
@MainActor
@Observable
final class LiveTvStore {
    private(set) var isAvailable = false
    private(set) var channels: [LiveChannel] = []
    private(set) var airing: [LiveProgramme] = []
    /// A guide answer exists (an empty one = the server has no guide).
    private(set) var airingLoaded = false

    /// Called on every real flip of `isAvailable` (never for an equal write).
    /// Wired to the menu by the root (Task 3); a no-op until then.
    @ObservationIgnored var onAvailabilityChanged: @MainActor (Bool) -> Void = { _ in }

    /// This session has seen a definite yes and no definite no since. In
    /// memory only (R1); forgotten by `reset()`.
    @ObservationIgnored private var confirmedThisSession = false
    /// Bumped by `reset()`: an answer for the account being left is dropped.
    @ObservationIgnored private var generation = 0
    /// Bumped by every `refresh` / `refreshAiring`: only the latest pass writes.
    @ObservationIgnored private var refreshPass = 0
    @ObservationIgnored private var airingPass = 0

    /// Policy → channels → `isAvailable`. The policy is the signed-in user's
    /// as `refreshCurrentUser` last read it (`maxParentalRating` included);
    /// the device cap is read from `appState.settingsDefaults`.
    func refresh(using appState: AppState) async {
        refreshPass &+= 1
        let pass = (generation: generation, refresh: refreshPass)
        guard let userId = appState.currentUserId, !userId.isEmpty else {
            apply(available: false)
            return
        }
        let user = appState.currentUser
        let policy = user?.id == userId ? user?.policy : nil
        let policyAllows = policy?.enableLiveTvAccess
        let ageCapped = SeerrAccess.isAgeCapped(
            deviceMaxAge: appState.settingsDefaults.integer(forKey: SettingsKey.privacyMaxContentAge),
            policy: policy)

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

        let available = LiveTvAvailability.decide(
            policyAllows: policyAllows, ageCapped: ageCapped,
            channelCount: channelCount, confirmedThisSession: confirmedThisSession)
        if available, let fresh, channels != fresh { channels = fresh }
        apply(available: available)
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

    /// Sign-out / account switch: everything back to hidden, the session's
    /// confirmation forgotten, any answer in flight dropped.
    func reset() {
        generation &+= 1
        confirmedThisSession = false
        apply(available: false)
    }

    // MARK: Private

    private func isCurrent(_ pass: (generation: Int, refresh: Int)) -> Bool {
        generation == pass.generation && refreshPass == pass.refresh
    }

    /// The one writer of `isAvailable`. A no clears the lists (a capped or
    /// refused profile keeps nothing of the channels) and the confirmation —
    /// a later failed read must not bring the tab back.
    private func apply(available: Bool) {
        confirmedThisSession = available
        if !available {
            if !channels.isEmpty { channels = [] }
            if !airing.isEmpty { airing = [] }
            if airingLoaded { airingLoaded = false }
        }
        guard isAvailable != available else { return }
        isAvailable = available
        onAvailabilityChanged(available)
    }
}
