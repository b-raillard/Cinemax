import Testing
import Foundation
@testable import Cinemax

/// `LogScrubber.scrubbed` (formerly `VLCEngineLog.scrubbed`) is the guard
/// between libVLC's own log messages and OSLog, and between OSLog and the
/// diagnostics export. libVLC logs the URLs it opens and ours carry the account
/// token as an `ApiKey` query item, so any message reaching the system log must
/// have that value stripped — the `redactedURL` rule, applied to text we don't
/// author. The export-specific markers are locked in `DiagnosticsTests`.
@Suite("LogScrubber.scrubbed")
struct VLCEngineLogTests {

    @Test("message without a token is returned untouched")
    func passthrough() {
        let message = "main input error: Your input can't be opened"
        #expect(LogScrubber.scrubbed(message) == message)
    }

    @Test("token value is replaced, and the query items after it survive")
    func stripsTokenKeepingTrailingQuery() {
        let scrubbed = LogScrubber.scrubbed(
            "http debug: opening https://h/Videos/1/stream?api_key=abc123&static=true"
        )
        #expect(scrubbed == "http debug: opening https://h/Videos/1/stream?api_key=***&static=true")
        #expect(!scrubbed.contains("abc123"))
    }

    @Test("JSON request bodies lose their secret, password and Pw values")
    func stripsRequestBodySecrets() {
        #expect(LogScrubber.scrubbed(#"body {"Secret":"abc123"}"#) == #"body {"Secret":"***"}"#)
        #expect(LogScrubber.scrubbed(#"body {"Username":"bob","Pw":"hunter2"}"#) == #"body {"Username":"bob","Pw":"***"}"#)
        #expect(LogScrubber.scrubbed(#"{"CurrentPassword": "old one","NewPw":"new one"}"#)
            == #"{"CurrentPassword": "***","NewPw":"***"}"#)
    }

    @Test("token at end of message is stripped")
    func stripsTokenAtEnd() {
        let scrubbed = LogScrubber.scrubbed("access error: https://h/s?api_key=deadbeef")
        #expect(scrubbed == "access error: https://h/s?api_key=***")
    }

