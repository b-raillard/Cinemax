import Testing
import JellyfinAPI
import SwiftUI
import UIKit
@testable import Cinemax

/// The VLC player's HUD is UIKit and needs a live engine to build, so its
/// VoiceOver strings live in `PlayerHUDAccessibility`, constructed from a
/// `localize` closure. These tests build it from the real fr / en bundles —
/// the `Localizable.strings` the app ships — without touching the app-wide
/// language a parallel test might read.
@MainActor
@Suite("PlayerAccessibility")
struct PlayerAccessibilityTests {

    private static func hud(_ language: String) -> PlayerHUDAccessibility {
        let bundle = Bundle.localizedBundle(for: language)
        return PlayerHUDAccessibility { bundle.localizedString(forKey: $0, value: nil, table: nil) }
    }

    private static func string(_ key: String, _ language: String) -> String {
        Bundle.localizedBundle(for: language).localizedString(forKey: key, value: nil, table: nil)
    }

    @Test("every HUD label is non-empty and resolved", arguments: AppLanguage.supported)
    func labelsAreLocalized(language: String) {
        for label in Self.hud(language).controlLabels {
            #expect(!label.trimmingCharacters(in: .whitespaces).isEmpty)
            // An unresolved key comes back verbatim — that is the defect class.
            #expect(!label.hasPrefix("player."), "unresolved key: \(label)")
            #expect(!label.hasPrefix("action."), "unresolved key: \(label)")
        }
    }

    @Test("±10 s buttons name the interval, never the skip-segment control")
    func skipLabelsCarryTheInterval() {
        let interval = String(PlayerSkipConfig.intervalSeconds)
        for language in AppLanguage.supported {
            let hud = Self.hud(language)
            #expect(hud.skipBack.contains(interval))
            #expect(hud.skipForward.contains(interval))
            #expect(hud.skipBack != Self.string("player.skipIntro", language))
            #expect(hud.skipForward != Self.string("player.skipCredits", language))
        }
    }

    @Test("opposite controls never share a label")
    func oppositesAreDistinct() {
        for language in AppLanguage.supported {
            let hud = Self.hud(language)
            #expect(hud.play != hud.pause)
            #expect(hud.skipBack != hud.skipForward)
            #expect(hud.previousEpisode != hud.nextEpisode)
            #expect(hud.previousChannel != hud.nextChannel)
            #expect(hud.previousChannel != hud.previousEpisode)
        }
    }

    @Test("a live channel's controls read as channels and the badge in words")
    func liveLabels() {
        let fr = Self.hud("fr")
        #expect(fr.previousChannel == "Chaîne précédente")
        #expect(fr.nextChannel == "Chaîne suivante")
        #expect(fr.liveBadge == "En direct")
        #expect(fr.programme(start: "20:30", end: "22:05") == "Programme, de 20:30 à 22:05")
        #expect(Self.hud("en").programme(start: "8:30 PM", end: "10:05 PM") == "Programme, from 8:30 PM to 10:05 PM")
    }

    @Test("French and English really differ")
    func languagesDiffer() {
        let fr = Self.hud("fr"), en = Self.hud("en")
        #expect(fr.skipBack != en.skipBack)
        #expect(fr.play != en.play)
        #expect(fr.loading != en.loading)
    }

    @Test("scrub value reads elapsed of total, elapsed alone while the runtime is unknown")
    func position() {
        #expect(Self.hud("en").position(elapsed: "4 minutes", total: "1 hour") == "4 minutes of 1 hour")
        #expect(Self.hud("fr").position(elapsed: "4 minutes", total: "1 heure") == "4 minutes sur 1 heure")
        #expect(Self.hud("en").position(elapsed: "4 minutes", total: nil) == "4 minutes")
    }

    @Test("spoken time is words in the app's language, never a clock string")
    func spokenTime() {
        let fr = PlayerTimeFormat.makeSpokenFormatter(languageCode: "fr")
        let en = PlayerTimeFormat.makeSpokenFormatter(languageCode: "en")
        let oneHourTwoMinutesThree: Int32 = 3_723_000
        #expect(PlayerTimeFormat.spoken(oneHourTwoMinutesThree, using: fr).contains("heure"))
        #expect(PlayerTimeFormat.spoken(oneHourTwoMinutesThree, using: en).contains("hour"))
        #expect(!PlayerTimeFormat.spoken(oneHourTwoMinutesThree, using: en).contains(":"))
        #expect(!PlayerTimeFormat.spoken(0, using: en).isEmpty)
    }

    @Test("the chapter under the playhead")
    func chapterUnderPlayhead() {
        #expect(PlayerChapterSelection.currentIndex(startTicks: [], positionTicks: 5) == nil)
        let starts = [50, 100, 200]
        #expect(PlayerChapterSelection.currentIndex(startTicks: starts, positionTicks: 10) == 0)
        #expect(PlayerChapterSelection.currentIndex(startTicks: starts, positionTicks: 99) == 0)
        #expect(PlayerChapterSelection.currentIndex(startTicks: starts, positionTicks: 100) == 1)
        #expect(PlayerChapterSelection.currentIndex(startTicks: starts, positionTicks: 10_000) == 2)
    }

