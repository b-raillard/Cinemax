import CinemaxKit
import Foundation
import JellyfinAPI
import Testing
@testable import Cinemax

private func subtitle(
    _ language: String?, path: String? = nil, forced: Bool = false, index: Int = 0
) -> MediaStream {
    var stream = MediaStream()
    stream.type = .subtitle
    stream.language = language
    stream.path = path
    stream.isExternal = path != nil
    stream.isForced = forced
    stream.index = index
    return stream
}

private func source(_ id: String, _ tracks: [MediaStream] = [], type: VideoType? = .videoFile) -> MediaSourceInfo {
    var source = MediaSourceInfo()
    source.id = id
    source.mediaStreams = tracks
    source.videoType = type
    return source
}

private func item(_ type: BaseItemKind, id: String = "film") -> BaseItemDto {
    var item = BaseItemDto()
    item.id = id
    item.type = type
    item.name = "Titre"
    return item
}

private func result(_ id: String?, exact: Bool? = nil) -> RemoteSubtitleInfo {
    var info = RemoteSubtitleInfo()
    info.id = id
    info.isHashMatch = exact
    return info
}

@Suite("Subtitle search policy")
struct SubtitleSearchPolicyTests {

    @Test("offered to an administrator and to an account given the right, to nobody else")
    func rights() {
        var refused = UserPolicy(authenticationProviderID: "", passwordResetProviderID: "")
        refused.enableSubtitleManagement = false
        var allowed = refused
        allowed.enableSubtitleManagement = true
        #expect(SubtitleSearchPolicy.isAllowed(isAdministrator: true, policy: nil))
        #expect(SubtitleSearchPolicy.isAllowed(isAdministrator: false, policy: allowed))
        #expect(!SubtitleSearchPolicy.isAllowed(isAdministrator: false, policy: refused))
        #expect(!SubtitleSearchPolicy.isAllowed(isAdministrator: false, policy: nil))
    }

    @Test("a film or an episode held as one file can be searched, nothing else")
    func targets() {
        #expect(SubtitleSearchTarget(item: item(.movie), source: source("film")) != nil)
        #expect(SubtitleSearchTarget(item: item(.episode), source: source("film", type: nil)) != nil)
        #expect(SubtitleSearchTarget(item: item(.series), source: source("film")) == nil)
        #expect(SubtitleSearchTarget(item: item(.movie), source: source("film", type: .dvd)) == nil)
        #expect(SubtitleSearchTarget(item: item(.movie), source: nil) == nil)
        var missing = item(.episode)
        missing.locationType = .virtual
        #expect(SubtitleSearchTarget(item: missing, source: source("film")) == nil)
    }

    @Test("a version is asked for by its own id, the item read by the item's")
    func versionId() throws {
        let target = try #require(SubtitleSearchTarget(item: item(.movie), source: source("version-4k")))
        #expect(target.fileId == "version-4k")
        #expect(target.itemId == "film")
    }

    @Test("opens on the account's subtitle language, else the app's")
    func defaultLanguage() {
        #expect(SubtitleSearchPolicy.defaultLanguage(account: "ger", app: "fr") == "de")
        #expect(SubtitleSearchPolicy.defaultLanguage(account: nil, app: "fr") == "fr")
        #expect(SubtitleSearchPolicy.defaultLanguage(account: "", app: "en") == "en")
    }

    @Test("one entry per language, asked with three letters, named in the app's language")
    func languages() {
        let french = Locale(identifier: "fr_FR")
        let list = SubtitleSearchPolicy.languages(
            [ServerCulture(code: "pt", displayName: "Portuguese", threeLetterCode: "por"),
             ServerCulture(code: "pt-br", displayName: "Portuguese (Brazil)", threeLetterCode: "por"),
             ServerCulture(code: "fr", displayName: "French", threeLetterCode: "fra")],
            needed: ["fr"], locale: french)
        #expect(list.map(\.id) == ["fr", "pt"])
        #expect(list.map(\.requestCode) == ["fra", "por"])
        #expect(list.map(\.name) == ["Français", "Portugais"])
        // The server's list never came: the preselected language still works.
        #expect(SubtitleSearchPolicy.languages([], needed: ["fr"], locale: french).map(\.requestCode) == ["fr"])
    }

    @Test("a language is « forced » only when no full track covers it")
    func present() {
        let list = SubtitleSearchPolicy.present(
            [subtitle("fre", forced: true), subtitle("eng"), subtitle("fra"), subtitle("spa", forced: true), subtitle("und")])
        #expect(list.map(\.key) == ["fr", "en", "es", nil])
        #expect(list.map(\.isForcedOnly) == [false, false, true, false])
    }

    @Test("an exact match comes first, the server's order stands otherwise")
    func order() {
        let sorted = SubtitleSearchPolicy.ordered(
            [result("a"), result("b", exact: true), result(nil), result("c", exact: false), result("d", exact: true)])
        #expect(sorted.map(\.id) == ["b", "d", "a", "c"])
    }