    @Test("token followed by a space or quote ends at the delimiter")
    func stopsAtDelimiters() {
        #expect(
            LogScrubber.scrubbed("url 'https://h/s?api_key=tok' failed")
                == "url 'https://h/s?api_key=***' failed"
        )
        #expect(
            LogScrubber.scrubbed("api_key=tok some trailing words")
                == "api_key=*** some trailing words"
        )
    }

    @Test("every occurrence is scrubbed, not just the first")
    func stripsEveryOccurrence() {
        let scrubbed = LogScrubber.scrubbed(
            "retry https://h/a?api_key=one&x=1 after https://h/b?api_key=two"
        )
        #expect(scrubbed == "retry https://h/a?api_key=***&x=1 after https://h/b?api_key=***")
        #expect(!scrubbed.contains("one"))
        #expect(!scrubbed.contains("two"))
    }

    @Test("an empty token value stays scrubbed rather than dropping the marker")
    func handlesEmptyValue() {
        #expect(LogScrubber.scrubbed("s?api_key=&x=1") == "s?api_key=***&x=1")
    }

    // `ApiKey` is the query name Jellyfin keeps once legacy authorization is
    // off (12.0 default). It is what `authedURL` now appends AND what the
    // server itself writes into every `TranscodingUrl` (`StreamInfo.cs`:
    // `&ApiKey=`), so a scrubber that only knew `api_key=` let the token of
    // every forced-transcode HLS open through to the system log.

    // Audit 2026-09-22 (S11) : ni la forme JSON ni la forme encodée n'étaient
    // reconnues — un corps d'authentification journalisé ou une URL imbriquée
    // gardaient le jeton en clair.

    @Test("a JSON token field is scrubbed, quotes kept")
    func stripsJSONTokenField() {
        let scrubbed = LogScrubber.scrubbed(#"{"User":{"Name":"bob"},"AccessToken":"abc123","ServerId":"s"}"#)
        #expect(scrubbed == #"{"User":{"Name":"bob"},"AccessToken":"***","ServerId":"s"}"#)
        #expect(LogScrubber.scrubbed(#""ApiKey": "k9""#) == #""ApiKey": "***""#)
    }

    @Test("a percent-encoded ApiKey inside another URL is scrubbed up to the next escape")
    func stripsPercentEncodedApiKey() {
        let scrubbed = LogScrubber.scrubbed("redirect=https%3A%2F%2Fh%2Fs%3FApiKey%3Dabc123%26x%3D1 done")
        #expect(scrubbed == "redirect=https%3A%2F%2Fh%2Fs%3FApiKey%3D***%26x%3D1 done")
        #expect(!scrubbed.contains("abc123"))
    }

    @Test("the ApiKey spelling is scrubbed too")
    func stripsApiKeySpelling() {
        let scrubbed = LogScrubber.scrubbed(
            "http debug: opening https://h/Videos/1/stream?ApiKey=abc123&static=true"
        )
        #expect(scrubbed == "http debug: opening https://h/Videos/1/stream?ApiKey=***&static=true")
        #expect(!scrubbed.contains("abc123"))
    }

    @Test("the server-emitted transcode URL, which carries ApiKey mid-query, is scrubbed")
    func stripsServerTranscodeURL() {
        let scrubbed = LogScrubber.scrubbed(
            "opening https://h/videos/1/master.m3u8?DeviceId=d&MediaSourceId=m&ApiKey=tok&PlaySessionId=p"
        )
        #expect(scrubbed == "opening https://h/videos/1/master.m3u8?DeviceId=d&MediaSourceId=m&ApiKey=***&PlaySessionId=p")
    }

    @Test("both spellings in one message are scrubbed, whatever their order")
    func stripsMixedSpellings() {
        let scrubbed = LogScrubber.scrubbed("a?ApiKey=one&api_key=two b?api_key=three&ApiKey=four")
        #expect(scrubbed == "a?ApiKey=***&api_key=*** b?api_key=***&ApiKey=***")
    }

    @Test("marker match is case-insensitive, and the message's own spelling is kept")
    func caseInsensitiveMarker() {
        #expect(LogScrubber.scrubbed("s?APIKEY=tok&x=1") == "s?APIKEY=***&x=1")
        #expect(LogScrubber.scrubbed("s?Api_Key=tok") == "s?Api_Key=***")
    }
}

/// `parseModuleSelection` is what turns libVLC's debug stream into the stats
/// HUD's `Modules` line — the on-device answer to "is this decode hardware or
/// software". It must accept exactly the core's selection lines and nothing
/// else: a false positive would paint a bogus decode chain over a real one.
@Suite("VLCEngineLog.parseModuleSelection")
struct VLCEngineModuleParsingTests {

    @Test("video decoder selection is parsed")
    func videoDecoder() {
        let parsed = VLCEngineLog.parseModuleSelection("using video decoder module \"videotoolbox\"")
        #expect(parsed?.capability == "video decoder")
        #expect(parsed?.module == "videotoolbox")
    }

    @Test("vout display selection is parsed")
    func voutDisplay() {
        let parsed = VLCEngineLog.parseModuleSelection("using vout display module \"vout_ios\"")
        #expect(parsed?.capability == "vout display")
        #expect(parsed?.module == "vout_ios")
    }

    @Test("demux selection is parsed")
    func demux() {
        let parsed = VLCEngineLog.parseModuleSelection("using demux module \"mkv\"")
        #expect(parsed?.capability == "demux")
        #expect(parsed?.module == "mkv")
    }

    @Test("a failed match surfaces as ∅")
    func noModulesMatched() {
        let parsed = VLCEngineLog.parseModuleSelection("no vout display modules matched")
        #expect(parsed?.capability == "vout display")
        #expect(parsed?.module == "∅")
    }

    @Test("untracked capabilities are dropped even in selection shape")
    func untrackedCapability() {
        #expect(VLCEngineLog.parseModuleSelection("using audio filter module \"scaletempo\"") == nil)
        #expect(VLCEngineLog.parseModuleSelection("using vout window module \"uiview\"") == nil)
    }