    #if os(iOS)
    @Test("VoiceOver adjust on the scrub slider asks for a skip and leaves the value alone")
    func scrubSliderAdjust() {
        // There is deliberately NO paired control on a stock `UISlider`, and
        // that absence is measured rather than lazy: `accessibilityIncrement()`
        // on a DETACHED slider does not move its value (2026-09-12 — the
        // assertion `plain.value != 0.5` failed), because UIKit implements
        // adjustment on the accessibility element, which a view outside a
        // window never realises. So "what a stock slider does with the adjust
        // gesture" is not observable from a unit test; what IS observable is
        // that this subclass hands the gesture over and leaves its own value
        // alone, which is the property the presenter depends on.
        let slider = PlayerScrubSlider()
        slider.value = 0.5
        var steps: [Int] = []
        slider.onAccessibilityStep = { steps.append($0) }
        slider.accessibilityIncrement()
        slider.accessibilityDecrement()
        #expect(steps == [1, -1])
        #expect(slider.value == 0.5)
    }
    #endif
}

// MARK: - Accent label contrast (audit 2026-09-22, U4)

/// A white label on the accent fill fell under 3:1 on yellow and cyan — the
/// floor WCAG sets even for large text — on « Lecture » and « Connexion ».
@Suite("Accent label contrast")
struct AccentLabelContrastTests {
    /// The picker's selection check sits on the SWATCH fill (`accentLight` /
    /// `accentDark`). White was ~1.6:1 on the dark-mode yellow and cyan swatches;
    /// every check must now clear the 3:1 floor for graphical objects.
    @Test("Every swatch check clears 3:1, yellow and cyan go dark")
    func swatchChecksReadOnTheirFill() {
        func ratio(label: UInt, fill: UInt) -> Double {
            AccentLabelContrast.contrast(AccentLabelContrast.luminance(hex: label), AccentLabelContrast.luminance(hex: fill))
        }
        for option in AccentOption.allCases where option != .rainbow {
            for fill in [option.palette.accentLight, option.palette.accentDark] {
                let label: UInt = AccentLabelContrast.prefersDarkLabel(hex: fill) ? AccentLabelContrast.darkLabel : 0xFFFFFF
                #expect(ratio(label: label, fill: fill) >= 3.0, "\(option) on \(String(fill, radix: 16))")
            }
        }
        for option in [AccentOption.yellow, .cyan] {
            #expect(AccentLabelContrast.prefersDarkLabel(hex: option.palette.accentDark), "\(option)")
            #expect(ratio(label: 0xFFFFFF, fill: option.palette.accentDark) < 2.0, "\(option): white really was unreadable")
        }
    }


    @Test("yellow, cyan and orange fills take a dark label, and it reads")
    func paleFillsGoDark() {
        for option in [AccentOption.yellow, .cyan, .orange] {
            let fill = option.palette.containerLight
            #expect(AccentLabelContrast.prefersDarkLabel(hex: fill), "\(option)")
            let ratio = AccentLabelContrast.contrast(
                AccentLabelContrast.luminance(hex: AccentLabelContrast.darkLabel),
                AccentLabelContrast.luminance(hex: fill)
            )
            #expect(ratio >= 4.5, "\(option): \(ratio)")
        }
    }

    @Test("the saturated fills keep the design's white label, at 3:1 or better")
    func saturatedFillsStayWhite() {
        for option in [AccentOption.red, .green, .blue, .indigo, .purple, .pink] {
            for fill in [option.palette.containerLight, option.palette.containerDark] {
                #expect(!AccentLabelContrast.prefersDarkLabel(hex: fill), "\(option)")
                let ratio = AccentLabelContrast.contrast(1.0, AccentLabelContrast.luminance(hex: fill))
                #expect(ratio >= 3.0, "\(option): \(ratio)")
            }
        }
    }

    @Test("every visible accent has a localized name, in both languages")
    func everyAccentIsNamed() {
        for language in AppLanguage.supported {
            let bundle = Bundle.localizedBundle(for: language)
            for option in AccentOption.allCases {
                let name = bundle.localizedString(forKey: option.nameKey, value: nil, table: nil)
                #expect(name != option.nameKey, "\(language): \(option.nameKey)")
            }
        }
    }
}

// MARK: - Small text contrast in light mode (audit 2026-11-13, UX-01 / 02 / 03)

/// Small text needs 4.5:1. Each test reads the REAL tokens — `CinemaColor`
/// resolved through a trait collection, `AccentOption.palette` — so a later
/// edit of a value is what fails, not a copy kept here.
@MainActor
@Suite("Small text contrast")
struct SmallTextContrastTests {
    private func hex(_ color: Color, dark: Bool) -> UInt {
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let resolved = UIColor(color).resolvedColor(with: traits)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func byte(_ v: CGFloat) -> UInt { UInt((min(max(v, 0), 1) * 255).rounded()) }
        return byte(red) << 16 | byte(green) << 8 | byte(blue)
    }