    @Test("only a new subtitle FILE counts: not a renumbered or an embedded track")
    func newFile() {
        let before = [subtitle("fra", path: "/m/film.fra.srt", index: 0), subtitle("eng", index: 3)]
        #expect(!SubtitleSearchPolicy.hasNewFile(before: before, after: before))
        #expect(!SubtitleSearchPolicy.hasNewFile(
            before: before, after: [subtitle("fra", path: "/m/film.fra.srt", index: 1), subtitle("eng", index: 4)]))
        #expect(!SubtitleSearchPolicy.hasNewFile(before: before, after: before + [subtitle("spa")]))
        #expect(!SubtitleSearchPolicy.hasNewFile(before: before, after: []))
        // Same language as one already there: a second file.
        #expect(SubtitleSearchPolicy.hasNewFile(before: before, after: before + [subtitle("fra", path: "/m/film.fra.0.srt")]))
    }
}

@Suite("Subtitle requests")
struct SubtitleRequestPathTests {
    /// No server: a string that passes the check ends on `.notConnected`.
    private func refuses(_ request: (JellyfinAPIClient) async throws -> Void) async -> Bool {
        do {
            try await request(JellyfinAPIClient())
        } catch JellyfinError.malformedRecord {
            return true
        } catch {}
        return false
    }

    @Test("an id that would leave its path segment is never sent", arguments: [
        "", ".", "..", "h_a/b", "../../Users", "a\\b", "a%2Fb", "a?b", "a#b", "a\nb", "a\u{0}b"
    ])
    func refused(id: String) async {
        #expect(await refuses { try await $0.downloadRemoteSubtitle(itemId: "film", subtitleId: id) })
        #expect(await refuses { try await $0.downloadRemoteSubtitle(itemId: id, subtitleId: "h_srt-fra-1") })
        #expect(await refuses { _ = try await $0.searchRemoteSubtitles(itemId: id, language: "fra") })
        #expect(await refuses { _ = try await $0.searchRemoteSubtitles(itemId: "film", language: id) })
    }

    @Test("the ids the providers build go through", arguments: [
        "0b3a1f8e6e1d4d0f9c2b7a5d8e4f1c22_srt-fra-1234567-sdh-forced", "0b3a_eyJJZCI6IjEyIn0=", "0b3a_ZnJ8aHR0cHM6-_A+", "0b3a_1.2..3"
    ])
    func accepted(id: String) async {
        #expect(!(await refuses { try await $0.downloadRemoteSubtitle(itemId: "film", subtitleId: id) }))
    }
}

@Suite("Subtitle search sheet")
@MainActor
struct SubtitleSearchModelTests {
    private func model() throws -> SubtitleSearchModel {
        let target = try #require(SubtitleSearchTarget(item: item(.movie), source: source("version")))
        return SubtitleSearchModel(target: target, defaultLanguage: "fr", locale: Locale(identifier: "fr_FR"))
    }

    @Test("one press is one search; choosing a language asks nothing")
    func oneSearchPerPress() async throws {
        let api = MockAPIClient()
        let latch = TestLatch()
        api.searchSubtitlesHandler = { _, _ in await latch.wait(); return [result("a")] }
        let model = try model()
        await model.loadLanguages(api: api, locale: Locale(identifier: "fr_FR"))
        model.select("fr")
        #expect(api.searchSubtitlesCalls.isEmpty)
        model.search(api: api, loc: LocalizationManager())
        model.search(api: api, loc: LocalizationManager())
        latch.open()
        await model.searchTask?.value
        #expect(api.searchSubtitlesCalls.map(\.itemId) == ["version"])
        #expect(model.phase == .results([result("a")]))
    }

    @Test("a refusal and an outage end on a message, not on an empty list")
    func failure() async throws {
        let api = MockAPIClient()
        api.searchSubtitlesHandler = { _, _ in throw JellyfinError.forbidden }
        let loc = LocalizationManager()
        let model = try model()
        model.search(api: api, loc: loc)
        await model.searchTask?.value
        #expect(model.phase == .failed(loc.localized("subtitles.search.forbidden")))
        #expect(api.searchSubtitlesCalls.count == 1)
    }
}

@Suite("Subtitle download")
@MainActor
struct SubtitleDownloadTests {
    /// One download on a clock that only the pauses move.
    @MainActor private final class Bench {
        let api = MockAPIClient()
        let center = SubtitleDownloadCenter()
        let toast = ToastCenter()
        let loc = LocalizationManager()
        let target: SubtitleSearchTarget
        var elapsed: Duration = .zero
        var isCurrent = true

