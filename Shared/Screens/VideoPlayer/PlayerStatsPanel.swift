import UIKit

/// The lines of the stats overlay (« nerd stats »), built from plain values so
/// a test never needs SwiftVLC's tracks or statistics.
enum PlayerStatsText {
    struct Video {
        var width: Int?
        var height: Int?
        /// libVLC's fourcc, least significant byte first.
        var codec: Int
        var frameRate: Double?
    }

    struct Audio {
        var codec: Int
        var channels: Int?
        var sampleRate: Int?
    }

    struct Counters {
        var inputBitrate: Float
        var demuxBitrate: Float
        var lostPictures: UInt64
        var latePictures: UInt64
        var lostAudioBuffers: UInt64
        var demuxCorrupted: UInt64
        var demuxDiscontinuity: UInt64
    }

    struct Snapshot {
        var viaProxy: Bool
        var playMethod: String
        var video: Video?
        var audio: Audio?
        var counters: Counters?
        /// The decode/render chain libVLC actually selected (hardware
        /// videotoolbox vs software avcodec, vout, interop, any CPU converter)
        /// — parsed from the engine's own module-selection log lines.
        var modules: String?
    }

    static func lines(_ snapshot: Snapshot, localize: (String) -> String) -> [String] {
        var lines = [localize(snapshot.viaProxy ? "player.stats.proxy" : "player.stats.direct")
            + " · \(snapshot.playMethod)"]
        if let v = snapshot.video {
            var parts: [String] = []
            if let w = v.width, let h = v.height { parts.append("\(w)×\(h)") }
            parts.append(fourCC(v.codec))
            if let f = v.frameRate, f > 0 { parts.append(String(format: "%.4g fps", f)) }
            lines.append("\(localize("player.stats.video")) : " + parts.joined(separator: " · "))
        }
        if let a = snapshot.audio {
            var parts = [fourCC(a.codec)]
            if let c = a.channels, c > 0 { parts.append("\(c) ch") }
            if let s = a.sampleRate, s > 0 { parts.append("\(s / 1000) kHz") }
            lines.append("\(localize("player.stats.audio")) : " + parts.joined(separator: " · "))
        }
        if let s = snapshot.counters {
            // libVLC reports raw f_input_bitrate; ×8000 is what VLC's own UI
            // shows as kb/s.
            lines.append(String(
                format: "%@ : %.0f kb/s · demux %.0f kb/s",
                localize("player.stats.bitrate"), s.inputBitrate * 8000, s.demuxBitrate * 8000
            ))
            lines.append("\(localize("player.stats.dropped")) : \(s.lostPictures) · \(s.latePictures) late · \(s.lostAudioBuffers) audio")
            // Container-level trouble (bad interleave, resync storms) shows up
            // here while throughput still looks healthy.
            lines.append("\(localize("player.stats.demux")) : \(s.demuxCorrupted) corrupt · \(s.demuxDiscontinuity) discont")
        }
        if let modules = snapshot.modules {
            lines.append("\(localize("player.stats.modules")) : \(modules)")
        }
        return lines
    }

    /// The table mode's two columns; the first takes the odd line.
    static func columns(_ lines: [String]) -> (first: String, second: String) {
        let half = (lines.count + 1) / 2
        return (lines.prefix(half).joined(separator: "\n"), lines.dropFirst(half).joined(separator: "\n"))
    }

    /// FourCC codec int → printable tag ("hev1", "h264", "ac-3"…).
    static func fourCC(_ codec: Int) -> String {
        let v = UInt32(truncatingIfNeeded: codec)
        let chars = [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]
            .map { c -> Character in
                let scalar = Unicode.Scalar(UInt8(c))
                return (32...126).contains(c) ? Character(scalar) : "?"
            }
        return String(chars).trimmingCharacters(in: .whitespaces)
    }
}

/// The stats overlay's view: the text and its two layouts. The presenter owns
/// when it shows and the 1 s repaint, and adds it OUTSIDE the HUD container so
/// it stays readable while the controls are hidden.
final class PlayerStatsPanel: UIView {
    private let label = UILabel()
    /// Second column, used in the iOS table mode only (empty otherwise).
    private let label2 = UILabel()
    /// Regular: `label` spans the panel. Table mode: two columns, panel
    /// pinned to the full width so they split it evenly.
    private var oneColumn: [NSLayoutConstraint] = []
    private var twoColumns: [NSLayoutConstraint] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = UIColor.black.withAlphaComponent(0.6)
        layer.cornerRadius = 10
        isHidden = true
        // This is a sibling of the presenter's `videoView` added after it, so
        // it wins the hit-test, and `shouldReceive` only admits the player's
        // gestures for `touch.view === videoView`. Without this the panel was a
        // dead zone — swipe-down-to-dismiss, tap-to-toggle-the-HUD and
        // hold-to-2× were all swallowed inside its bounds, past the HUD's fade
        // since the panel outlives it.
        isUserInteractionEnabled = false
        for l in [label, label2] {
            l.translatesAutoresizingMaskIntoConstraints = false
            l.numberOfLines = 0
            l.textColor = .white
            #if os(tvOS)
            l.font = .monospacedSystemFont(ofSize: 23, weight: .regular)
            #else
            l.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            #endif
            addSubview(l)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    /// Constrains the panel inside its superview: hanging `below` that anchor
    /// in one column, or at the bottom of `videoArea` in two (`setTwoColumns`).
    func pin(leading: NSLayoutXAxisAnchor, below: NSLayoutYAxisAnchor, safe: UILayoutGuide, videoArea: UILayoutGuide) {
        // Each column's bottom stays inside the panel; the panel hugs the
        // taller one (low-priority equalities). With the second column empty
        // this is exactly the single-label panel it always was.
        let hug1 = label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        let hug2 = label2.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        hug1.priority = .defaultLow
        hug2.priority = .defaultLow
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: leading),
            // Without a trailing bound the multi-line label never wraps and the
            // Modules line runs off-screen.
            trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            label.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -10),
            hug1,
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label2.topAnchor.constraint(equalTo: label.topAnchor),
            label2.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -10),
            hug2,
            label2.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        ])
        oneColumn = [
            topAnchor.constraint(equalTo: below, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            label2.widthAnchor.constraint(equalToConstant: 0)
        ]
        twoColumns = [
            // Table mode: in the black band BELOW the picture, just above the
            // fold — the band above it carries the status bar (measured on the
            // Duo simulator: the panel hanging from the title covered the image).
            bottomAnchor.constraint(equalTo: videoArea.bottomAnchor, constant: -8),
            trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -14),
            label.trailingAnchor.constraint(equalTo: label2.leadingAnchor, constant: -18),
            label2.widthAnchor.constraint(equalTo: label.widthAnchor)
        ]
        NSLayoutConstraint.activate(oneColumn)
    }

    func setTwoColumns(_ two: Bool) {
        NSLayoutConstraint.deactivate(two ? oneColumn : twoColumns)
        NSLayoutConstraint.activate(two ? twoColumns : oneColumn)
    }

    func show(_ lines: [String], inTwoColumns: Bool) {
        if inTwoColumns {
            // The panel fits in the black band under the picture instead of
            // covering it.
            (label.text, label2.text) = PlayerStatsText.columns(lines)
        } else {
            label2.text = nil
            label.text = lines.joined(separator: "\n")
        }
    }
}