    /// `top` at `opacity` composited over an opaque `bottom`.
    private func over(_ top: UInt, opacity: Double, on bottom: UInt) -> UInt {
        [16, 8, 0].reduce(0) { result, shift in
            let t = Double((top >> UInt(shift)) & 0xFF), b = Double((bottom >> UInt(shift)) & 0xFF)
            return result | UInt((t * opacity + b * (1 - opacity)).rounded()) << UInt(shift)
        }
    }

    private func ratio(_ a: UInt, _ b: UInt) -> Double {
        AccentLabelContrast.contrast(AccentLabelContrast.luminance(hex: a), AccentLabelContrast.luminance(hex: b))
    }

    private func name(_ hex: UInt) -> String { String(hex, radix: 16) }

    @Test("the token read resolves the real palette in both modes")
    func tokensResolve() {
        #expect(hex(CinemaColor.surface, dark: false) == 0xF7F7F8)
        #expect(hex(CinemaColor.surface, dark: true) == 0x0E0E0E)
        #expect(hex(CinemaColor.surfaceContainerHigh, dark: false) == 0xE2E2E5)
    }

    /// UX-03: orange (3.23:1) and cyan (3.08:1) — and, at the same bar, green
    /// (4.10:1) and blue (4.46:1) — fell short as small labels on
    /// `surfaceContainerHigh`, the darkest surface such a label sits on.
    @Test("every accent reads as small text on surface and surfaceContainerHigh, both modes")
    func accentsReadAsSmallText() {
        for dark in [false, true] {
            let surfaces = [hex(CinemaColor.surface, dark: dark), hex(CinemaColor.surfaceContainerHigh, dark: dark)]
            for option in AccentOption.cyclingCases {
                let accent = dark ? option.palette.accentDark : option.palette.accentLight
                for surface in surfaces {
                    #expect(ratio(accent, surface) >= 4.5, "\(option) \(dark ? "dark" : "light"): \(ratio(accent, surface)) on \(name(surface))")
                }
            }
        }
    }

    /// UX-02: `success` is TEXT too (« Arrivée dans ta bibliothèque », « Cet
    /// appareil », the server badge) — 2.72:1 on `surfaceContainerHigh` in
    /// light mode. The badge is the worst case: its label sits on its own 12 %
    /// tint (`serverStatusBadge`) over that surface.
    @Test("success reads as small text, its badge's own tint included")
    func successReadsAsText() {
        for dark in [false, true] {
            let success = hex(CinemaColor.success, dark: dark)
            for surface in [CinemaColor.surface, CinemaColor.surfaceContainer, CinemaColor.surfaceContainerHigh] {
                let ground = hex(surface, dark: dark)
                #expect(ratio(success, ground) >= 4.5, "\(dark ? "dark" : "light") on \(name(ground)): \(ratio(success, ground))")
                let tint = over(success, opacity: 0.12, on: ground)
                #expect(ratio(success, tint) >= 4.5, "\(dark ? "dark" : "light") badge on \(name(ground)): \(ratio(success, tint))")
            }
        }
    }

    /// UX-01: over a poster the missing-title card is the poster under a
    /// `surfaceContainerLowest` veil; « Demander » in the accent and « 2021 ·
    /// Film » in `onSurfaceVariant` read 1.5–3.7:1 on a black poster in light
    /// mode (#9E9E9E). The badge now sits on its own pill and the title lines
    /// take `onSurface`. Black and white posters are the two extremes.
    @Test("the missing-title card's text reads over a black and a white poster")
    func missingTitleCardReadsOverPosters() {
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let lowest = hex(CinemaColor.surfaceContainerLowest, dark: dark)
            for poster: UInt in [0x000000, 0xFFFFFF] {
                let veil = over(lowest, opacity: MissingTitleCard.posterVeilOpacity, on: poster)
                let pill = over(lowest, opacity: MissingTitleCard.badgePillOpacity, on: veil)
                let onSurface = hex(CinemaColor.onSurface, dark: dark)
                #expect(ratio(onSurface, veil) >= 4.5, "\(mode) title/year on \(name(poster)): \(ratio(onSurface, veil))")
                let variant = hex(CinemaColor.onSurfaceVariant, dark: dark)
                #expect(ratio(variant, pill) >= 4.5, "\(mode) badge on \(name(poster)): \(ratio(variant, pill))")
                for option in AccentOption.cyclingCases {
                    let accent = dark ? option.palette.accentDark : option.palette.accentLight
                    #expect(ratio(accent, pill) >= 4.5, "\(mode) \(option) « Demander » on \(name(poster)): \(ratio(accent, pill))")
                }
            }
        }
    }

    /// The TV tab's « EN DIRECT » (accent, 13 pt bold) sits on its own pill
    /// straight on the hero image — no veil, and no shade in iOS light mode.
    /// A black and a white image are the two extremes.
    @Test("the TV hero's « EN DIRECT » reads over a black and a white image")
    func liveBadgeReadsOverAnyHero() {
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let lowest = hex(CinemaColor.surfaceContainerLowest, dark: dark)
            for image: UInt in [0x000000, 0xFFFFFF] {
                let pill = over(lowest, opacity: LiveTvHeroSection.badgePillOpacity, on: image)
                for option in AccentOption.cyclingCases {
                    let accent = dark ? option.palette.accentDark : option.palette.accentLight
                    #expect(ratio(accent, pill) >= 4.5, "\(mode) \(option) « EN DIRECT » on \(name(image)): \(ratio(accent, pill))")
                }
            }
        }
    }
}

