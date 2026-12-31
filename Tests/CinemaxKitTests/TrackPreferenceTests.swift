import Foundation
import JellyfinAPI
import Testing
import CinemaxKit
@testable import Cinemax

/// The audio and subtitles picked by hand in one episode carry to the next
/// episodes of the series — matched by description, never by position, since
/// the next file can list its tracks in another order.
@Suite("TrackPreference")
struct TrackPreferenceTests {

    private func track(
        _ id: Int, _ label: String, language: String?, codec: String? = "ac3", forced: Bool = false
    ) -> MediaTrackInfo {
        MediaTrackInfo(id: id, label: label, isDefault: false, isForced: forced, codec: codec, language: language)
    }

    @Test("the remembered audio is found by language in a reordered episode")
    func audioFollowsLanguageNotPosition() {
        let episode1 = [track(1, "Français - AC3", language: "fre"), track(2, "English - EAC3", language: "eng", codec: "eac3")]
        let wanted = TrackPreferencePolicy.audio(episode1[1])
        let episode2 = [track(1, "English - EAC3", language: "eng", codec: "eac3"), track(2, "Français - AC3", language: "fre")]
        #expect(TrackPreferencePolicy.audioOrdinal(for: wanted, in: episode2) == 0)
    }

    @Test("same label wins, then same codec, within the language")
    func audioTieBreaks() {
        let wanted = TrackPreference.Audio(language: "eng", label: "English - Commentary", codec: "aac")
        let tracks = [
            track(1, "English - AC3 5.1", language: "eng"),
            track(2, "English - AAC", language: "eng", codec: "aac"),
            track(3, "English - Commentary", language: "eng", codec: "aac"),
        ]
        #expect(TrackPreferencePolicy.audioOrdinal(for: wanted, in: tracks) == 2)
        #expect(TrackPreferencePolicy.audioOrdinal(for: wanted, in: Array(tracks.prefix(2))) == 1)
    }

    /// Rewritten 2026-11-30: TrueHD plays (`TrueHDTempoPolicy`), so a TrueHD
    /// pick is remembered and found again like any other track — it used to be
    /// skipped so the next episode could not open silent.
    @Test("a TrueHD pick opens the next episode on TrueHD again")
    func trueHDPickIsRememberedLikeAnyTrack() {
        let wanted = TrackPreference.Audio(language: "eng", label: "English - TrueHD Atmos", codec: "truehd")
        let tracks = [
            track(1, "Français - DTS", language: "fre", codec: "dts"),
            track(2, "English - TrueHD Atmos", language: "eng", codec: "truehd"),
            track(3, "English - AC3", language: "eng"),
        ]
        #expect(TrackPreferencePolicy.audioOrdinal(for: wanted, in: tracks) == 1)
        #expect(TrackPreferencePolicy.audioOrdinal(for: wanted, in: Array(tracks.prefix(2))) == 1)
        // Another version with no TrueHD: the same language in another codec.
        #expect(TrackPreferencePolicy.audioOrdinal(for: wanted, in: [tracks[0], tracks[2]]) == 1)
    }

    @Test("no track of that language: the server decides")
    func audioWithoutMatch() {
        let wanted = TrackPreference.Audio(language: "jpn", label: "Japanese", codec: "aac")
        #expect(TrackPreferencePolicy.audioOrdinal(for: wanted, in: [track(1, "English", language: "eng")]) == nil)
    }

    @Test("subtitles off stays off")
    func subtitlesOff() {
        #expect(TrackPreferencePolicy.subtitleChoice(for: .off, in: [track(5, "Français", language: "fre")]) == .off)
        #expect(TrackPreferencePolicy.subtitle(nil) == .off)
    }

    @Test("forced and full subtitles never stand in for each other")
    func forcedIsKept() {
        let forced = TrackPreferencePolicy.subtitle(track(5, "Français (forcés)", language: "fre", forced: true))
        let full = TrackPreferencePolicy.subtitle(track(6, "Français", language: "fre"))
        let episode2 = [track(7, "Français", language: "fre"), track(8, "Français (forcés)", language: "fre", forced: true)]
        #expect(TrackPreferencePolicy.subtitleChoice(for: forced, in: episode2) == .ordinal(1))
        #expect(TrackPreferencePolicy.subtitleChoice(for: full, in: episode2) == .ordinal(0))
        #expect(TrackPreferencePolicy.subtitleChoice(for: forced, in: [track(7, "Français", language: "fre")]) == nil)
    }

    @Test("the store keeps audio and subtitles apart, per account and series")
    func storeMergesAndScopes() {
        let store = TrackPreferenceStore(defaults: .isolatedForTesting())
        let audio = TrackPreference.Audio(language: "eng", label: "English", codec: "ac3")
        store.recordAudio(audio, userId: "u1", titleId: "s1")
        store.recordSubtitle(.off, userId: "u1", titleId: "s1")
        let kept = store.preference(userId: "u1", titleId: "s1")
        #expect(kept?.audio == audio)
        #expect(kept?.subtitle == .off)
        #expect(store.preference(userId: "u2", titleId: "s1") == nil)
        #expect(store.preference(userId: "u1", titleId: "s2") == nil)
    }