        init() throws {
            target = try #require(SubtitleSearchTarget(item: item(.movie), source: source("version")))
            let start = ContinuousClock.now
            center.now = { [unowned self] in start.advanced(by: elapsed) }
            center.pause = { [unowned self] in elapsed += $0 }
        }

        func run() async -> SubtitleDownloadCenter.Phase? {
            center.start("srt-1", for: target, session: .init(api: api, userId: "u") { [unowned self] in isCurrent },
                         loc: loc, toast: toast)
            await center.tasks[target.id]?.value
            return center.phases[target.id]
        }
    }

    private nonisolated static let landed = [source("other"), source("version", [subtitle("fra", path: "/m/film.fra.srt")])]

    @Test("« ajoutés » once the track is on the right version, after one request")
    func lands() async throws {
        let bench = try Bench()
        bench.api.mediaSourcesHandler = { $0 < 4 ? [source("version")] : Self.landed }
        #expect(await bench.run() == .added)
        #expect(bench.api.downloadSubtitleCalls.map(\.itemId) == ["version"])
        #expect(bench.elapsed == SubtitleDownloadCenter.checkInterval * 2)
        #expect(bench.toast.current?.title == bench.loc.localized("subtitles.search.added"))
    }

    @Test("a success that brings nothing fails after the delay, without a second request")
    func neverLands() async throws {
        let bench = try Bench()
        // The other version gained a file: not the one asked for.
        bench.api.mediaSourcesHandler = {
            [source("version"), source("other", $0 == 1 ? [] : [subtitle("fra", path: "/m/other.fra.srt")])]
        }
        #expect(await bench.run() == .failed(
            subtitleId: "srt-1", message: bench.loc.localized("subtitles.search.failed.message")))
        #expect(bench.elapsed == SubtitleDownloadCenter.patience)
        #expect(bench.api.downloadSubtitleCalls.count == 1)
        #expect(bench.toast.current != nil)
    }

    @Test("a refusal is said at once; the open sheet says it itself")
    func refused() async throws {
        let bench = try Bench()
        bench.center.fileOnScreen = bench.target.id
        bench.api.mediaSourcesHandler = { _ in [source("version")] }
        bench.api.downloadSubtitleHandler = { throw JellyfinError.forbidden }
        #expect(await bench.run() == .failed(
            subtitleId: "srt-1", message: bench.loc.localized("subtitles.search.forbidden")))
        #expect(bench.elapsed == .zero)
        #expect(bench.toast.current == nil)
    }

    @Test("an id that cannot be sent ends on the ordinary failure")
    func unsendable() async throws {
        let bench = try Bench()
        bench.api.mediaSourcesHandler = { _ in [source("version")] }
        bench.api.downloadSubtitleHandler = { throw JellyfinError.malformedRecord }
        #expect(await bench.run() == .failed(
            subtitleId: "srt-1", message: bench.loc.localized("subtitles.search.failed.message")))
    }

    @Test("a request that timed out is not repeated: the track decides")
    func timedOut() async throws {
        let bench = try Bench()
        bench.api.mediaSourcesHandler = { $0 == 1 ? [source("version")] : Self.landed }
        bench.api.downloadSubtitleHandler = { throw URLError(.timedOut) }
        #expect(await bench.run() == .added)
        #expect(bench.api.downloadSubtitleCalls.count == 1)
    }

    @Test("a check that fails on the way is not the end of the wait")
    func readFails() async throws {
        let bench = try Bench()
        bench.api.mediaSourcesHandler = {
            if $0 == 2 { throw URLError(.networkConnectionLost) }
            return $0 == 1 ? [source("version")] : Self.landed
        }
        #expect(await bench.run() == .added)
    }

    @Test("another account ends the wait without a word")
    func accountChanged() async throws {
        let bench = try Bench()
        bench.api.mediaSourcesHandler = { _ in [source("version")] }
        bench.center.pause = { [unowned bench] _ in bench.isCurrent = false }
        #expect(await bench.run() == nil)
        #expect(bench.api.mediaSourcesReadCount == 2)
        #expect(bench.toast.current == nil)
    }
}

@Suite("Subtitle search — page refresh")
@MainActor
struct SubtitleSearchPageRefreshTests {
    @Test("a film's page takes the new track, and ignores another film's")
    func film() async {
        let api = MockAPIClient()
        api.getItemHandler = { _ in
            var fresh = item(.movie)
            fresh.mediaSources = [source("film", [subtitle("fra", path: "/m/film.fra.srt")])]
            return fresh
        }
        let appState = AppState.forTesting(api: api)
        let model = MediaDetailViewModel(itemId: "film", itemType: .movie)
        model.item = item(.movie)
        await model.refreshTracks(of: "other", using: appState)
        #expect(model.item?.mediaSources == nil)
        await model.refreshTracks(of: "film", using: appState)
        #expect(model.item?.mediaSources?.first?.mediaStreams?.count == 1)
    }
}