// MARK: - Toasts under VoiceOver (audit 2026-09-22, U3)

@Suite("Toast announcements")
struct ToastAnnouncementTests {

    @Test("the announcement is the title, then the message when there is one")
    func announcementText() {
        let bare = Toast(level: .success, title: "Ajouté aux favoris", message: nil, duration: 2.5)
        #expect(ToastCenter.announcement(for: bare) == "Ajouté aux favoris")
        let empty = Toast(level: .info, title: "Copié", message: "", duration: 2.5)
        #expect(ToastCenter.announcement(for: empty) == "Copié")
        let full = Toast(level: .error, title: "Échec", message: "Serveur injoignable", duration: 4)
        #expect(ToastCenter.announcement(for: full) == "Échec. Serveur injoignable")
    }

    @Test("under VoiceOver a toast stays at least 6 s, twice as long beyond that")
    func voiceOverDuration() {
        #expect(ToastCenter.effectiveDuration(2.5, voiceOverRunning: false) == 2.5)
        #expect(ToastCenter.effectiveDuration(2.5, voiceOverRunning: true) == 6)
        #expect(ToastCenter.effectiveDuration(4, voiceOverRunning: true) == 8)
    }

    @Test("a toast with a button stays at least 5 s, and longer still under VoiceOver")
    func actionDuration() {
        #expect(ToastCenter.effectiveDuration(2.5, voiceOverRunning: false, hasAction: true) == 5)
        #expect(ToastCenter.effectiveDuration(7, voiceOverRunning: false, hasAction: true) == 7)
        #expect(ToastCenter.effectiveDuration(2.5, voiceOverRunning: true, hasAction: true) == 10)
    }

    @Test("the button is kept on the queued toast, and a toast is equal only to itself")
    @MainActor
    func actionKeptAndIdentity() throws {
        var pressed = 0
        let center = ToastCenter()
        center.info("Dune est disponible", duration: 5, action: ToastAction(title: "Regarder") { pressed += 1 })
        let shown = try #require(center.current)
        #expect(shown.action?.title == "Regarder")
        shown.action?.perform()
        #expect(pressed == 1)
        // Every existing call site still builds a toast without one.
        center.success("Ajouté aux favoris")
        #expect(center.current?.action == nil)

        let copy = shown
        #expect(copy == shown)
        let twin = Toast(level: shown.level, title: shown.title, message: shown.message, duration: shown.duration)
        #expect(twin != shown)
        #expect(ToastCenter.announcement(for: shown) == "Dune est disponible")
    }
}

// MARK: - Plurals (audit 2026-09-22)

@Suite("Plural rule")
struct PluralRuleTests {

    /// Apple TV has no touch: « tirez pour actualiser » and « touchez le cœur »
    /// were shown there verbatim (audit §5, lot 9).
    @Test("tvOS variants exist in every language and never speak of touch")
    func tvVariantsAvoidTouch() {
        let touchWords = ["tirez", "touchez", "pull down", "tap ", "tippe", "zieh"]
        for language in AppLanguage.supported {
            let bundle = Bundle.localizedBundle(for: language)
            for key in ["favorites.empty.subtitle", "empty.home.subtitle"] {
                let tv = bundle.localizedString(forKey: key + ".tv", value: nil, table: nil)
                #expect(tv != key + ".tv", "\(language): \(key).tv")
                for word in touchWords {
                    #expect(!tv.lowercased().contains(word), "\(language): \(key).tv says « \(word) »")
                }
            }
        }
        #if os(tvOS)
        #expect(LocalizationManager.platformVariant("empty.home.subtitle") == "empty.home.subtitle.tv")
        #else
        #expect(LocalizationManager.platformVariant("empty.home.subtitle") == "empty.home.subtitle")
        #endif
    }

    @Test("French puts 0 and 1 in the singular, English and German only 1")
    func singularRule() {
        #expect(LocalizationManager.usesSingular(0, languageCode: "fr"))
        #expect(LocalizationManager.usesSingular(1, languageCode: "fr"))
        #expect(!LocalizationManager.usesSingular(2, languageCode: "fr"))
        #expect(!LocalizationManager.usesSingular(0, languageCode: "en"))
        #expect(LocalizationManager.usesSingular(1, languageCode: "en"))
        #expect(!LocalizationManager.usesSingular(2, languageCode: "en"))
        // German follows the English rule: « 0 Filme », « 1 Film ».
        #expect(!LocalizationManager.usesSingular(0, languageCode: "de"))
        #expect(LocalizationManager.usesSingular(1, languageCode: "de"))
        #expect(!LocalizationManager.usesSingular(2, languageCode: "de"))
    }