    @Test("past the limit the oldest series is forgotten")
    func storeIsBounded() {
        let store = TrackPreferenceStore(defaults: .isolatedForTesting())
        let start = Date(timeIntervalSince1970: 0)
        for index in 0...TrackPreferenceStore.limit {
            store.recordSubtitle(.off, userId: "u", titleId: "s\(index)", now: start.addingTimeInterval(Double(index)))
        }
        #expect(store.preference(userId: "u", titleId: "s0") == nil)
        #expect(store.preference(userId: "u", titleId: "s1") != nil)
        #expect(store.preference(userId: "u", titleId: "s\(TrackPreferenceStore.limit)") != nil)
    }

    // MARK: Account sync

    private func pref(_ language: String, at seconds: Double) -> TrackPreference {
        TrackPreference(
            audio: .init(language: language, label: language, codec: "aac"),
            subtitle: .off,
            updatedAt: Date(timeIntervalSince1970: seconds)
        )
    }

    @Test("per title, the newer choice wins; titles from both sides are kept")
    func mergeNewestWins() {
        let local = ["s1": pref("eng", at: 20), "s2": pref("fra", at: 5)]
        let remote = ["s1": pref("fra", at: 10), "s2": pref("eng", at: 30), "s3": pref("deu", at: 1)]
        let merged = TrackPreferenceSync.merged(local, remote, limit: 500)
        #expect(merged["s1"]?.audio?.language == "eng")
        #expect(merged["s2"]?.audio?.language == "eng")
        #expect(merged["s3"]?.audio?.language == "deu")
    }

    @Test("past the limit, the oldest titles go")
    func mergeIsBounded() {
        let local = ["a": pref("eng", at: 1), "b": pref("eng", at: 3)]
        let remote = ["c": pref("eng", at: 2)]
        let merged = TrackPreferenceSync.merged(local, remote, limit: 2)
        #expect(Set(merged.keys) == ["b", "c"])
    }

    @Test("the stored value round-trips; anything unreadable is an empty copy")
    func encodingRoundTrips() {
        let entries = ["s1": pref("eng", at: 20)]
        #expect(TrackPreferenceSync.decode(TrackPreferenceSync.encode(entries)) == entries)
        #expect(TrackPreferenceSync.decode("not json").isEmpty)
        #expect(TrackPreferenceSync.decode(nil).isEmpty)
    }

    @Test("a push merges into the account's copy and keeps its other keys; nothing new writes nothing; a pull takes it in")
    @MainActor
    func pushThenPull() async {
        let api = MockAPIClient(), key = "u|\(TrackPreferenceSync.preferencesId)|\(TrackPreferenceSync.client)"
        api.displayPreferences[key] = DisplayPreferencesDto(customPrefs: [
            TrackPreferenceSync.preferenceKey: TrackPreferenceSync.encode(["other": pref("deu", at: 1)]) ?? "", "tvhome": "x"
        ])
        func stored() -> [String: TrackPreference] {
            TrackPreferenceSync.decode(api.displayPreferences[key]?.customPrefs?[TrackPreferenceSync.preferenceKey])
        }
        let store = TrackPreferenceStore(defaults: .isolatedForTesting())
        store.recordSubtitle(.off, userId: "u", titleId: "s1", now: Date(timeIntervalSince1970: 10))
        TrackPreferenceSync.push(api: api, userId: "u", store: store)
        await eventually { api.updateDisplayPreferencesCalls.count == 1 }
        #expect(Set(stored().keys) == ["other", "s1"])
        #expect(api.displayPreferences[key]?.customPrefs?["tvhome"] == "x")
        #expect(store.preference(userId: "u", titleId: "other") != nil)

        TrackPreferenceSync.push(api: api, userId: "u", store: store)
        await eventually { api.displayPreferencesReads.count == 2 }
        store.recordSubtitle(.off, userId: "u", titleId: "s2", now: Date(timeIntervalSince1970: 20))
        TrackPreferenceSync.push(api: api, userId: "u", store: store)
        await eventually { stored()["s2"] != nil }
        #expect(api.displayPreferencesReads.count == 3)
        #expect(api.updateDisplayPreferencesCalls.count == 2)

        let another = TrackPreferenceStore(defaults: .isolatedForTesting())
        await TrackPreferenceSync.pull(api: api, userId: "u", store: another)
        #expect(another.entries(userId: "u") == store.entries(userId: "u"))
    }

