import Testing
import UIKit
@testable import Cinemax

/// The stats overlay's text. The expected lines were printed by the presenter's
/// own inline code before it moved here, odd cases included.
@Suite("Player stats text")
struct PlayerStatsTextTests {
    private func lines(_ snapshot: PlayerStatsText.Snapshot) -> [String] {
        let bundle = Bundle.localizedBundle(for: "fr")
        return PlayerStatsText.lines(snapshot) { bundle.localizedString(forKey: $0, value: nil, table: nil) }
    }

    /// "hevc" → the int libVLC hands out, least significant byte first.
    private func code(_ tag: String) -> Int {
        tag.utf8.enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
    }

    @Test("every line, in order")
    func full() {
        #expect(lines(.init(
            viaProxy: false, playMethod: "DirectPlay",
            video: .init(width: 3840, height: 2160, codec: code("hevc"), frameRate: 24000.0 / 1001),
            audio: .init(codec: code("mlpa"), channels: 8, sampleRate: 48000),
            counters: .init(inputBitrate: 0.6251, demuxBitrate: 0.4998, lostPictures: 3, latePictures: 12,
                            lostAudioBuffers: 1, demuxCorrupted: 2, demuxDiscontinuity: 5),
            modules: "vdec videotoolbox · vout samplebufferdisplay"
        )) == [
            "Lecture directe · DirectPlay",
            "Vidéo : 3840×2160 · hevc · 23.98 fps",
            "Audio : mlpa · 8 ch · 48 kHz",
            "Débit : 5001 kb/s · demux 3998 kb/s",
            "Images perdues : 3 · 12 late · 1 audio",
            "Demux : 2 corrupt · 5 discont",
            "Modules : vdec videotoolbox · vout samplebufferdisplay"
        ])
    }

    @Test("nothing known yet: the transport line alone")
    func transportOnly() {
        #expect(lines(.init(viaProxy: true, playMethod: "Transcode")) == ["Via proxy · Transcode"])
    }

    @Test("a missing or zero fact is left out, never printed as 0")
    func missingFacts() {
        #expect(lines(.init(
            viaProxy: true, playMethod: "DirectStream",
            // A width without a height prints no size at all.
            video: .init(width: 1920, height: nil, codec: code("h264"), frameRate: 0),
            audio: .init(codec: code("a52 "), channels: 0, sampleRate: 0),
            modules: ""
        )) == ["Via proxy · DirectStream", "Vidéo : h264", "Audio : a52", "Modules : "])
    }

    @Test("today's oddities: a 0×0 size and an unknown codec print, 44.1 kHz truncates, 119.88 rounds")
    func oddities() {
        #expect(lines(.init(
            viaProxy: false, playMethod: "DirectPlay",
            video: .init(width: 0, height: 0, codec: 0, frameRate: 119.88),
            audio: .init(codec: code("ac-3"), channels: 6, sampleRate: 44100),
            counters: .init(inputBitrate: 0, demuxBitrate: 0, lostPictures: 0, latePictures: 0,
                            lostAudioBuffers: 0, demuxCorrupted: 0, demuxDiscontinuity: 0)
        )) == [
            "Lecture directe · DirectPlay",
            "Vidéo : 0×0 · ???? · 119.9 fps",
            "Audio : ac-3 · 6 ch · 44 kHz",
            "Débit : 0 kb/s · demux 0 kb/s",
            "Images perdues : 0 · 0 late · 0 audio",
            "Demux : 0 corrupt · 0 discont"
        ])
    }

    @Test("a fourcc: padding trimmed, unprintable bytes as « ? », high bits dropped")
    func fourCC() {
        #expect(PlayerStatsText.fourCC(code("hevc")) == "hevc")
        #expect(PlayerStatsText.fourCC(code("a52 ")) == "a52")
        #expect(PlayerStatsText.fourCC(0) == "????")
        #expect(PlayerStatsText.fourCC(-1) == "????")
        #expect(PlayerStatsText.fourCC(0x7F7E_2020) == "~?")
        #expect(PlayerStatsText.fourCC(0x1_0000_0000 | code("hev1")) == "hev1")
    }

    @Test("table mode's columns: the first takes the odd line")
    func columns() {
        #expect(PlayerStatsText.columns(["a", "b", "c", "d", "e"]) == ("a\nb\nc", "d\ne"))
        #expect(PlayerStatsText.columns(["a", "b"]) == ("a", "b"))
        #expect(PlayerStatsText.columns(["a"]) == ("a", ""))
        #expect(PlayerStatsText.columns([]) == ("", ""))
    }

    @MainActor
    @Test("the panel starts hidden, takes no touch, and goes from one column to two and back")
    func panel() throws {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let anchor = UIView()
        anchor.translatesAutoresizingMaskIntoConstraints = false
        let area = UILayoutGuide()
        host.addSubview(anchor)
        host.addLayoutGuide(area)
        let panel = PlayerStatsPanel()
        host.addSubview(panel)
        NSLayoutConstraint.activate([
            anchor.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 20),
            anchor.topAnchor.constraint(equalTo: host.topAnchor, constant: 30),
            anchor.widthAnchor.constraint(equalToConstant: 100),
            anchor.heightAnchor.constraint(equalToConstant: 20),
            area.topAnchor.constraint(equalTo: host.topAnchor),
            area.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            area.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            area.heightAnchor.constraint(equalToConstant: 300)
        ])
        panel.pin(leading: anchor.leadingAnchor, below: anchor.bottomAnchor,
                  safe: host.safeAreaLayoutGuide, videoArea: area)
        #expect(panel.isHidden)
        #expect(!panel.isUserInteractionEnabled)

        // Out of a window, a constraint change alone does not mark the host.
        func layOut() {
            host.setNeedsLayout()
            host.layoutIfNeeded()
        }
        let labels = panel.subviews.compactMap { $0 as? UILabel }
        try #require(labels.count == 2)
        panel.show(["a", "b", "c"], inTwoColumns: false)
        layOut()
        #expect(labels.map(\.text) == ["a\nb\nc", nil])
        #expect(panel.frame.minX == 20)
        #expect(panel.frame.minY == 62) // 12 under the anchor
        #expect(labels[1].frame.width == 0)

        panel.setTwoColumns(true)
        panel.show(["a", "b", "c"], inTwoColumns: true)
        layOut()
        #expect(labels.map(\.text) == ["a\nb", "c"])
        #expect(panel.frame.maxY == 292) // 8 above the area's bottom
        #expect(panel.frame.maxX == 786)
        #expect(labels[0].frame.width == labels[1].frame.width)

        panel.setTwoColumns(false)
        panel.show(["a"], inTwoColumns: false)
        layOut()
        #expect(labels.map(\.text) == ["a", nil])
        #expect(panel.frame.minY == 62)
    }
}