    @Test("every plural key used through `counted` has its `.one` sibling in every language")
    func singularSiblingsExist() {
        let keys = ["library.itemCount", "detail.collection.count", "search.resultCount",
                    "home.remainingTime.minutes", "movies.count", "movies.titles", "tvShows.count",
                    "person.titleCount", "syncplay.participants", "syncplay.session.more",
                    "settings.appIcon.proBanner",
                    // Fiche: « J'ai tout vu jusqu'ici ».
                    "detail.markUpTo.message", "detail.markUpTo.done",
                    // Live TV guide: « N chaînes sur M ont un programme dans ce guide »,
                    // and the status line « … ont un programme en ce moment ».
                    "admin.liveTv.guide.linked", "admin.liveTv.guide.someFailed", "admin.liveTv.guide.coverage",
                    // The library's « Trier et filtrer » value (fix round 3b).
                    "library.filter.activeCount",
                    // Seerr activation (Settings → Demandes).
                    "seerr.activation.summary.enabled", "seerr.activation.summary.refused",
                    "seerr.activation.summary.failed", "seerr.activation.summary.disableFailed",
                    "seerr.activation.summary.addressFailed",
                    // Seerr missing seasons (series fiche), missing films (saga).
                    "seerr.missing.requestAll", "seerr.saga.requestAll",
                    // Seerr — the missing episodes of an owned season.
                    "seerr.episodes.missing", "seerr.episodes.report", "seerr.episodes.report.confirm",
                    // Seerr — Mes demandes, À valider (Settings → Demandes).
                    "seerr.myRequests.seasons", "seerr.settings.section.pendingCount", "seerr.settings.pendingBubble",
                    // Seerr — the admin's summary rows.
                    "seerr.hub.pending.count", "seerr.hub.mine.count",
                    // Seerr — « Signalements » (its header, summary row, bubble, problem line).
                    "seerr.settings.section.issuesCount", "seerr.hub.issues.count", "seerr.settings.issuesBubble",
                    "seerr.issues.missingEpisodes",
                    // Seerr — the arrival message.
                    "seerr.arrival.several",
                    // Live TV — « Toutes les chaînes ».
                    "liveTv.channelCount",
                    // Live TV setup assistant — « N chaînes trouvées ».
                    "admin.liveTv.setup.found",
                    // Subtitle search — a result's download count.
                    "subtitles.search.downloads",
                    // Debug — « Actualiser les dates de Prochainement ».
                    "settings.debug.upcoming.series"]
        for language in AppLanguage.supported {
            let bundle = Bundle.localizedBundle(for: language)
            for key in keys {
                let one = key + ".one"
                #expect(bundle.localizedString(forKey: one, value: nil, table: nil) != one, "\(language): \(one)")
            }
        }
    }
}

// MARK: - App locale (audit 2026-09-22, Q7)

@Suite("App locale")
struct AppLocaleTests {

    @Test("the app's language keeps the device's region")
    func languageWithRegion() {
        #expect(LocalizationManager.locale(languageCode: "fr", region: "BE").identifier == "fr_BE")
        #expect(LocalizationManager.locale(languageCode: "en", region: nil).identifier == "en")
        #expect(LocalizationManager.locale(languageCode: "en", region: "").identifier == "en")
    }

    @Test("a French app writes a decimal comma, whatever the device language")
    func frenchDecimal() {
        let fr = LocalizationManager.locale(languageCode: "fr", region: "FR")
        #expect(7.5.formatted(.number.precision(.fractionLength(1)).locale(fr)) == "7,5")
        let en = LocalizationManager.locale(languageCode: "en", region: "US")
        #expect(7.5.formatted(.number.precision(.fractionLength(1)).locale(en)) == "7.5")
    }
}

/// Audit 2026-09-22 (Q4) : la fenêtre des toasts est plein écran et laisse
/// passer tout toucher hors du toast. Si elle devenait « clé », le lecteur
/// serait présenté dedans, inutilisable. Elle ne le devient jamais, et la
/// recherche du contrôleur du haut l'ignore.
@MainActor
@Suite("Fenêtre des toasts — jamais hôte d'une présentation")
struct ToastWindowPresentationTests {
    @Test("The toast window refuses to become key")
    func toastWindowNeverKey() {
        #expect(ToastPassthroughWindow().canBecomeKey == false)
    }

    @Test("A touch outside the toast falls through; one inside is kept")
    func hitTestPassesThroughOutsideTheToast() {
        let window = ToastPassthroughWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        window.rootViewController = UIViewController()
        window.isHidden = false
        window.toastFrame = CGRect(x: 20, y: 60, width: 360, height: 80)
        #expect(window.hitTest(CGPoint(x: 200, y: 400), with: nil) == nil)
        #expect(window.hitTest(CGPoint(x: 200, y: 100), with: nil) != nil)
        window.toastFrame = .zero
        #expect(window.hitTest(CGPoint(x: 200, y: 100), with: nil) == nil)
        window.isHidden = true
    }
}

