import Foundation

/// The engine rate that makes a Dolby TrueHD track audible on Apple.
///
/// **Why.** libVLC decodes TrueHD / MLP fine (libavcodec), but its decoder hands
/// the audio output one block per TrueHD access unit: 40 frames at 48 kHz,
/// about 1 200 blocks per second. The Apple output libVLC 4 uses,
/// `avsamplebuffer` (`AVSampleBufferAudioRenderer`), wraps each block in its own
/// `CMSampleBuffer` and renders that stream as SILENCE: counters say every
/// buffer was played and none lost, no error anywhere. DTS-HD 7.1 in the same
/// format and channel count (512-frame blocks) is audible. Measured on the
/// owner's iPhone and Apple TV, 2026-11-30 (`truehd-report.md` §10–14).
///
/// **The lever.** At any playback rate other than 1.0, libVLC's `scaletempo`
/// filter regroups the decoded audio into 30 ms strides (1 440 frames) before
/// the output. libVLC rounds the rate to an integer sample rate
/// (`lroundf(48000 × rate)`), so the smallest rate that engages it is just above
/// 1 + 0.5/48000; `48001/48000` is used because scaletempo's scale then equals
/// the clock rate exactly. The owner heard the TrueHD Atmos 7.1 track on his
/// Apple TV at this rate and judged it fine (2026-11-30, D1).
///
/// **What it costs** (measured on the simulators, scaletempo's default 14 ms
/// overlap search): on music-like content 74 % of 50 ms windows stay bit-exact,
/// with about 5 cross-faded splices per second (up to ~13 ms); steady tones are
/// bit-exact except one sample per second. Picture, sound and subtitles all
/// follow libVLC's clock, so they stay locked to each other; against the wall
/// clock a film ends ~150 ms early per 2 h (2.08·10⁻⁵). In a Watch Together
/// group that is ≈ 225 ms over 3 h, under the 500 ms seek tolerance — the owner
/// accepts it, so the rate also applies in a group.
///
/// **Scope.** Only a TrueHD / MLP track, only at the user's speed of exactly
/// 1.0 (any other speed already engages scaletempo), never on a live stream (a
/// live input refuses rate changes, and drifting from the live edge is wrong).
/// Every other track plays at exactly the user's rate. Pure; the presenter owns
/// the engine call (`VLCStreamPresenter.applyEngineRate`).
enum TrueHDTempoPolicy {
    /// 48001/48000: the smallest whole-Hz step above 48 kHz, so `scaletempo`
    /// engages and its scale matches the clock rate.
    static let regroupingRate: Float = 48001.0 / 48000.0

    /// libVLC reads its rate back as a Float that can differ from the value
    /// set in the last bits. Below this, the engine already runs at the target.
    static let tolerance: Float = 1e-6

    /// Codec names TrueHD / MLP is reported under: Jellyfin's (`truehd`, `mlp`)
    /// and libVLC's fourccs (`mlpa` as seen on the devices, `trhd`, `mlp `).
    static let trueHDCodecs: Set<String> = ["truehd", "mlp", "mlpa", "trhd"]

    static func isTrueHD(_ codec: String?) -> Bool {
        guard let codec = codec?.trimmingCharacters(in: .whitespaces).lowercased(), !codec.isEmpty else {
            return false
        }
        return trueHDCodecs.contains(codec)
    }

    /// The rate to hand libVLC for the SELECTED audio track. `audioCodecs` are
    /// the names that track is known under (libVLC's fourcc, Jellyfin's codec):
    /// any of them being TrueHD is enough, since either side can be missing.
    static func engineRate(audioCodecs: [String?], userRate: Float, isLive: Bool) -> Float {
        guard !isLive, userRate == 1.0, audioCodecs.contains(where: isTrueHD) else { return userRate }
        return regroupingRate
    }

    /// Single-codec convenience.
    static func engineRate(audioCodec: String?, userRate: Float, isLive: Bool) -> Float {
        engineRate(audioCodecs: [audioCodec], userRate: userRate, isLive: isLive)
    }

    /// Whether the engine, now at `current`, must be set to `target`. Replaces
    /// the old 0.01 threshold, which could not see a 2·10⁻⁵ step.
    static func needsApply(current: Float, target: Float) -> Bool {
        abs(current - target) > tolerance
    }
}
