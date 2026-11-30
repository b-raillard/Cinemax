import Testing
import CinemaxKit
@testable import Cinemax

/// A file whose default audio track was Dolby TrueHD opened **silent** on the
/// VLC engine (2026-08-31), so the default steers away from TrueHD when another
/// track exists. TrueHD plays since 2026-11-30 (`TrueHDTempoPolicy`); whether it
/// may be the default again is the owner's separate decision.
@Suite("AudioTrackPolicy.defaultOrdinal")
struct AudioTrackPolicyTests {

    private func track(
        _ id: Int,
        codec: String? = "ac3",
        language: String? = "eng",
        isDefault: Bool = false
    ) -> MediaTrackInfo {
        MediaTrackInfo(
            id: id,
            label: "Track \(id)",
            isDefault: isDefault,
            isForced: false,
            codec: codec,
            language: language
        )
    }

    @Test("an ordinary default is applied untouched")
    func ordinaryDefaultPassesThrough() {
        let tracks = [track(1, language: "fre"), track(2, isDefault: true)]
        #expect(AudioTrackPolicy.defaultOrdinal(tracks: tracks, serverDefaultId: 2) == 1)
    }

    /// The measured case: « Hunger Games : La Révolte - partie 2 ».
    @Test("a TrueHD default is replaced by the audible alternative")
    func trueHDDefaultIsReplaced() {
        let tracks = [
            track(1, codec: "dts", language: "fre"),
            track(2, codec: "truehd", language: "eng", isDefault: true),
        ]
        #expect(AudioTrackPolicy.defaultOrdinal(tracks: tracks, serverDefaultId: 2) == 0)
    }

    @Test("mlp — TrueHD's own core codec name — is refused too")
    func mlpIsRefused() {
        let tracks = [track(1, codec: "mlp", language: "eng", isDefault: true), track(2, codec: "eac3", language: "eng")]
        #expect(AudioTrackPolicy.defaultOrdinal(tracks: tracks, serverDefaultId: 1) == 1)
    }

    @Test("the codec test is case- and whitespace-insensitive")
    func codecMatchingIsLenient() {
        let tracks = [track(1, codec: " TrueHD ", language: "eng", isDefault: true), track(2, codec: "ac3", language: "eng")]
        #expect(AudioTrackPolicy.defaultOrdinal(tracks: tracks, serverDefaultId: 1) == 1)
    }

    @Test("the replacement keeps the language when an audible track shares it")
    func languageIsPreserved() {
        // Dropping to "first audible" here would switch the user to French as a
        // side effect of a codec problem.
        let tracks = [
            track(1, codec: "ac3", language: "fre"),
            track(2, codec: "truehd", language: "eng", isDefault: true),
            track(3, codec: "ac3", language: "eng"),
        ]
        #expect(AudioTrackPolicy.defaultOrdinal(tracks: tracks, serverDefaultId: 2) == 2)
    }

    @Test("regional variants count as the same language")
    func regionalVariantsMatch() {
        let tracks = [
            track(1, codec: "ac3", language: "fre"),
            track(2, codec: "truehd", language: "EN-GB", isDefault: true),
            track(3, codec: "ac3", language: "en"),
        ]
        #expect(AudioTrackPolicy.defaultOrdinal(tracks: tracks, serverDefaultId: 2) == 2)
    }

    @Test("a source with only silent tracks keeps the server's choice")
    func allSilentKeepsServerPick() {
        // Nothing better to offer — diverging would only make this client
        // disagree with every other one for no gain.
        let tracks = [track(1, codec: "truehd", language: "eng"), track(2, codec: "truehd", language: "fre", isDefault: true)]
        #expect(AudioTrackPolicy.defaultOrdinal(tracks: tracks, serverDefaultId: 2) == 1)
    }

    @Test("an unknown or absent codec is treated as audible, never refused")
    func unknownCodecIsTrusted() {
        #expect(AudioTrackPolicy.isAudible(track(1, codec: nil)))
        #expect(AudioTrackPolicy.isAudible(track(1, codec: "")))
        #expect(AudioTrackPolicy.isAudible(track(1, codec: "some-future-codec")))
    }

    @Test("DTS-HD, EAC3 and AC3 are never refused")
    func lossyAndDTSStayAudible() {
        for codec in ["dts", "dtshd", "eac3", "ac3", "aac", "flac", "opus"] {
            #expect(AudioTrackPolicy.isAudible(track(1, codec: codec)), "\(codec) must stay selectable")
        }
    }

    @Test("no server default, or one this source doesn't carry, leaves the engine alone")
    func absentDefaultIsANoOp() {
        let tracks = [track(1), track(2)]
        #expect(AudioTrackPolicy.defaultOrdinal(tracks: tracks, serverDefaultId: nil) == nil)
        #expect(AudioTrackPolicy.defaultOrdinal(tracks: tracks, serverDefaultId: 99) == nil)
        #expect(AudioTrackPolicy.defaultOrdinal(tracks: [], serverDefaultId: 1) == nil)
    }
}