/// The « Reprendre » / « À suivre » cards announced half of what they draw —
/// Next Up the series alone, Continue Watching the episode's bare name.
@Suite("Spoken episode card label")
struct SpokenEpisodeCardLabelTests {
    private func localize(_ language: String) -> (String) -> String {
        let bundle = Bundle.localizedBundle(for: language)
        return { bundle.localizedString(forKey: $0, value: nil, table: nil) }
    }

    @Test("An episode says series, season, episode and title, in words")
    func episode() {
        var item = BaseItemDto(indexNumber: 2, name: "Deux hommes morts", parentIndexNumber: 1, seriesName: "Andor", type: .episode)
        #expect(item.spokenCardLabel(localize: localize("fr")) == "Andor, saison 1, épisode 2, Deux hommes morts")
        #expect(item.spokenCardLabel(localize: localize("en")) == "Andor, season 1, episode 2, Deux hommes morts")
        item.indexNumber = nil
        #expect(item.spokenCardLabel(localize: localize("fr")) == "Andor, Deux hommes morts")
    }

    @Test("A film says its title")
    func movie() {
        let item = BaseItemDto(name: "Sintel", type: .movie)
        #expect(item.spokenCardLabel(localize: localize("fr")) == "Sintel")
    }

    @Test("A missing series name or title leaves no stray comma")
    func missingParts() {
        var item = BaseItemDto(indexNumber: 2, name: "Deux hommes morts", parentIndexNumber: 1, type: .episode)
        #expect(item.spokenCardLabel(localize: localize("fr")) == "saison 1, épisode 2, Deux hommes morts")
        item.name = nil
        item.seriesName = "Andor"
        #expect(item.spokenCardLabel(localize: localize("fr")) == "Andor, saison 1, épisode 2")
    }
}

/// Home's hero printed an episode's bare name (« ÉPISODE 2 »).
@Suite("Home hero title and episode line")
struct HomeHeroTextTests {
    private func episode(name: String? = "Deux hommes morts", series: String? = "Andor", season: Int? = 1, number: Int? = 2) -> BaseItemDto {
        BaseItemDto(indexNumber: number, name: name, parentIndexNumber: season, seriesName: series, type: .episode)
    }

    @Test("An episode is titled by its series, the small line says which episode")
    func namesTheSeries() {
        #expect(episode().heroTitle == "Andor")
        #expect(episode().heroEpisodeLine == "S01:E02 - Deux hommes morts")
        #expect(episode(name: nil).heroEpisodeLine == "S01:E02")
    }

    @Test("Without a number, the small line is the episode's name")
    func withoutANumber() {
        #expect(episode(number: nil).heroTitle == "Andor")
        #expect(episode(number: nil).heroEpisodeLine == "Deux hommes morts")
    }

    @Test("Without a series name, the episode's own name is the title, once", arguments: [nil, ""])
    func withoutASeriesName(series: String?) {
        #expect(episode(series: series).heroTitle == "Deux hommes morts")
        #expect(episode(series: series).heroEpisodeLine == "S01:E02")
        #expect(episode(series: series, number: nil).heroEpisodeLine == nil)
    }

    @Test("A film and a series keep their name and their year / runtime / genre line")
    func otherKinds() {
        for type in [BaseItemKind.movie, .series] {
            let item = BaseItemDto(name: "Sintel", type: type)
            #expect(item.heroTitle == "Sintel")
            #expect(item.heroEpisodeLine == nil)
        }
    }
}

#if os(iOS)
/// The toast window sits above the app's; its root controller must not answer
/// « status bar shown » over a player that asked for it hidden.
@MainActor
@Suite("Toast window system chrome")
struct ToastWindowChromeTests {
    private final class HidingController: UIViewController {
        override var prefersStatusBarHidden: Bool { true }
        override var prefersHomeIndicatorAutoHidden: Bool { true }
    }

    @Test("The toast host defers to the app window's top-most controller")
    func defersToAppWindow() {
        let appWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        appWindow.rootViewController = HidingController()
        let host = ToastHostingController(rootView: AnyView(EmptyView()))
        #expect(!host.prefersStatusBarHidden)
        host.appWindow = appWindow
        #expect(host.prefersStatusBarHidden)
        #expect(host.prefersHomeIndicatorAutoHidden)
    }

    /// UIKit asks the TOP window alone about the status bar: above the app all
    /// the time, this one kept the clock over the film (A32).
    @Test("The toast window is above the app only while a toast is up")
    func aboveTheAppOnlyWithAToast() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let known = Set(scene.windows.map(ObjectIdentifier.init))
        let appWindow = UIWindow(windowScene: scene)
        let toasts = ToastCenter()
        let installer = ToastWindowInstallerView()
        installer.toasts = toasts
        installer.makeRoot = { _ in AnyView(EmptyView()) }
        appWindow.addSubview(installer)
        let overlay = try #require(scene.windows.first {
            $0 is ToastPassthroughWindow && !known.contains(ObjectIdentifier($0))
        })
        defer { overlay.isHidden = true }
        #expect(await eventually { overlay.windowLevel < .normal })
        toasts.info("Essai", duration: 30)
        #expect(await eventually { overlay.windowLevel > .normal })
        toasts.dismiss()
        #expect(await eventually { overlay.windowLevel < .normal })
    }
}
#endif