    @Test("non-selection debug lines are rejected")
    func rejectsOtherLines() {
        #expect(VLCEngineLog.parseModuleSelection("using 4 threads for decoding") == nil)
        #expect(VLCEngineLog.parseModuleSelection("main debug: creating audio output") == nil)
        #expect(VLCEngineLog.parseModuleSelection("no access modules matched with name \"foo\"") == nil)
        #expect(VLCEngineLog.parseModuleSelection("") == nil)
    }

    @Test("audio and subtitle decoders stay tracked — they complete the chain")
    func audioAndSpuDecoders() {
        #expect(VLCEngineLog.parseModuleSelection("using audio decoder module \"avcodec\"")?.module == "avcodec")
        #expect(VLCEngineLog.parseModuleSelection("using spu decoder module \"subsdec\"")?.capability == "spu decoder")
    }
}

/// La fin d'entrée annoncée par libVLC — le seul signal exact que le flux n'a
/// plus rien à lire (voir `FeedStallPolicy`). Mesuré au simulateur le
/// 2026-10-05 : la libVLC statique signe tout du module `"libvlc"`, d'où une
/// reconnaissance sur le texte exact seul.
@Suite("VLCEngineLog — fin de flux")
struct VLCEngineLogEndOfStreamTests {

    @Test("la fin de flux du filtre prefetch est reconnue")
    func prefetchEndOfStream() {
        #expect(VLCEngineLog.isInputEndOfStream(message: "end of stream"))
    }

    @Test("un texte voisin ne compte pas")
    func otherMessagesIgnored() {
        #expect(!VLCEngineLog.isInputEndOfStream(message: "end of stream reached"))
        #expect(!VLCEngineLog.isInputEndOfStream(message: "unexpected end of stream"))
        #expect(!VLCEngineLog.isInputEndOfStream(message: "using 16777216 bytes buffer"))
    }
}

/// Les lignes du démuxeur Matroska qui disent « conteneur abîmé ici » — telles
/// que libVLC les a écrites sur l'Apple TV (Wakfu, 2026-11-30) et au banc
/// (« Abime »). Lues par `DamagedFilePolicy` via `ContainerDamageLog`.
@Suite("VLCEngineLog — conteneur endommagé")
struct VLCEngineLogContainerDamageTests {

    @Test("les trois lignes mesurées sont reconnues")
    func measuredLines() {
        #expect(VLCEngineLog.containerDamageMarker("Dummy Element at unexpected position... corrupted file?") == "unexpected-element")
        #expect(VLCEngineLog.containerDamageMarker(
            "Dummy element too large or misplaced at 115087197... skipping to next upper element"
        ) == "misplaced-element")
        #expect(VLCEngineLog.containerDamageMarker("This element is outside its known parent... upping level") == "outside-parent")
    }

    @Test("un élément inconnu seul, la fin de flux ou un défaut réseau ne comptent pas")
    func otherLinesIgnored() {
        #expect(VLCEngineLog.containerDamageMarker("Dummy element found 255072659... skipping it") == nil)
        #expect(VLCEngineLog.containerDamageMarker("end of stream") == nil)
        #expect(VLCEngineLog.containerDamageMarker("cannot get block EOF?") == nil)
        #expect(VLCEngineLog.containerDamageMarker("peer stream 9 error: Cancellation (0x8)") == nil)
    }

    @Test("seuls les marqueurs vus depuis le début de la tentative sont rendus")
    func seenSinceAttemptStart() {
        let log = ContainerDamageLog()
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(log.seen(since: start) == nil)
        log.record("outside-parent", at: start.addingTimeInterval(-5)) // an earlier attempt
        #expect(log.seen(since: start) == nil)
        log.record("misplaced-element", at: start.addingTimeInterval(2))
        log.record("outside-parent", at: start.addingTimeInterval(3))
        #expect(log.seen(since: start) == .init(
            markers: ["misplaced-element", "outside-parent"], lastAt: start.addingTimeInterval(3)
        ))
    }
}
