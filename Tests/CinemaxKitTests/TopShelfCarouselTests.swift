#if os(tvOS)
import Foundation
import Testing
@testable import Cinemax

/// The Apple TV's full-screen shelf: which titles, in which order, and what
/// each one says.
@Suite("Top Shelf carousel")
struct TopShelfCarouselTests {
    private typealias Shelf = TopShelfCarousel

    private func item(_ json: String) throws -> Shelf.Item {
        try JSONDecoder().decode(Shelf.Item.self, from: Data(json.utf8))
    }

    /// A film with a backdrop, or an episode when `series` is given.
    private func work(_ id: String, series: String? = nil, artwork: Bool = true) throws -> Shelf.Item {
        let seriesPart = series.map { ",\"SeriesId\":\"\($0)\",\"SeriesName\":\"\($0)\",\"Type\":\"Episode\"" } ?? ""
        return try item("{\"Id\":\"\(id)\"\(seriesPart)\(artwork ? ",\"BackdropImageTags\":[\"t\"]" : "")}")
    }

    private func works(_ prefix: String, _ count: Int) throws -> [Shelf.Item] {
        try (0..<count).map { try work("\(prefix)\($0)") }
    }

    // MARK: Which titles

    @Test("In progress, then next up, then recently added")
    func order() throws {
        let entries = Shelf.merge(
            inProgress: try works("p", 1), nextUp: try works("n", 1), recentlyAdded: try works("r", 2)
        )
        #expect(entries.map(\.item.id) == ["p0", "n0", "r0", "r1"])
        #expect(entries.map(\.source) == [.inProgress, .nextUp, .recentlyAdded, .recentlyAdded])
    }

    @Test("An episode and its series count once, the first source winning")
    func oneEntryPerWork() throws {
        let entries = Shelf.merge(
            inProgress: [try work("e1", series: "s1"), try work("e2", series: "s1")],
            nextUp: [try work("e3", series: "s1"), try work("e4", series: "s2")],
            recentlyAdded: [try work("s1"), try work("s2"), try work("film")]
        )
        #expect(entries.map(\.item.id) == ["e1", "e4", "film"])
    }

    @Test("Eight at most; next up and the additions keep their places, or give them back")
    func places() throws {
        func ids(_ started: Int, _ following: Int, _ added: Int) throws -> [String] {
            Shelf.merge(
                inProgress: try works("p", started), nextUp: try works("n", following), recentlyAdded: try works("r", added)
            ).map(\.item.id)
        }
        #expect(try ids(8, 8, 8) == ["p0", "p1", "p2", "p3", "n0", "n1", "r0", "r1"])
        #expect(try ids(8, 0, 0).count == 8)
        #expect(try ids(8, 1, 0) == ["p0", "p1", "p2", "p3", "p4", "p5", "p6", "n0"])
        #expect(try ids(1, 8, 8) == ["p0", "n0", "n1", "n2", "n3", "n4", "r0", "r1"])
        #expect(try ids(0, 0, 9).count == 8)
    }

    @Test("A title with no artwork is only kept when it is in progress")
    func noArtwork() throws {
        let entries = Shelf.merge(
            inProgress: [try work("p", artwork: false)],
            nextUp: [try work("n", artwork: false)],
            recentlyAdded: [try work("r", artwork: false), try work("ok")]
        )
        #expect(entries.map(\.item.id) == ["p", "ok"])
    }

    @Test("A failed query costs only its own titles")
    func failures() throws {
        func ids(_ outcome: Shelf.Outcome) -> [String]? {
            if case .titles(let entries) = outcome { entries.map(\.item.id) } else { nil }
        }
        let film = [try work("film")]
        #expect(ids(Shelf.outcome(inProgress: nil, nextUp: film, recentlyAdded: nil, hidesSpoilers: false)) == ["film"])
        #expect(ids(Shelf.outcome(inProgress: film, nextUp: nil, recentlyAdded: nil, hidesSpoilers: false)) == ["film"])
        guard case .nothing = Shelf.outcome(inProgress: [], nextUp: nil, recentlyAdded: [], hidesSpoilers: false) else {
            Issue.record("an answered, empty shelf is the static image"); return
        }
        guard case .unreachable = Shelf.outcome(inProgress: nil, nextUp: nil, recentlyAdded: nil, hidesSpoilers: false) else {
            Issue.record("no answer at all is the diagnostic tile"); return
        }
    }

    // MARK: « Masquer les spoilers »

    @Test("Hidden spoilers: the series' backdrop or no picture, no synopsis, the same titles")
    func spoilers() throws {
        func episode(_ extra: String, played: Bool? = nil) throws -> Shelf.Item {
            let mark = played.map { ",\"Played\":\($0)" } ?? ""
            return try item("""
            {"Id":"e","Type":"Episode","Name":"Pilote","SeriesName":"Dexter","SeriesId":"s","ParentIndexNumber":1,"IndexNumber":2,
             "Overview":"Il meurt.","UserData":{"PlaybackPositionTicks":9\(mark)}\(extra)}
            """)
        }
        /// Next up: a title is only there because it has artwork.
        func shown(_ item: Shelf.Item, hidden: Bool = true) throws -> Shelf.Entry {
            let outcome = Shelf.outcome(inProgress: [], nextUp: [item], recentlyAdded: [], hidesSpoilers: hidden)
            guard case .titles(let entries) = outcome else { throw CocoaError(.featureUnsupported) }
            return try #require(entries.first)
        }
        let own = #","BackdropImageTags":["b"],"ImageTags":{"Primary":"p","Thumb":"t"}"#
        let series = #","ParentBackdropItemId":"s","ParentBackdropImageTags":["sb"]"#

        let entry = try shown(try episode(own + series))
        #expect(Shelf.artwork(for: entry.item) == .init(itemId: "s", type: "Backdrop"))
        #expect(Shelf.synopsis(entry.item) == nil)
        #expect(Shelf.summary(entry, .french, isOnPicture: false) == "Dexter\nÀ suivre · S1:E2 · Pilote")
        #expect(Shelf.summary(entry, .french, isOnPicture: true) == "Pilote")
        // Its own photo was all it had: still there, without a picture.
        #expect(Shelf.artwork(for: try shown(try episode(own)).item) == nil)
        #expect(Shelf.artwork(for: try shown(try episode(own + #","ParentThumbItemId":"s","SeriesPrimaryImageTag":"sp""#)).item) == nil)

        // Watched, or the setting off: as it was.
        for entry in [try shown(try episode(own + series, played: true)), try shown(try episode(own + series), hidden: false)] {
            #expect(Shelf.artwork(for: entry.item) == .init(itemId: "e", type: "Backdrop"))
            #expect(Shelf.synopsis(entry.item) == "Il meurt.")
        }
        // A film and a series are not concerned.
        for type in ["Movie", "Series"] {
            let title = try item("{\"Id\":\"f\",\"Type\":\"\(type)\",\"Overview\":\"Un cargo.\",\"BackdropImageTags\":[\"b\"]}")
            #expect(Shelf.synopsis(try shown(title).item) == "Un cargo.")
        }
    }

    @Test("Recently added alternates shows and new titles, and drops stray episodes")
    func recentlyAdded() throws {
        let shows = [
            try item(#"{"Id":"s1","Type":"Series"}"#), try item(#"{"Id":"e","Type":"Episode"}"#),
            try item(#"{"Id":"s2","Type":"Series"}"#)
        ]
        let titles = try works("t", 3)
        #expect(Shelf.recentlyAdded(shows: shows, titles: titles)?.map(\.id) == ["s1", "t0", "s2", "t1", "t2"])
        #expect(Shelf.recentlyAdded(shows: nil, titles: titles)?.count == 3)
        #expect(Shelf.recentlyAdded(shows: shows, titles: nil)?.count == 2)
        #expect(Shelf.recentlyAdded(shows: nil, titles: nil) == nil)
    }

    // MARK: Labels

    private func started(minutesLeft: Double) throws -> Shelf.Entry {
        let runtime = 7_200 * 10_000_000
        let position = runtime - Int(minutesLeft * 600_000_000)
        return Shelf.Entry(
            item: try item("{\"Id\":\"a\",\"RunTimeTicks\":\(runtime),\"UserData\":{\"PlaybackPositionTicks\":\(position)}}"),
            source: .inProgress
        )
    }

    @Test("The line above the title, in the three languages")
    func contextTitle() throws {
        #expect(Shelf.contextTitle(try started(minutesLeft: 9.9), .french) == "Reprendre · 9 min restantes")
        #expect(Shelf.contextTitle(try started(minutesLeft: 1), .french) == "Reprendre · 1 min restante")
        #expect(Shelf.contextTitle(try started(minutesLeft: 84), .french) == "Reprendre · 1 h 24 min restantes")
        #expect(Shelf.contextTitle(try started(minutesLeft: 0.5), .french) == "Reprendre")
        #expect(Shelf.contextTitle(try started(minutesLeft: 84), .english) == "Resume · 1h 24m remaining")
        #expect(Shelf.contextTitle(try started(minutesLeft: 9), .german) == "Fortsetzen · noch 9 Min.")
        #expect(Shelf.contextTitle(Shelf.Entry(item: try work("a"), source: .inProgress), .english) == "Resume")
        #expect(Shelf.contextTitle(Shelf.Entry(item: try work("a"), source: .nextUp), .french) == "À suivre")
        #expect(Shelf.contextTitle(Shelf.Entry(item: try work("a"), source: .recentlyAdded), .french) == "Ajouté récemment")
    }

    @Test("An episode goes by its series; a film by its own name")
    func titles() throws {
        #expect(Shelf.title(try item(#"{"Id":"e","Name":"Pilote","SeriesName":"Dexter"}"#)) == "Dexter")
        let film = try item(#"{"Id":"f","Name":"Alien","Genres":["","Horreur","SF"],"RunTimeTicks":70200000000}"#)
        #expect(Shelf.title(film) == "Alien")
        #expect(Shelf.genre(film) == "Horreur")
        #expect(Shelf.duration(film) == 7_020)
    }

    @Test("The buttons at once, unless a page does not say its own title")
    func style() {
        #expect(Shelf.style(pages: 8, entries: 8) == .buttonsAtOnce)
        #expect(Shelf.style(pages: 7, entries: 8) == .detailsOnPress)
    }

    /// tvOS draws neither the title nor the line above it: the summary has both.
    @Test("The summary says the title, why it is here, which episode, then the synopsis")
    func summary() throws {
        func summary(_ json: String, _ source: Shelf.Source, _ language: Shelf.Language = .french,
                     isOnPicture: Bool = false) throws -> String? {
            Shelf.summary(Shelf.Entry(item: try item(json), source: source), language, isOnPicture: isOnPicture)
        }
        #expect(try summary("""
        {"Id":"e","Name":"Deux hommes morts","SeriesName":"Dexter","ParentIndexNumber":1,"IndexNumber":2,"Overview":" Un soir.\\n\\nPuis rien. "}
        """, .nextUp) == "Dexter\nÀ suivre · S1:E2 · Deux hommes morts\nUn soir. Puis rien.")
        #expect(try summary(#"{"Id":"e","Name":"Pilote","SeriesName":"Dexter","IndexNumber":2,"Overview":""}"#, .nextUp, .german)
            == "Dexter\nAls Nächstes · Pilote")
        #expect(try summary(#"{"Id":"f","Name":"Alien","Overview":"Un cargo."}"#, .recentlyAdded)
            == "Alien\nAjouté récemment\nUn cargo.")
        #expect(try summary(#"{"Id":"f"}"#, .inProgress, .english) == "Resume")
        // Written on the picture: only what the picture does not say.
        #expect(try summary(
            #"{"Id":"e","Name":"Pilote","SeriesName":"Dexter","ParentIndexNumber":1,"IndexNumber":2,"Overview":"Un soir."}"#,
            .nextUp, isOnPicture: true
        ) == "Pilote\nUn soir.")
        #expect(try summary(#"{"Id":"f","Name":"Alien","Overview":"Un cargo."}"#, .recentlyAdded, isOnPicture: true) == "Un cargo.")
        #expect(try summary(#"{"Id":"f","Name":"Alien"}"#, .recentlyAdded, isOnPicture: true) == nil)
        #expect(Shelf.summary(try started(minutesLeft: 9), .french, isOnPicture: false) == "Reprendre · 9 min restantes")
    }

    @Test("The date is the release day, unless the production year says otherwise")
    func creationDate() throws {
        func day(_ json: String) throws -> String? {
            Shelf.creationDate(try item(json)).map { $0.ISO8601Format() }
        }
        #expect(try day(#"{"Id":"a","ProductionYear":1979,"PremiereDate":"1979-05-25T00:00:00.0000000Z"}"#) == "1979-05-25T12:00:00Z")
        #expect(try day(#"{"Id":"a","ProductionYear":1980,"PremiereDate":"1979-05-25T00:00:00.0000000Z"}"#) == "1980-01-01T12:00:00Z")
        #expect(try day(#"{"Id":"a","ProductionYear":1980}"#) == "1980-01-01T12:00:00Z")
        #expect(try day(#"{"Id":"a","PremiereDate":"2006-10-08T00:00:00.0000000Z"}"#) == "2006-10-08T12:00:00Z")
        #expect(try day(#"{"Id":"a","PremiereDate":"soon"}"#) == nil)
        #expect(try day(#"{"Id":"a"}"#) == nil)
    }

    // MARK: Picture and sound

    private func source(_ video: String, _ audio: String = "", defaultAudio: Int = 1) -> String {
        "{\"DefaultAudioStreamIndex\":\(defaultAudio),\"MediaStreams\":[{\"Type\":\"Video\",\"Index\":0,\(video)}\(audio)]}"
    }

    private func quality(_ sources: String...) throws -> Shelf.Quality {
        Shelf.quality(try item("{\"Id\":\"a\",\"MediaSources\":[\(sources.joined(separator: ","))]}"))
    }

    @Test("Only what the server says is claimed")
    func quality() throws {
        #expect(Shelf.quality(try item(#"{"Id":"a"}"#)) == Shelf.Quality())
        #expect(try quality(source(#""Width":320,"Height":180,"VideoRange":"SDR""#)) == Shelf.Quality())
        #expect(try quality(source(#""Width":1280,"Height":536"#)) == Shelf.Quality(resolution: .highDefinition))
        #expect(try quality(source(#""Width":3840,"Height":1600,"VideoRange":"HDR","VideoRangeType":"HDR10""#))
            == Shelf.Quality(resolution: .ultraHD, range: .hdr))
        #expect(try quality(source(#""Width":3840,"VideoRangeType":"DOVIWithHDR10""#))
            == Shelf.Quality(resolution: .ultraHD, range: .dolbyVision))
        #expect(try quality(source(#""Width":1920,"VideoRangeType":"HLG""#)).range == .hdr)
    }

    @Test("Atmos counts on the track that plays, not on another one")
    func atmos() throws {
        let tracks = #",{"Type":"Audio","Index":1,"Profile":"LC"},{"Type":"Audio","Index":2,"Profile":"Dolby TrueHD + Dolby Atmos"}"#
        #expect(try quality(source(#""Width":1920"#, tracks, defaultAudio: 2)).atmos)
        #expect(try !quality(source(#""Width":1920"#, tracks, defaultAudio: 1)).atmos)
        #expect(try quality(source(#""Width":1920"#, #",{"Type":"Audio","Index":4,"DisplayTitle":"Français - Dolby Digital+ Atmos"}"#)).atmos)
    }

    @Test("Several versions: the marks are the best one's, never a mix")
    func versions() throws {
        let hd = source(#""Width":1920"#, #",{"Type":"Audio","Index":1,"Profile":"Dolby Atmos"}"#)
        let uhd = source(#""Width":3840,"VideoRangeType":"HDR10""#)
        #expect(try quality(hd, uhd) == Shelf.Quality(resolution: .ultraHD, range: .hdr, atmos: false))
    }

    // MARK: Artwork

    @Test("Own backdrop, series backdrop, thumb, then primary")
    func artwork() throws {
        func artwork(_ json: String) throws -> Shelf.Artwork? { Shelf.artwork(for: try item(json)) }
        #expect(try artwork(#"{"Id":"a","BackdropImageTags":["x"],"ImageTags":{"Thumb":"t"}}"#) == .init(itemId: "a", type: "Backdrop"))
        #expect(try artwork(#"{"Id":"a","BackdropImageTags":[],"ParentBackdropItemId":"s","ParentBackdropImageTags":["x"],"ImageTags":{"Primary":"p"}}"#)
            == .init(itemId: "s", type: "Backdrop"))
        #expect(try artwork(#"{"Id":"a","ParentBackdropItemId":"s","ParentBackdropImageTags":[],"ImageTags":{"Thumb":"t","Primary":"p"}}"#)
            == .init(itemId: "a", type: "Thumb"))
        #expect(try artwork(#"{"Id":"a","ParentThumbItemId":"s","ImageTags":{"Primary":"p"}}"#) == .init(itemId: "s", type: "Thumb"))
        #expect(try artwork(#"{"Id":"a","SeriesId":"s","SeriesPrimaryImageTag":"q","ImageTags":{"Primary":"p"}}"#) == .init(itemId: "a", type: "Primary"))
        #expect(try artwork(#"{"Id":"a","SeriesId":"s","SeriesPrimaryImageTag":"q"}"#) == .init(itemId: "s", type: "Primary"))
        #expect(try artwork(#"{"Id":"a","ImageTags":{}}"#) == nil)
    }

    // MARK: Language and time

    @Test("The device's first shipped language, English otherwise")
    func language() {
        #expect(Shelf.Language(preferred: ["es-ES", "de-DE", "fr"]) == .german)
        #expect(Shelf.Language(preferred: ["fr-CA"]) == .french)
        #expect(Shelf.Language(preferred: ["ja"]) == .english)
    }

    @Test("A query past its deadline is given up on; one in time is kept")
    func deadline() async {
        let late = await Shelf.within(.milliseconds(10)) { () async -> Int? in
            // Suspended until the deadline cancels it.
            for await _ in AsyncStream<Int>(unfolding: { try? await Task.sleep(for: .seconds(60)); return nil }) {}
            return Task.isCancelled ? nil : 1
        }
        #expect(late == nil)
        #expect(await Shelf.within(.seconds(60)) { 2 } == 2)
    }

    @Test("A correction past the shared deadline leaves the list as the server gave it")
    func lateRefinementKeepsTheAnswer() async {
        let late = await Shelf.refined(budget: .milliseconds(50), refinement: .seconds(60)) { 1 } refine: { _ in
            // Suspended until the deadline cancels it.
            for await _ in AsyncStream<Int>(unfolding: { try? await Task.sleep(for: .seconds(60)); return nil }) {}
            return Task.isCancelled ? nil : 2
        }
        #expect(late == 1)
        #expect(await Shelf.refined(budget: .seconds(60), refinement: .seconds(60)) { 1 } refine: { $0 + 1 } == 2)
        #expect(await Shelf.refined(budget: .seconds(60), refinement: .seconds(60)) { nil as Int? } refine: { $0 + 1 } == nil)
    }
}
#endif