/// TrueHD / MLP is played at 48001/48000 so libVLC's `scaletempo` regroups its
/// 40-frame blocks — `avsamplebuffer` renders them silent otherwise (measured
/// on the owner's devices, 2026-11-30). Only a TrueHD track, only at the user's
/// speed of exactly 1×, never live; every other case plays at the user's rate.
/// (This suite replaces the former « manual pick verdict » one: a hand-picked
/// TrueHD track is no longer tagged or explained — it plays.)
@Suite("TrueHDTempoPolicy")
struct TrueHDTempoPolicyTests {

    private let epsilon = TrueHDTempoPolicy.regroupingRate

    @Test("an audible codec plays at the user's rate")
    func otherCodecsKeepTheUserRate() {
        for codec in ["dts", "dts ", "a52 ", "ac3", "eac3", "aac", "mp4a", "flac"] {
            #expect(TrueHDTempoPolicy.engineRate(audioCodec: codec, userRate: 1.0, isLive: false) == 1.0, "\(codec)")
        }
    }

    /// The acceptance case: the owner's « VO TrueHD Atmos 7.1 », heard at this
    /// rate on his Apple TV (2026-11-30).
    @Test("a TrueHD track at 1× runs the engine at 48001/48000")
    func trueHDAtOneRunsTheRegroupingRate() {
        #expect(TrueHDTempoPolicy.engineRate(audioCodec: "truehd", userRate: 1.0, isLive: false) == epsilon)
        #expect(TrueHDTempoPolicy.engineRate(audioCodec: "mlpa", userRate: 1.0, isLive: false) == epsilon)
    }

    @Test("48001/48000 is the smallest whole-Hz step libVLC turns into a scaletempo scale")
    func regroupingRateIsTheSmallestEngagingStep() {
        // libVLC: rate_filter.i_rate = lroundf(nominal × rate). 1.0 must stay 48000,
        // the regrouping rate must give 48001, i.e. engage scaletempo.
        #expect(Int((48000 * epsilon).rounded()) == 48001)
        #expect(Int((48000 * Float(1.00001)).rounded()) == 48000)
        #expect(epsilon > 1 + 0.5 / 48000)
        #expect(epsilon < 1.0001)
    }

    @Test("every name TrueHD is reported under, whatever its case or padding")
    func everyTrueHDNameIsRecognised() {
        for codec in ["truehd", "TrueHD", " MLP ", "mlp ", "mlpa", "trhd"] {
            #expect(TrueHDTempoPolicy.isTrueHD(codec), "\(codec)")
        }
        #expect(TrueHDTempoPolicy.engineRate(audioCodec: " MLP ", userRate: 1.0, isLive: false) == epsilon)
    }

    @Test("any other speed is the user's own — scaletempo already regroups there")
    func otherSpeedsAreTheUsersOwn() {
        for rate: Float in [0.5, 0.75, 1.25, 1.5, 2.0] {
            #expect(TrueHDTempoPolicy.engineRate(audioCodec: "truehd", userRate: rate, isLive: false) == rate)
        }
    }

    @Test("an unknown or absent codec plays at the user's rate")
    func unknownCodecKeepsTheUserRate() {
        for codec in [nil, "", "  ", "some-future-codec"] {
            #expect(!TrueHDTempoPolicy.isTrueHD(codec))
            #expect(TrueHDTempoPolicy.engineRate(audioCodec: codec, userRate: 1.0, isLive: false) == 1.0)
        }
    }

    @Test("a live stream never gets the regrouping rate")
    func liveNeverRegroups() {
        #expect(TrueHDTempoPolicy.engineRate(audioCodec: "truehd", userRate: 1.0, isLive: true) == 1.0)
        #expect(TrueHDTempoPolicy.engineRate(audioCodec: "truehd", userRate: 1.25, isLive: true) == 1.25)
    }

    @Test("either name of the selected track is enough: libVLC's fourcc or Jellyfin's codec")
    func eitherTrackNameIsEnough() {
        #expect(TrueHDTempoPolicy.engineRate(audioCodecs: ["mlpa", nil], userRate: 1.0, isLive: false) == epsilon)
        #expect(TrueHDTempoPolicy.engineRate(audioCodecs: [nil, "truehd"], userRate: 1.0, isLive: false) == epsilon)
        #expect(TrueHDTempoPolicy.engineRate(audioCodecs: ["dts ", "dts"], userRate: 1.0, isLive: false) == 1.0)
        #expect(TrueHDTempoPolicy.engineRate(audioCodecs: [], userRate: 1.0, isLive: false) == 1.0)
    }

    @Test("the funnel re-applies only past 1e-6: it sees the TrueHD step, ignores Float read-back noise")
    func needsApplySeesTheStep() {
        #expect(TrueHDTempoPolicy.needsApply(current: 1.0, target: epsilon))
        #expect(TrueHDTempoPolicy.needsApply(current: epsilon, target: 1.0))
        #expect(!TrueHDTempoPolicy.needsApply(current: 1.0000207, target: epsilon))
        #expect(!TrueHDTempoPolicy.needsApply(current: 1.25, target: 1.25))
        #expect(TrueHDTempoPolicy.needsApply(current: 2.0, target: epsilon))
    }
}