    @Test("absorbing the account's copy touches that account only")
    func absorbIsPerAccount() {
        let store = TrackPreferenceStore(defaults: .isolatedForTesting())
        store.recordSubtitle(.off, userId: "u1", titleId: "s1", now: Date(timeIntervalSince1970: 50))
        store.recordSubtitle(.off, userId: "u2", titleId: "s1", now: Date(timeIntervalSince1970: 50))
        store.absorb(["s1": pref("fra", at: 10), "s9": pref("eng", at: 10)], userId: "u1")
        #expect(store.preference(userId: "u1", titleId: "s1")?.audio == nil) // the newer local one stays
        #expect(store.preference(userId: "u1", titleId: "s9")?.audio?.language == "eng")
        #expect(store.preference(userId: "u2", titleId: "s9") == nil)
        #expect(store.entries(userId: "u2").count == 1)
    }

    // MARK: The held subtitle decision (SubtitleHoldPolicy)

    private func hold(
        _ held: TrackPreferencePolicy.SubtitleChoice?, _ engine: SubtitleHoldPolicy.Engine, corrections: Int = 0
    ) -> SubtitleHoldPolicy.Action {
        SubtitleHoldPolicy.action(held: held, engine: engine, corrections: corrections)
    }

    private func shown(_ selected: Int?, listed: Int = 3) -> SubtitleHoldPolicy.Engine {
        SubtitleHoldPolicy.Engine(selected: selected, listed: listed)
    }

    @Test("« off » holds: the track libVLC selects by itself is taken off again")
    func heldOffIsReasserted() {
        // The opening decided while nothing was selected yet: nothing to do then…
        #expect(hold(.off, shown(nil)) == .none)
        // …and libVLC then selected the track the file flags default.
        #expect(hold(.off, shown(0)) == .unselect)
        #expect(hold(.off, shown(2)) == .unselect)
    }

    @Test("a held track comes back when the engine shows another one, or none")
    func heldTrackIsReasserted() {
        #expect(hold(.ordinal(1), shown(1)) == .none)
        #expect(hold(.ordinal(1), shown(0)) == .select(1))
        #expect(hold(.ordinal(1), shown(nil)) == .select(1))
    }

    @Test("nothing is asserted before the wanted track is listed, or on another media's list")
    func heldTrackWaitsForItsList() {
        #expect(hold(.ordinal(3), shown(nil, listed: 3)) == .none)
        #expect(hold(.ordinal(0), shown(nil, listed: 0)) == .none)
        #expect(hold(.ordinal(1), .init(selected: 0, listed: 3, listIsCurrent: false)) == .none)
        #expect(hold(.off, .init(selected: 0, listed: 3, listIsCurrent: false)) == .none)
        // A remembered track still on its way selects itself (`LateSubtitles`).
        #expect(hold(.ordinal(1), .init(selected: nil, listed: 3, awaitingTrack: true)) == .none)
    }

    @Test("no decision held, nothing done; the fight is bounded")
    func holdIsBounded() {
        #expect(hold(nil, shown(0)) == .none)
        #expect(hold(.off, shown(0), corrections: SubtitleHoldPolicy.maxCorrections - 1) == .unselect)
        #expect(hold(.off, shown(0), corrections: SubtitleHoldPolicy.maxCorrections) == .none)
    }

    @Test("nothing is corrected before the media is open: the correction would be spent for nothing")
    func noCorrectionBeforeOpen() {
        #expect(hold(.off, .init(selected: 0, listed: 3, isOpen: false)) == .none)
        #expect(hold(.ordinal(1), .init(selected: nil, listed: 3, isOpen: false)) == .none)
        #expect(hold(.ordinal(1), .init(selected: nil, listed: 3, isOpen: true)) == .select(1))
    }

    @Test("a rebuild carries the HELD subtitle, not the engine's, which shows none while the file is on its way")
    func rebuildKeepsTheHeldSubtitle() {
        // A transcode's wanted file not landed yet: nothing selected, the decision is still [1].
        #expect(SubtitleHoldPolicy.keptOrdinal(held: .ordinal(1), engineSelected: nil) == 1)
        #expect(SubtitleHoldPolicy.keptOrdinal(held: .ordinal(1), engineSelected: 0) == 1)
        #expect(SubtitleHoldPolicy.keptOrdinal(held: .off, engineSelected: 0) == nil)
        // Nothing held (the opening never decided): what the engine shows.
        #expect(SubtitleHoldPolicy.keptOrdinal(held: nil, engineSelected: 2) == 2)
        #expect(SubtitleHoldPolicy.keptOrdinal(held: nil, engineSelected: nil) == nil)
    }

    @Test("a viewer's pick survives a transcode's error retry; anything else lets the cascade decide")
    func transcodeRetryKeepsThePick() {
        #expect(SubtitleHoldPolicy.retryRestore(held: .off, heldIsPick: true, isTranscode: true) == .off)
        #expect(SubtitleHoldPolicy.retryRestore(held: .ordinal(1), heldIsPick: true, isTranscode: true) == .ordinal(1))
        // The server's pick (not the viewer's), or a direct stream whose memory brings the pick back.
        #expect(SubtitleHoldPolicy.retryRestore(held: .ordinal(0), heldIsPick: false, isTranscode: true) == nil)
        #expect(SubtitleHoldPolicy.retryRestore(held: .off, heldIsPick: true, isTranscode: false) == nil)
    }
}