@Suite("A–Z jump bar VoiceOver steps")
struct AlphabeticalJumpStepTests {
    @Test("One step along the alphabet, clamped at both ends")
    func stepping() {
        #expect(AlphabeticalJump.stepped(from: "#", by: 1) == "A")
        #expect(AlphabeticalJump.stepped(from: "A", by: -1) == "#")
        #expect(AlphabeticalJump.stepped(from: "#", by: -1) == "#")
        #expect(AlphabeticalJump.stepped(from: "Z", by: 1) == "Z")
        #expect(AlphabeticalJump.stepped(from: "?", by: 1) == "#")
    }

    /// An iPhone on its side: the 27 letters stood under the bars, and « B »
    /// opened the sort sheet.
    @Test("The bar takes the height there is, and the finger finds the letter it is on", arguments: [160.0, 300, 389, 390, 900])
    func fitsTheHeight(available: Double) {
        let height = AlphabeticalJump.letterHeight(available: available)
        let margin = AlphabeticalJump.barMargin
        #expect(height <= 14)
        #expect(CGFloat(AlphabeticalJump.letters.count) * height + 2 * margin <= available + 0.001)
        for (index, letter) in AlphabeticalJump.letters.enumerated() {
            let middle = margin + (CGFloat(index) + 0.5) * height
            #expect(AlphabeticalJump.letter(atY: middle, letterHeight: height) == letter)
        }
        #expect(AlphabeticalJump.letter(atY: -20, letterHeight: height) == "#")
        #expect(AlphabeticalJump.letter(atY: available + 50, letterHeight: height) == "Z")
        #expect(AlphabeticalJump.letter(atY: 10, letterHeight: 0) == "#")
    }

    @Test("A title is filed under its first letter, without its accent")
    func letterOfATitle() {
        #expect(AlphabeticalJump.letter(of: "Étoile") == "E")
        #expect(AlphabeticalJump.letter(of: "tarzan") == "T")
        #expect(AlphabeticalJump.letter(of: "300") == nil)
        #expect(AlphabeticalJump.letter(of: "# Alive") == nil)
        #expect(AlphabeticalJump.letter(of: nil) == nil)
    }
}

/// The iOS transport row (⏮ −10 ⏯ +10 ⏭) must fit the safe area. Widths are
/// the buttons' intrinsic sizes measured on iOS 26.5: 61.3 / 70 / 75 / 70 /
/// 61.3 pt — 434 pt at the ideal 24 pt spacing, past an iPhone 17's 402.
/// iPhone Duo closed in landscape: the HUD row away from the camera runs to
/// the edge of the one-sided status column instead of stopping 84 pt short.
@Suite("Side column reach")
struct SideColumnReachTests {
    @Test("column on the right (camera bottom-right): the top row reaches the edge")
    func columnRight() {
        #expect(SideColumnReach.reach(leftInset: 0, rightInset: 84, isLandscape: true)
                == SideColumnReach(topTrailing: 84, bottomLeading: 0))
    }

    @Test("column on the left (camera top-left): the bottom row reaches the edge")
    func columnLeft() {
        #expect(SideColumnReach.reach(leftInset: 84, rightInset: 0, isLandscape: true)
                == SideColumnReach(topTrailing: 0, bottomLeading: 84))
    }

    @Test("symmetric insets, no inset, or portrait: nothing moves")
    func untouched() {
        // Notched iPhone in landscape: 62 pt on both sides.
        #expect(SideColumnReach.reach(leftInset: 62, rightInset: 62, isLandscape: true) == .none)
        #expect(SideColumnReach.reach(leftInset: 0, rightInset: 0, isLandscape: true) == .none)
        #expect(SideColumnReach.reach(leftInset: 0, rightInset: 84, isLandscape: false) == .none)
    }
}

@Suite("Transport row fits the safe area")
struct TransportRowFitTests {
    static let fiveButtons: [CGFloat] = [61.33, 70, 75, 70, 61.33]
    static let fourButtons: [CGFloat] = [70, 75, 70, 61.33]

    /// Safe width minus the margin on each side, as `layoutTransportRow` passes it.
    static func available(_ width: CGFloat) -> CGFloat { width - 2 * TransportRowFit.edgeMargin }

    static func rowWidth(_ widths: [CGFloat], _ fit: TransportRowFit) -> CGFloat {
        (widths.reduce(0, +) + fit.spacing * CGFloat(widths.count - 1)) * fit.scale
    }

    @Test("A row that fits keeps the ideal spacing, unscaled — 4 buttons, landscape, iPad")
    func roomyRowIsUnchanged() {
        let iPhone4 = TransportRowFit.fit(buttonWidths: Self.fourButtons, availableWidth: Self.available(402))
        #expect(iPhone4 == TransportRowFit(spacing: TransportRowFit.idealSpacing, scale: 1))
        // iPhone 17 landscape: 874 pt wide, 62 pt safe inset on each side.
        let landscape = TransportRowFit.fit(buttonWidths: Self.fiveButtons, availableWidth: Self.available(874 - 124))
        #expect(landscape == TransportRowFit(spacing: TransportRowFit.idealSpacing, scale: 1))
        let iPad = TransportRowFit.fit(buttonWidths: Self.fiveButtons, availableWidth: Self.available(820))
        #expect(iPad == TransportRowFit(spacing: TransportRowFit.idealSpacing, scale: 1))
    }

    @Test("Five buttons on a phone fit by spacing alone", arguments: [CGFloat(402), 393, 375])
    func phoneFitsBySpacing(width: CGFloat) {
        let fit = TransportRowFit.fit(buttonWidths: Self.fiveButtons, availableWidth: Self.available(width))
        #expect(fit.scale == 1)
        #expect(fit.spacing < TransportRowFit.idealSpacing)
        #expect(fit.spacing >= 0)
        #expect(abs(Self.rowWidth(Self.fiveButtons, fit) - Self.available(width)) < 0.01)
    }

    @Test("Narrower than the bare buttons, the row scales to exactly the space it has")
    func narrowWindowScales() {
        let fit = TransportRowFit.fit(buttonWidths: Self.fiveButtons, availableWidth: Self.available(320))
        #expect(fit.spacing == 0)
        #expect(fit.scale < 1)
        #expect(abs(Self.rowWidth(Self.fiveButtons, fit) - Self.available(320)) < 0.01)
    }

    @Test("Before the first layout pass the row is left at its ideal")
    func preLayoutIsIdeal() {
        let ideal = TransportRowFit(spacing: TransportRowFit.idealSpacing, scale: 1)
        #expect(TransportRowFit.fit(buttonWidths: Self.fiveButtons, availableWidth: 0) == ideal)
        #expect(TransportRowFit.fit(buttonWidths: [], availableWidth: 370) == ideal)
    }

    #if os(iOS)
    /// The real UIKit path: a centred `UIStackView` in a `PassthroughView`,
    /// fitted, then hit-tested. Every button lies wholly on screen, and a tap
    /// at the centre of each — scaled or not — lands on that button.
    @MainActor
    @Test("Every fitted button is on screen and hit at its own centre", arguments: [CGFloat(402), 375, 320])
    func fittedButtonsAreHittable(width: CGFloat) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 874))
        window.isHidden = false // a hidden view never hit-tests
        defer { window.isHidden = true }
        let container = PassthroughView(frame: window.bounds)
        window.addSubview(container)
        let buttons = Self.fiveButtons.map { w -> UIButton in
            let b = UIButton(configuration: .plain())
            b.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                b.widthAnchor.constraint(equalToConstant: w),
                b.heightAnchor.constraint(equalToConstant: 56)
            ])
            return b
        }
        let row = UIStackView(arrangedSubviews: buttons)
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -120)
        ])
        let fit = TransportRowFit.fit(buttonWidths: Self.fiveButtons, availableWidth: Self.available(width))
        row.spacing = fit.spacing
        row.transform = CGAffineTransform(scaleX: fit.scale, y: fit.scale)
        window.layoutIfNeeded()

        // Half a point of slack: Auto Layout snaps each button to the pixel grid.
        for button in buttons {
            let frame = button.convert(button.bounds, to: window)
            #expect(frame.minX >= TransportRowFit.edgeMargin - 0.5)
            #expect(frame.maxX <= width - TransportRowFit.edgeMargin + 0.5)
            #expect(window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil) === button)
        }
    }
    #endif
}

/// The chapter strip's cell and its title fallback, shared by the strip and the
/// table mode's Chapters menu.
@MainActor
@Suite("ChapterChip")
struct ChapterChipTests {
    private let loc = LocalizationManager()

    @Test("a chapter with no name is numbered from 1; any other name is kept as is")
    func title() {
        let word = loc.localized("player.chapter")
        #expect(ChapterChip.chapterTitle(nil, index: 0, loc: loc) == "\(word) 1")
        #expect(ChapterChip.chapterTitle("", index: 11, loc: loc) == "\(word) 12")
        #expect(ChapterChip.chapterTitle("Générique", index: 3, loc: loc) == "Générique")
        // Only an EMPTY name falls back: a blank one is shown blank.
        #expect(ChapterChip.chapterTitle(" ", index: 0, loc: loc) == " ")
    }

    @Test("the cell carries its index, its spoken label and a 200 × 150 frame")
    func cell() {
        let chip = ChapterChip.make(index: 4, title: "Le départ", time: "12:34", loc: loc)
        #expect(chip.tag == 4)
        #expect(chip.accessibilityLabel == "\(loc.localized("player.chapter")): Le départ, 12:34")
        #expect(chip.accessibilityTraits == .button)
        #expect(chip.subviews.compactMap { ($0 as? UILabel)?.text } == ["Le départ", "12:34"])
        #expect(chip.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize) == CGSize(width: 200, height: 150))
        #expect(chip.thumbnailView.superview === chip)
        #expect(chip.thumbnailView.contentMode == .center)
        #if os(tvOS)
        #expect(chip.alpha == 0.5)
        #else
        #expect(chip.alpha == 1)
        #endif
    }
}
