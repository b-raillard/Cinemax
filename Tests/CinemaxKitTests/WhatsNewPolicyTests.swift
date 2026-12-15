import Foundation
import Testing
@testable import Cinemax
@testable import CinemaxKit

/// Qui voit « Quoi de neuf », et surtout qui ne le voit PAS. Les deux erreurs
/// coûtent : montrer à un nouvel arrivant les nouveautés d'une version qu'il
/// n'a jamais connue, ou ne jamais rien montrer à celui qui vient de mettre à
/// jour — la seule personne pour qui l'écran existe.
@Suite("Parcours « Quoi de neuf »")
struct WhatsNewPolicyTests {

    private func page(_ id: String) -> WhatsNewPage {
        WhatsNewPage(id: id, illustration: .playlists)
    }

    private func release(_ major: Int, _ minor: Int, _ ids: [String]) -> WhatsNewRelease {
        WhatsNewRelease(version: ServerVersion(major, minor, 0), pages: ids.map(page))
    }

    private var catalogue: [WhatsNewRelease] {
        [release(2, 0, ["a", "b"]), release(2, 1, ["c"])]
    }

    // MARK: - Silence

    @Test("Sans version installée lisible, on ne fait rien")
    func nothingWithoutInstalledVersion() {
        let outcome = WhatsNewPolicy.decide(
            lastSeenVersion: "1.0.0", installed: nil, isFirstRun: false, catalogue: catalogue
        )
        #expect(outcome == .nothing)
    }

    @Test("Déjà à jour : on ne fait rien")
    func nothingWhenAlreadySeen() {
        let outcome = WhatsNewPolicy.decide(
            lastSeenVersion: "2.1.0", installed: ServerVersion("2.1.0"),
            isFirstRun: false, catalogue: catalogue
        )
        #expect(outcome == .nothing)
    }

    /// Une rétrogradation ne doit rien rejouer.
    @Test("Une version vue plus récente que l'installée ne rejoue rien")
    func nothingOnDowngrade() {
        let outcome = WhatsNewPolicy.decide(
            lastSeenVersion: "2.5.0", installed: ServerVersion("2.1.0"),
            isFirstRun: false, catalogue: catalogue
        )
        #expect(outcome == .nothing)
    }

    // MARK: - Le tampon sans rien montrer

    /// La moitié facile à oublier : sans ce tampon, le lancement de la version
    /// SUIVANTE servirait au nouvel arrivant les annonces d'une version sur
    /// laquelle il a commencé.
    @Test("Un vrai premier lancement tamponne sans rien montrer")
    func firstRunStampsSilently() {
        let outcome = WhatsNewPolicy.decide(
            lastSeenVersion: nil, installed: ServerVersion("2.1.0"),
            isFirstRun: true, catalogue: catalogue
        )
        #expect(outcome == .stampOnly)
    }

    @Test("Une version sans page tamponne sans rien montrer")
    func releaseWithoutPagesStampsSilently() {
        let outcome = WhatsNewPolicy.decide(
            lastSeenVersion: "2.1.0", installed: ServerVersion("2.2.0"),
            isFirstRun: false, catalogue: catalogue
        )
        #expect(outcome == .stampOnly)
    }

    // MARK: - Montrer

    /// Une mise à jour depuis une version qui ignorait la pellicule :
    /// `lastSeenVersion` est absent, et c'est précisément le cas visé.
    @Test("Une mise à jour depuis une version sans tampon montre tout")
    func upgradeWithoutStampShowsEverything() {
        let outcome = WhatsNewPolicy.decide(
            lastSeenVersion: nil, installed: ServerVersion("2.1.0"),
            isFirstRun: false, catalogue: catalogue
        )
        #expect(outcome == .show([page("c"), page("a"), page("b")]))
    }

    @Test("Une mise à jour ne montre que ce qui est nouveau depuis la dernière vue")
    func showsOnlyWhatIsNew() {
        let outcome = WhatsNewPolicy.decide(
            lastSeenVersion: "2.0.0", installed: ServerVersion("2.1.0"),
            isFirstRun: false, catalogue: catalogue
        )
        #expect(outcome == .show([page("c")]))
    }

    @Test("Le tampon est la version INSTALLÉE, pas la plus récente du catalogue")
    func stampIsTheInstalledVersion() {
        #expect(WhatsNewPolicy.stamp(installed: ServerVersion("2.1.0")) == "2.1.0.0")
        #expect(WhatsNewPolicy.stamp(installed: nil) == nil)
    }
}

/// Le catalogue : ce qu'il retient, dans quel ordre, et ce qu'il refuse.
@Suite("Catalogue des nouveautés")
struct WhatsNewCatalogueTests {

    private func page(_ id: String) -> WhatsNewPage {
        WhatsNewPage(id: id, illustration: .playOn)
    }

    private func release(_ major: Int, _ minor: Int, _ ids: [String]) -> WhatsNewRelease {
        WhatsNewRelease(version: ServerVersion(major, minor, 0), pages: ids.map(page))
    }

    /// Le garde-fou qui compte : une entrée écrite en préparant la version
    /// suivante — la façon ordinaire de préparer une version — ne doit pas
    /// fuiter dans la pellicule de la version courante.
    @Test("Une version plus récente que le build est exclue")
    func excludesUnreleasedEntries() {
        let catalogue = [release(2, 0, ["a"]), release(3, 0, ["futur"])]
        let pages = WhatsNewCatalogue.pages(since: nil, upTo: ServerVersion(2, 0, 0), in: catalogue)
        #expect(pages == [page("a")])
    }

    @Test("La version la plus récente vient en premier")
    func newestReleaseFirst() {
        let catalogue = [release(2, 0, ["vieux"]), release(2, 2, ["neuf"])]
        let pages = WhatsNewCatalogue.pages(since: nil, upTo: ServerVersion(2, 2, 0), in: catalogue)
        #expect(pages == [page("neuf"), page("vieux")])
    }

    /// Le plafond tombe donc sur les pages les PLUS ANCIENNES : qui a sauté
    /// trois versions veut les dernières, pas une leçon d'histoire.
    @Test("Le plafond garde les pages les plus récentes")
    func capKeepsNewestPages() {
        let catalogue = [
            release(2, 0, ["a1", "a2", "a3", "a4"]),
            release(2, 1, ["b1", "b2", "b3", "b4"])
        ]
        let pages = WhatsNewCatalogue.pages(since: nil, upTo: ServerVersion(2, 1, 0), in: catalogue)
        #expect(pages.count == WhatsNewCatalogue.maxPages)
        #expect(pages.first == page("b1"))
        #expect(!pages.contains(page("a4")))
    }

    @Test("Une borne basse exclut la version déjà vue elle-même")
    func lowerBoundIsExclusive() {
        let catalogue = [release(2, 0, ["a"]), release(2, 1, ["b"])]
        let pages = WhatsNewCatalogue.pages(
            since: ServerVersion(2, 0, 0), upTo: ServerVersion(2, 1, 0), in: catalogue
        )
        #expect(pages == [page("b")])
    }

    /// Le catalogue livré doit rester cohérent : chaque page porte un
    /// identifiant unique, puisque c'est aussi sa clé de localisation.
    @Test("Le catalogue livré n'a aucun identifiant en double")
    func shippedCatalogueHasUniqueIDs() {
        let ids = WhatsNewCatalogue.releases.flatMap(\.pages).map(\.id)
        #expect(ids.count == Set(ids).count)
        #expect(!ids.isEmpty)
    }

    /// Une offre nomme une saison du catalogue : une faute de frappe rendrait
    /// le bouton « Activer » muet.
    @Test("Chaque offre du catalogue livré nomme une saison qui existe")
    func shippedOffersNameRealSeasons() {
        let offers = WhatsNewCatalogue.releases.flatMap(\.pages).compactMap(\.offer)
        #expect(!offers.isEmpty)
        for case .seasonalTheme(let id) in offers {
            #expect(SeasonalThemeCatalogue.theme(id: id) != nil)
        }
    }
}

@Suite("Offre « Activer » d'une saison")
struct SeasonalOfferTests {
    private var paris: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Paris")!
        return c
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    @Test("Avant la saison, l'activation annonce sa date de début")
    func beforeSeasonAnnouncesStart() {
        let start = SeasonalOffer.startsLater(SeasonalThemeCatalogue.halloween, on: date("2026-09-29T10:00:00Z"), calendar: paris)
        #expect(start == MonthDay(month: 10, day: 1))
    }

    @Test("En saison, rien à annoncer : l'app change sous les yeux")
    func inSeasonNothingToAnnounce() {
        #expect(SeasonalOffer.startsLater(SeasonalThemeCatalogue.halloween, on: date("2026-10-20T10:00:00Z"), calendar: paris) == nil)
    }

    @Test("Après la saison, l'activation vaut pour la prochaine")
    func afterSeasonAnnouncesNextStart() {
        let start = SeasonalOffer.startsLater(SeasonalThemeCatalogue.halloween, on: date("2026-12-10T10:00:00Z"), calendar: paris)
        #expect(start == MonthDay(month: 10, day: 1))
    }
}

/// La page « langue » de la 2.3.1 : proposée seulement à qui a quelque chose à
/// y gagner, et jamais vide.
@Suite("Offre de langue dans « Quoi de neuf »")
struct WhatsNewLanguageOfferTests {
    private let languagePage = WhatsNewPage(id: "language", illustration: .language, offer: .deviceLanguage)
    private let plainPage = WhatsNewPage(id: "other", illustration: .playlists)

    @Test("Appareil en allemand, app en français : la page propose l'allemand")
    func offersDeviceLanguage() {
        let pages = WhatsNewCatalogue.resolvingOffers(
            [languagePage, plainPage], appLanguage: "fr", preferredLanguages: ["de-CH", "fr-CH"]
        )
        #expect(pages.map(\.id) == ["language", "other"])
        #expect(pages.first?.offer == .appLanguage(code: "de"))
    }

    @Test("Rien à proposer : même langue, ou langue que l'app ne parle pas", arguments: [
        (app: "fr", device: ["fr-FR"]),
        (app: "de", device: ["de-DE"]),
        (app: "fr", device: ["it-IT", "es-ES"])
    ])
    func dropsPageWhenNothingToOffer(app: String, device: [String]) {
        let pages = WhatsNewCatalogue.resolvingOffers(
            [languagePage, plainPage], appLanguage: app, preferredLanguages: device
        )
        #expect(pages.map(\.id) == ["other"])
    }

    @Test("Une version dont la seule page tombe se tamponne en silence")
    func droppedOnlyPageIsSilentStamp() {
        let catalogue = [WhatsNewRelease(version: ServerVersion(2, 3, 1), pages: [languagePage])]
        let outcome = WhatsNewPolicy.decide(
            lastSeenVersion: "2.3.0", installed: ServerVersion(2, 3, 1), isFirstRun: false, catalogue: catalogue,
            resolve: { WhatsNewCatalogue.resolvingOffers($0, appLanguage: "fr", preferredLanguages: ["fr-FR"]) }
        )
        #expect(outcome == .stampOnly)
    }

    @Test("Une page réservée à l'autre plateforme n'apparaît pas")
    func otherPlatformPageExcluded() {
        let catalogue = [WhatsNewRelease(version: ServerVersion(2, 4, 0), pages: [
            WhatsNewPage(id: "both", illustration: .playOn),
            WhatsNewPage(id: "tvOnly", illustration: .playOn, platforms: [.tvOS]),
            WhatsNewPage(id: "iosOnly", illustration: .playOn, platforms: [.iOS])
        ])]
        #expect(WhatsNewCatalogue.pages(since: nil, upTo: ServerVersion(2, 4, 0), in: catalogue, platform: .iOS).map(\.id)
                == ["both", "iosOnly"])
        #expect(WhatsNewCatalogue.pages(since: nil, upTo: ServerVersion(2, 4, 0), in: catalogue, platform: .tvOS).map(\.id)
                == ["both", "tvOnly"])
        #expect(WhatsNewCatalogue.allPages(in: catalogue, platform: .tvOS).map(\.id) == ["both", "tvOnly"])
    }

    @Test("Une version dont les seules pages sont pour l'autre plateforme se tamponne en silence")
    func otherPlatformOnlyIsSilentStamp() {
        let other: WhatsNewPlatform = WhatsNewPlatform.current == .iOS ? .tvOS : .iOS
        let catalogue = [WhatsNewRelease(version: ServerVersion(2, 4, 0), pages: [
            WhatsNewPage(id: "elsewhere", illustration: .playOn, platforms: [other])
        ])]
        let outcome = WhatsNewPolicy.decide(
            lastSeenVersion: "2.3.5", installed: ServerVersion(2, 4, 0), isFirstRun: false, catalogue: catalogue)
        #expect(outcome == .stampOnly)
    }

    @Test("Une page à variante Duo lit sa variante « other » hors de l'iPhone Duo")
    func duoVariantKey() {
        let page = WhatsNewPage(id: "tableMode", illustration: .playOn, hasDuoVariant: true)
        #expect(page.textKey(onDuo: true) == "tableMode")
        #expect(page.textKey(onDuo: false) == "tableMode.other")
        #expect(WhatsNewPage(id: "plain", illustration: .playOn).textKey(onDuo: false) == "plain")
    }

    @Test("La 2.4.0 : le Duo et la vitesse sur iOS, la compatibilité Duo et la vitesse sur Apple TV")
    func shipped240() {
        let since = ServerVersion(2, 3, 5), installed = ServerVersion(2, 4, 0)
        #expect(WhatsNewCatalogue.pages(since: since, upTo: installed, platform: .iOS).map(\.id)
                == ["tableMode", "everyScreen", "smoothSpeed"])
        #expect(WhatsNewCatalogue.pages(since: since, upTo: installed, platform: .tvOS).map(\.id)
                == ["duoOnTV", "smoothSpeed"])
    }

    @Test("Chaque page livrée a son titre et son texte dans chaque langue, variante Duo comprise")
    func shippedPagesLocalized() {
        let keys = WhatsNewCatalogue.releases.flatMap(\.pages).flatMap { page in
            page.hasDuoVariant ? [page.textKey(onDuo: true), page.textKey(onDuo: false)] : [page.id]
        }
        for code in AppLanguage.supported {
            let bundle = Bundle.localizedBundle(for: code)
            for key in keys {
                for part in ["title", "body"] {
                    let full = "whatsNew.\(key).\(part)"
                    #expect(bundle.localizedString(forKey: full, value: nil, table: nil) != full, "\(code) \(full)")
                }
            }
        }
    }

    @Test("La page est livrée en 2.3.1, avec son titre dans chaque langue")
    func shippedPageExists() throws {
        let page = try #require(WhatsNewCatalogue.releases.flatMap(\.pages).first { $0.id == "language" })
        #expect(page.offer == .deviceLanguage)
        for code in AppLanguage.supported {
            let title = Bundle.localizedBundle(for: code)
                .localizedString(forKey: "whatsNew.language.title", value: nil, table: nil)
            #expect(title != "whatsNew.language.title", "\(code)")
        }
    }
}

#if canImport(QuartzCore)
import QuartzCore

/// The drawn iPhone Duo of « Quoi de neuf » and the onboarding: the timings and
/// the 3-D projection are the approved mockup's (2026-10-08), so they are
/// locked here rather than trusted to a reading of the animation.
@Suite("Animation du Duo plié")
struct DuoFoldTimelineTests {
    @Test("Au départ le Duo est à plat, pupitre vide, table éteinte")
    func startsFlat() {
        let pose = DuoFoldTimeline.pose(at: 0)
        #expect(pose.upper == 0)
        #expect(pose.lower == 0)
        #expect(pose.glow == 0)
        #expect(pose.tiles.allSatisfy { $0.opacity == 0 })
        #expect(pose.play.opacity == 0)
    }

    @Test("À mi-boucle il est plié sur la table, chaque bloc en place")
    func foldedMidLoop() {
        let pose = DuoFoldTimeline.pose(at: DuoFoldTimeline.period * 0.55)
        #expect(pose.upper == -9)
        #expect(pose.lower == 62)
        #expect(pose.glow == 1)
        #expect(pose.tiles.allSatisfy { $0.opacity == 1 && $0.lift == 0 })
        #expect(pose.play.opacity == 1 && pose.play.scale == 1)
        #expect(abs(pose.progress - (0.20 + 0.32 * 0.15 / 0.44)) < 0.0001)
    }

    @Test("Sans animations : plié, tout en place, barre au repos")
    func still() {
        let pose = DuoFoldTimeline.pose(at: nil)
        #expect(pose.upper == -9 && pose.lower == 62 && pose.glow == 1)
        #expect(pose.tiles.allSatisfy { $0.opacity == 1 && $0.lift == 0 })
        #expect(pose.progress == 0.38)
    }

    @Test("Les blocs arrivent l'un après l'autre, 0,07 s d'écart")
    func staggered() {
        let pose = DuoFoldTimeline.pose(at: DuoFoldTimeline.period * 0.38)
        #expect(pose.tiles[0].opacity > pose.tiles[5].opacity)
        #expect(pose.tiles[5].opacity > pose.tiles[10].opacity)
    }

    @Test("La charnière ne se disjoint jamais : les deux moitiés s'y rejoignent", arguments: [0.0, 0.2, 0.3, 0.5, 0.9])
    func hingeStaysJoined(_ fraction: Double) {
        let pose = DuoFoldTimeline.pose(at: DuoFoldTimeline.period * fraction)
        let w: CGFloat = 100, h = w * DuoFoldProjection.halfRatio
        for x in [CGFloat(0), w / 2, w] {
            let top = DuoFoldProjection.project(CGPoint(x: x, y: h), half: .upper, angle: pose.upper, width: w)
            let bottom = DuoFoldProjection.project(CGPoint(x: x, y: 0), half: .lower, angle: pose.lower, width: w)
            #expect(abs(top.x - bottom.x) < 0.01 && abs(top.y - (bottom.y + h)) < 0.01, "x=\(x)")
        }
    }

    @Test("Plié, la moitié basse se couche : plus courte, plus large au bord proche")
    func lowerHalfLiesDown() {
        let w: CGFloat = 100, h = w * DuoFoldProjection.halfRatio
        let nearLeft = DuoFoldProjection.project(CGPoint(x: 0, y: h), half: .lower, angle: 62, width: w)
        let nearRight = DuoFoldProjection.project(CGPoint(x: w, y: h), half: .lower, angle: 62, width: w)
        let farLeft = DuoFoldProjection.project(CGPoint(x: 0, y: 0), half: .lower, angle: 62, width: w)
        let farRight = DuoFoldProjection.project(CGPoint(x: w, y: 0), half: .lower, angle: 62, width: w)
        #expect(nearLeft.y - farLeft.y < h * 0.9)
        #expect(nearRight.x - nearLeft.x > farRight.x - farLeft.x)
    }
}
#endif

/// The 2.6.0 reel and its four animated motifs: the order is the owner's
/// (2026-11-12), the timings the approved mockup's.
@Suite("Nouveautés 2.6.0")
struct WhatsNew260Tests {
    @Test("La 2.6.0 : adresse locale, qualité, demandes, épisodes manquants, sur les deux apps", arguments: [WhatsNewPlatform.iOS, .tvOS])
    func shipped260(platform: WhatsNewPlatform) {
        let pages = WhatsNewCatalogue.pages(since: ServerVersion(2, 5, 0), upTo: ServerVersion(2, 6, 0), platform: platform)
        #expect(pages.map(\.id) == ["localAddress", "episodeQuality", "seerrRequests", "missingEpisodes"])
    }

    @Test("Seules les pages Seerr portent la note « * Nécessite un serveur Seerr »")
    func seerrFootnote() {
        let pages = WhatsNewCatalogue.pages(since: ServerVersion(2, 5, 0), upTo: ServerVersion(2, 6, 0), platform: .iOS)
        #expect(pages.map(\.footnoteKey) == [nil, nil, "whatsNew.footnote.seerr", "whatsNew.footnote.seerr"])
    }

    @Test("Sans animations, chaque dessin est le dessin fixe")
    func restIsStaticDrawing() {
        #expect(MotifMotion.request(at: nil) == MotifMotion.Request())
        #expect(MotifMotion.missing(at: nil) == MotifMotion.Missing())
        #expect(MotifMotion.home(at: nil) == MotifMotion.Home())
        #expect(MotifMotion.tags(at: nil).allSatisfy { $0 == MotifMotion.Layer() })
        let rest = MotifMotion.request(at: nil)
        #expect(rest.typed == 1 && rest.poster.opacity == 1 && rest.pill.opacity == 1 && rest.ping.opacity == 1)
    }

    @Test("Au départ, la recherche est vide et rien n'est encore trouvé")
    func requestStartsEmpty() {
        let start = MotifMotion.request(at: 0)
        #expect(start.typed == 0)
        #expect(start.poster.opacity == 0)
        #expect(start.pill.opacity == 0)
        #expect(start.ping.opacity == 0)
        let end = MotifMotion.request(at: MotifMotion.requestPeriod * 0.95)
        #expect(end.typed == 1 && end.poster.opacity == 1 && end.pill.opacity == 1 && end.ping.opacity == 1)
    }

    @Test("La pastille « Demander » s'enfonce après être apparue")
    func requestPillIsPressed() {
        let pressed = MotifMotion.request(at: MotifMotion.requestPeriod * 0.68)
        #expect(abs(pressed.pill.scale - 0.92) < 0.001)
    }

    @Test("L'épisode manquant apparaît avant la pastille, qui arrive de la droite")
    func missingOrder() {
        let mid = MotifMotion.missing(at: MotifMotion.missingPeriod * 0.31)
        #expect(mid.row == 1)
        #expect(mid.pill.opacity == 0)
        #expect(mid.pill.dx == 11.4)
        let placed = MotifMotion.missing(at: MotifMotion.missingPeriod * 0.5)
        #expect(placed.pill.dx == 0 && placed.pill.opacity == 1)
    }

    @Test("Les pastilles de qualité arrivent l'une après l'autre")
    func tagsStagger() {
        let tags = MotifMotion.tags(at: 0.2 * MotifMotion.tagPeriod)
        #expect(tags[0].opacity > tags[1].opacity)
        #expect(tags[1].opacity > tags[2].opacity)
        #expect(MotifMotion.tags(at: 0.1).allSatisfy { $0.opacity == 0 })
    }

    @Test("Avant son départ, un point retardé reste sur sa première image")
    func delayedDotWaits() {
        let home = MotifMotion.home(at: 0.1)
        #expect(home.hops[1].opacity == 0.25)
        #expect(home.hops[0].opacity > 0.25)
        #expect(home.led == 1)
    }
}

/// The 2.8.0 reel (owner's choices in the mockup « Nouveautés 2.8.0 »,
/// 2026-11-24): Givre offered on both apps — the Apple TV page without the
/// Seerr row —, the remembered tracks, the Seerr request fiche.
@Suite("Nouveautés 2.8.0")
struct WhatsNew280Tests {
    @Test("La 2.8.0 sur iPhone : Givre avec Seerr, langues gardées, mini-fiche")
    func shipped280iOS() {
        let pages = WhatsNewCatalogue.pages(since: ServerVersion(2, 7, 0), upTo: ServerVersion(2, 8, 0), platform: .iOS)
        #expect(pages.map(\.id) == ["christmasFrost", "rememberedTracks", "requestFiche"])
        #expect(pages.map(\.footnoteKey) == ["whatsNew.footnote.seerr", nil, "whatsNew.footnote.seerr"])
    }

    @Test("La 2.8.0 sur Apple TV : Givre sans note Seerr, langues gardées, mini-fiche")
    func shipped280tvOS() {
        let pages = WhatsNewCatalogue.pages(since: ServerVersion(2, 7, 0), upTo: ServerVersion(2, 8, 0), platform: .tvOS)
        #expect(pages.map(\.id) == ["christmasFrostTV", "rememberedTracks", "requestFiche"])
        #expect(pages.map(\.footnoteKey) == [nil, nil, "whatsNew.footnote.seerr"])
    }

    @Test("Les deux pages Givre proposent la saison de Noël", arguments: [WhatsNewPlatform.iOS, .tvOS])
    func givreOffer(platform: WhatsNewPlatform) {
        let first = WhatsNewCatalogue.pages(since: ServerVersion(2, 7, 0), upTo: ServerVersion(2, 8, 0), platform: platform).first
        #expect(first?.offer == .seasonalTheme(id: "christmas"))
        #expect(first?.illustration == .christmasFrost)
    }

    @Test("Dans la saison le 28 novembre : « Activer » change l'app tout de suite, sans annonce")
    func givreInSeasonAtRelease() {
        var paris = Calendar(identifier: .gregorian)
        paris.timeZone = TimeZone(identifier: "Europe/Paris")!
        let release = ISO8601DateFormatter().date(from: "2026-11-28T10:00:00Z")!
        #expect(SeasonalOffer.startsLater(SeasonalThemeCatalogue.christmas, on: release, calendar: paris) == nil)
    }

    @Test("Sans animations, les deux motifs et la scène sont au repos")
    func restIsStill() {
        #expect(MotifMotion.tracks(at: nil).allSatisfy { $0 == MotifMotion.Layer() })
        #expect(MotifMotion.fiche(at: nil) == MotifMotion.Fiche())
        for flake in FrostSceneMotion.flakes { #expect(FrostSceneMotion.fallY(flake, time: nil) == flake.y) }
        #expect(FrostSceneMotion.sway(nil, period: 6, phase: 0) == 0)
        #expect(FrostSceneMotion.twinkle(nil, phase: 1) == 1)
    }

    @Test("Les pistes se posent sur le 1er épisode, puis tombent sur les suivants")
    func tracksOrder() {
        let popped = MotifMotion.tracks(at: 0.2 * MotifMotion.tracksPeriod)
        #expect(popped[0].opacity == 1)
        #expect(popped[1].opacity == 0 && popped[2].opacity == 0)
        #expect(popped[1].dy < 0)
        let landed = MotifMotion.tracks(at: 0.5 * MotifMotion.tracksPeriod)
        #expect(landed[1].opacity == 1 && landed[1].dy == 0)
        #expect(landed[2].opacity > 0)
    }

    @Test("La fiche monte, puis la distribution, puis « Demander » s'enfonce")
    func ficheOrder() {
        let risen = MotifMotion.fiche(at: 0.28 * MotifMotion.fichePeriod)
        #expect(risen.sheet.opacity == 1 && risen.sheet.dy == 0)
        #expect(risen.cast.allSatisfy { $0.opacity == 0 })
        #expect(risen.pill.opacity == 0)
        let pressed = MotifMotion.fiche(at: 0.74 * MotifMotion.fichePeriod)
        #expect(abs(pressed.pill.scale - 0.9) < 0.001)
        #expect(pressed.cast.allSatisfy { $0.opacity == 1 })
    }

    @Test("Un cristal qui tombe reste dans la bande de chute et revient par le haut")
    func flakesWrap() {
        for flake in FrostSceneMotion.flakes {
            for time in [0.0, 3.3, 17.9, 1_000_000.5] {
                let y = FrostSceneMotion.fallY(flake, time: time)
                #expect(y >= FrostSceneMotion.fallTop && y < FrostSceneMotion.fallTop + FrostSceneMotion.fallSpan)
            }
        }
        #expect(FrostSceneMotion.stars.count == 46 && FrostSceneMotion.flakes.count == 30)
    }
}

/// The two MENU offers of « Quoi de neuf » (2.9.0): the « Bibliothèque » hub
/// and « TV ». Their state is read live from the menu, so the rules are pure
/// over a snapshot — and checked against a real store: « Activer » must put
/// « TV » in the bar, « ✓ Activé » must be true.
@Suite("Offres du menu")
struct WhatsNewMenuOfferTests {
    private let hubPage = WhatsNewPage(id: "hub", illustration: .playOn, offer: .libraryHub)
    private let tvPage = WhatsNewPage(id: "tv", illustration: .playOn, offer: .liveTvTab)
    private let plainA = WhatsNewPage(id: "a", illustration: .playOn)
    private let plainB = WhatsNewPage(id: "b", illustration: .playOn, offer: .seasonalTheme(id: "christmas"))

    // swiftlint:disable:next function_parameter_count
    private func snap(sixSlot: Bool = false, mode: MenuConfigStore.Mode = .default,
                      kind: MenuConfigStore.CustomKind = .contentType, hub: Bool = false,
                      available: Bool = true, capped: Bool = false, requested: Bool = false,
                      slotFree: Bool = false, slotFreeWithHub: Bool = false, manager: Bool = false,
                      shown: Bool = false) -> WhatsNewMenuSnapshot {
        WhatsNewMenuSnapshot(isSixSlot: sixSlot, mode: mode, customKind: kind, libraryHub: hub,
                             liveTvAvailable: available, liveTvCapped: capped, liveTvRequested: requested,
                             liveTvSlotFree: slotFree, liveTvSlotFreeWithHub: slotFreeWithHub,
                             liveTvCanManage: manager, liveTvShown: shown)
    }

    /// A signed-in menu on an isolated store, Live TV inputs as given.
    @MainActor
    private func menu(capacity: Int, mode: MenuConfigStore.Mode = .default, hub: Bool = false,
                      available: Bool = true, manager: Bool = false, capped: Bool = false) -> MenuConfigStore {
        let store = MenuConfigStore(capacity: capacity, defaults: .isolatedForTesting())
        store.activate(serverId: "s", knownServerIds: ["s"])
        if mode == .custom { store.setMode(.custom) }
        store.setLibraryHub(hub)
        store.setLiveTvAvailable(available)
        store.setLiveTvCanManage(manager)
        store.setLiveTvCapped(capped)
        return store
    }

    @MainActor
    private func tvShown(_ store: MenuConfigStore) -> Bool {
        store.resolvedTabs.contains { $0.destination == .liveTv }
    }

    // MARK: The hub

    @Test("Fusion : proposée tant qu'elle est éteinte, « ✓ Activé » ensuite")
    func hubPendingThenEnabled() {
        #expect(WhatsNewMenuOffers.state(for: .libraryHub, menu: snap()) == .pending)
        #expect(WhatsNewMenuOffers.state(for: .libraryHub, menu: snap(hub: true)) == .enabled)
        #expect(WhatsNewMenuOffers.state(for: .libraryHub, menu: snap(sixSlot: true)) == .pending)
        #expect(WhatsNewMenuOffers.state(for: .libraryHub, menu: snap(mode: .custom)) == .pending)
    }

    @Test("Menu « par bibliothèque » : pas de page de fusion")
    func hubDroppedInLibraryMode() {
        let library = snap(mode: .custom, kind: .library)
        #expect(WhatsNewMenuOffers.state(for: .libraryHub, menu: library) == nil)
        #expect(WhatsNewMenuOffers.resolving([hubPage, plainA], menu: library) == [plainA])
    }

    // MARK: « TV »

    @Test("Profil à limite d'âge : jamais la page « TV »")
    func tvDroppedWhenCapped() {
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(capped: true)) == nil)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(sixSlot: true, capped: true, manager: true)) == nil)
    }

    /// Owner, 01/12: without Live TV on the server, the « TV » page goes to
    /// whoever can set it up, and to nobody else.
    @Test("Sans TV en direct : la page « TV » ne va qu'à qui peut la configurer")
    func tvWithoutLiveTvIsForManagers() {
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(hub: true, available: false, slotFree: true)) == nil)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(available: false)) == nil)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab,
                                         menu: snap(hub: true, available: false, slotFree: true, manager: true)) == .pending)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(available: false, manager: true))
                == .blocked(noteKey: WhatsNewMenuOffers.fullNoteKey))
        // Asked for already: kept, whoever asks.
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(hub: true, available: false, requested: true, shown: true))
                == .enabled)
    }

    @Test("Apple TV, menu par défaut : « TV » y arrive seule, la page est une annonce")
    func tvAnnouncementOnSixSlotDefault() {
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(sixSlot: true, shown: true)) == .announcement)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(sixSlot: true, mode: .custom, slotFree: true)) == .pending)
    }

    /// Owner, 02/12 (final review M1): Apple TV's default bar shows « TV » only
    /// once the server has Live TV — a request changes nothing there. Without
    /// it the page would announce a tab that does not come: not shown, to a
    /// manager or to an account that asked for « TV » before.
    @Test("Apple TV, menu par défaut, sans TV en direct : pas de page « TV », même pour un administrateur")
    func tvDroppedOnSixSlotDefaultWithoutLiveTv() {
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(sixSlot: true, available: false, manager: true)) == nil)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(sixSlot: true, hub: true, available: false, manager: true))
                == nil)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(sixSlot: true, available: false, requested: true)) == nil)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(sixSlot: true, available: false)) == nil)
        #expect(WhatsNewMenuOffers.resolving([hubPage, tvPage, plainA],
                                             menu: snap(sixSlot: true, available: false, manager: true))
                == [hubPage, plainA])
        // Where « Activer » DOES add the tab, the manager keeps the page:
        // Apple TV's custom menu, the iPhone / iPad bar with the hub (and its
        // « turn the hub on » line without it).
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab,
                                         menu: snap(sixSlot: true, mode: .custom, available: false, slotFree: true, manager: true))
                == .pending)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(hub: true, available: false, slotFree: true, manager: true))
                == .pending)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab,
                                         menu: snap(available: false, slotFreeWithHub: true, manager: true))
                == .pendingWithHub)
        // Live TV on the server: unchanged.
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(sixSlot: true, manager: true, shown: true)) == .announcement)
    }

    @Test("Barre pleine : pas de bouton, la ligne nomme la fusion ou l'éditeur")
    func tvBlockedWhenFull() {
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap()) == .blocked(noteKey: WhatsNewMenuOffers.fullNoteKey))
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(mode: .custom))
                == .blocked(noteKey: WhatsNewMenuOffers.fullNoteKey))
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(mode: .custom, hub: true))
                == .blocked(noteKey: WhatsNewMenuOffers.fullNoteKey))
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(hub: true, slotFree: true)) == .pending)
    }

    /// Owner, 02/12: « TV » cannot enter the bar as it is, but the hub would
    /// free its slot (a default bar without the hub; a « type de contenu »
    /// list with Films AND Séries in the bar) — one button does both.
    @Test("Barre pleine que la fusion libérerait : « Activer et regrouper »")
    func tvOffersMergeWhenTheHubFreesTheSlot() {
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(slotFreeWithHub: true)) == .pendingWithHub)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(mode: .custom, slotFreeWithHub: true))
                == .pendingWithHub)
        // The hub just accepted on the page before: the plain offer.
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(hub: true, slotFree: true, slotFreeWithHub: true))
                == .pending)
        // No merge can free a slot: the « faites de la place » line.
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(mode: .custom))
                == .blocked(noteKey: WhatsNewMenuOffers.fullNoteKey))
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(mode: .custom, kind: .library))
                == .blocked(noteKey: WhatsNewMenuOffers.fullNoteKey))
        // Already there, or room already: never the merge.
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(slotFreeWithHub: true, shown: true)) == .enabled)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(slotFree: true, slotFreeWithHub: true)) == .pending)
        // M1 (batch 1) still wins: Apple TV's default bar without Live TV.
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab,
                                         menu: snap(sixSlot: true, available: false, slotFreeWithHub: true, manager: true))
                == nil)
        // A capped profile, or no Live TV for a non-manager: still no page.
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(capped: true, slotFreeWithHub: true)) == nil)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: snap(available: false, slotFreeWithHub: true)) == nil)
        // The hub page itself is untouched by it.
        #expect(WhatsNewMenuOffers.state(for: .libraryHub, menu: snap(slotFreeWithHub: true)) == .pending)
    }

    @Test("Les pages sans offre de menu ne sont jamais touchées")
    func otherPagesKept() {
        let none = snap(mode: .custom, kind: .library, capped: true)
        #expect(WhatsNewMenuOffers.resolving([plainA, hubPage, tvPage, plainB], menu: none) == [plainA, plainB])
        #expect(WhatsNewMenuOffers.state(for: .seasonalTheme(id: "christmas"), menu: snap()) == nil)
        #expect(WhatsNewMenuOffers.state(for: .appLanguage(code: "de"), menu: snap()) == nil)
    }

    // MARK: Unknown is not absent

    /// The reel opens at launch, before Live TV's first answer, while the
    /// account still reads as « no Live TV, no manager ». The pager keeps the
    /// pages FROZEN and filters them live: the same pages read again once
    /// Live TV answers show the « TV » page.
    @Test("La page « TV » apparaît quand la réponse de la TV en direct arrive")
    func tvPageAppearsOnAnswer() {
        let frozen = [hubPage, tvPage, plainA]
        let atLaunch = snap(available: false)
        #expect(WhatsNewMenuOffers.resolving(frozen, menu: atLaunch) == [hubPage, plainA])
        let answered = snap(available: true)
        #expect(WhatsNewMenuOffers.resolving(frozen, menu: answered) == frozen)
    }

    /// Owner (02/12): unknown is not absent. While a « TV » page is a
    /// candidate, the launch waits — bounded — for Live TV's first answer.
    @Test("Le lancement attend la première réponse de la TV en direct quand une page « TV » est en jeu")
    func launchWaitsForLiveTv() {
        let pages = [hubPage, tvPage]
        #expect(WhatsNewLaunchWait.step(isFirstRun: false, pages: pages, isAuthenticated: true, menuProfileMatches: true,
                                        liveTvStatus: .unknown) == .wait)
        for status in [LiveTvStatus.available, .absent, .capped] {
            #expect(WhatsNewLaunchWait.step(isFirstRun: false, pages: pages, isAuthenticated: true, menuProfileMatches: true,
                                            liveTvStatus: status) == .decide, "\(status)")
        }
        // No « TV » page among the candidates: nothing to wait for.
        #expect(WhatsNewLaunchWait.step(isFirstRun: false, pages: [hubPage, plainA], isAuthenticated: true, menuProfileMatches: true,
                                        liveTvStatus: .unknown) == .decide)
        #expect(WhatsNewLaunchWait.timeout == .seconds(4))
    }

    /// « Qui regarde ? » (tvOS), a sign-in: the reel is decided for the
    /// account on, once its menu is the one loaded — never on another's.
    @Test("Le lancement attend que le menu chargé soit celui du compte choisi")
    func launchWaitsForTheChosenAccountsMenu() {
        #expect(WhatsNewLaunchWait.step(isFirstRun: false, pages: [hubPage], isAuthenticated: true, menuProfileMatches: false,
                                        liveTvStatus: .available) == .wait)
        #expect(WhatsNewLaunchWait.step(isFirstRun: false, pages: [hubPage], isAuthenticated: true, menuProfileMatches: true,
                                        liveTvStatus: .unknown) == .decide)
    }

    /// Signed out — at launch, or by a sign-out / session expiry during the
    /// wait — there is no account: nothing is decided, nothing stamped; the
    /// decision is owed to the sign-in. This is also what closes the empty
    /// reel the re-review found (pages decided against a signed-out menu,
    /// shown under the profile signed into): no decision is ever taken
    /// without the signed-in account's menu.
    @Test("Déconnecté, hors premier lancement : aucune décision, aucun tampon — reportée à la connexion")
    func signedOutDefers() {
        for status in [LiveTvStatus.unknown, .available, .absent] {
            for matches in [false, true] {
                #expect(WhatsNewLaunchWait.step(isFirstRun: false, pages: [hubPage, tvPage], isAuthenticated: false,
                                                menuProfileMatches: matches, liveTvStatus: status) == .defer)
            }
        }
    }

    /// I1 (final review): a first run needs no account. It is decided at
    /// once — a silent stamp — signed out included, so a newcomer who quits
    /// before signing in is not greeted later with every page since 2.1.
    @Test("Un premier lancement tamponne tout de suite, même déconnecté")
    func firstRunStampsAtOnce() {
        for authenticated in [false, true] {
            #expect(WhatsNewLaunchWait.step(isFirstRun: true, pages: [hubPage, tvPage], isAuthenticated: authenticated,
                                            menuProfileMatches: false, liveTvStatus: .unknown) == .decide)
        }
        #expect(WhatsNewPolicy.decide(lastSeenVersion: nil, installed: ServerVersion(2, 9, 0), isFirstRun: true)
                == .stampOnly)
        // Not a first run, signed out: owed to the sign-in.
        #expect(WhatsNewLaunchWait.step(isFirstRun: false, pages: [], isAuthenticated: false, menuProfileMatches: true,
                                        liveTvStatus: .available) == .defer)
    }

    /// I2 (final review): a decided reel polls for a free window — « Qui
    /// regarde ? » sliding out, a sign-in sheet closing — and is owed only
    /// once `presentationGrace` has passed.
    @Test("Une nouveauté décidée attend que la fenêtre se libère, au plus 2 s")
    func decidedReelWaitsForTheWindow() {
        #expect(WhatsNewLaunchWait.presentationStep(mayPresent: true, deadlinePassed: false) == .decide)
        #expect(WhatsNewLaunchWait.presentationStep(mayPresent: true, deadlinePassed: true) == .decide)
        #expect(WhatsNewLaunchWait.presentationStep(mayPresent: false, deadlinePassed: false) == .wait)
        #expect(WhatsNewLaunchWait.presentationStep(mayPresent: false, deadlinePassed: true) == .defer)
        #expect(WhatsNewLaunchWait.presentationGrace == .seconds(2))
    }

    /// N1: a reel decided while a player, another modal or the update alert
    /// is up is not presented over it — owed to the next foreground.
    @Test("Une nouveauté décidée sous un lecteur, une feuille ou l'alerte de mise à jour attend")
    func reelWaitsForAFreeWindow() {
        #expect(WhatsNewLaunchWait.mayPresent(otherPresentationUp: false, updateAlertUp: false))
        #expect(!WhatsNewLaunchWait.mayPresent(otherPresentationUp: true, updateAlertUp: false))
        #expect(!WhatsNewLaunchWait.mayPresent(otherPresentationUp: false, updateAlertUp: true))
    }

    /// m1: the rating request's launch moment is withdrawn only if the reel
    /// is already up, so the wait (plus one poll) must end before it.
    @Test("L'attente finit avant la demande de note du lancement")
    func waitEndsBeforeTheRatingRequest() {
        #expect(WhatsNewLaunchWait.timeout + WhatsNewLaunchWait.pollInterval < ReviewPromptPolicy.afterLaunchDelay)
    }

    /// The case the review found: a « par bibliothèque » menu on a server
    /// WITH Live TV. Once Live TV has answered, the reel shows the « TV »
    /// page; 2.9.0 is no longer stamped silently.
    @Test("Menu « par bibliothèque », serveur avec TV en direct : la page « TV » est montrée")
    func libraryModeWithLiveTvShowsTvPage() {
        let catalogue = [WhatsNewRelease(version: ServerVersion(9, 0, 0), pages: [hubPage, tvPage])]
        let answered = snap(mode: .custom, kind: .library, available: true, slotFree: true)
        let outcome = WhatsNewPolicy.decide(
            lastSeenVersion: "8.0.0", installed: ServerVersion(9, 0, 0), isFirstRun: false, catalogue: catalogue,
            resolve: { WhatsNewMenuOffers.resolving($0, menu: answered) })
        #expect(outcome == .show([tvPage]))
    }

    /// What remains: Live TV did not answer within the wait (offline, a
    /// slow server). The launch then reads what it knows — the one case
    /// where such a reel is still a silent stamp.
    @Test("Seul cas restant : sans réponse à temps, « par bibliothèque » reste un tampon silencieux")
    func timeoutWithoutAnswerStamps() {
        let catalogue = [WhatsNewRelease(version: ServerVersion(9, 0, 0), pages: [hubPage, tvPage])]
        let unanswered = snap(mode: .custom, kind: .library, available: false)
        let outcome = WhatsNewPolicy.decide(
            lastSeenVersion: "8.0.0", installed: ServerVersion(9, 0, 0), isFirstRun: false, catalogue: catalogue,
            resolve: { WhatsNewMenuOffers.resolving($0, menu: unanswered) })
        #expect(outcome == .stampOnly)
    }

    @MainActor @Test("La relecture des Réglages ne survit pas à sa fermeture ni à un changement de session")
    func replayFlagEnds() {
        let nav = SettingsNavCoordinator()
        nav.showsWhatsNewReplay = true
        nav.endWhatsNewReplay()
        #expect(!nav.showsWhatsNewReplay)
        nav.endWhatsNewReplay()
        #expect(!nav.showsWhatsNewReplay)
    }

    @Test("Le pager suit la page affichée par son identifiant, même quand la liste change")
    func pagerAnchorsById() {
        let pages = [hubPage, tvPage, plainA]
        #expect(WhatsNewPager.position(of: "a", in: pages, fallback: 0) == 2)
        #expect(WhatsNewPager.position(of: "a", in: [hubPage, plainA], fallback: 2) == 1)
        #expect(WhatsNewPager.position(of: "tv", in: [hubPage, plainA], fallback: 1) == 1)
        #expect(WhatsNewPager.position(of: "tv", in: [hubPage], fallback: 1) == 0)
        #expect(WhatsNewPager.position(of: nil, in: pages, fallback: 0) == 0)
        #expect(WhatsNewPager.position(of: "x", in: [], fallback: 3) == 0)
    }

    @Test("La ligne « menu plein » et celle de la fusion existent dans chaque langue")
    func blockedNotesLocalized() {
        for code in AppLanguage.supported {
            let bundle = Bundle.localizedBundle(for: code)
            let key = WhatsNewMenuOffers.fullNoteKey
            let text = bundle.localizedString(forKey: key, value: nil, table: nil)
            #expect(text != key, "\(code) \(key)")
            #expect(text.contains("%1$@") && text.contains("%2$@") && text.contains("%3$@"), "\(code) \(key)")
            for key in [WhatsNewMenuOffers.mergeNoteKey, WhatsNewMenuOffers.acceptAndMergeKey] {
                let text = bundle.localizedString(forKey: key, value: nil, table: nil)
                #expect(text != key && !text.contains("%"), "\(code) \(key)")
            }
        }
        // The French the owner wrote.
        let french = Bundle.localizedBundle(for: "fr")
        #expect(french.localizedString(forKey: WhatsNewMenuOffers.acceptAndMergeKey, value: nil, table: nil)
                == "Activer et regrouper")
        #expect(french.localizedString(forKey: WhatsNewMenuOffers.fullNoteKey, value: nil, table: nil)
                == "Le menu est plein : faites de la place dans %1$@ → %2$@ → %3$@.")
    }

    // MARK: Against a real store

    @MainActor @Test("Accepter la fusion en page 1 rend la page « TV » acceptable aussitôt")
    func acceptingHubFreesTvSlot() {
        let store = menu(capacity: 5)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: store.whatsNewSnapshot) == .pendingWithHub)
        store.setLibraryHub(true)
        #expect(WhatsNewMenuOffers.state(for: .libraryHub, menu: store.whatsNewSnapshot) == .enabled)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: store.whatsNewSnapshot) == .pending)
        store.acceptLiveTvOffer()
        #expect(store.resolvedTabs.map(\.id) == ["home", MenuEntry.libraryHubID, MenuEntry.liveTvID, "search", "settings"])
    }

    /// « Non merci » goes through the pager's only route into the menu,
    /// `answerWhatsNewOffer(_:accepted: false)` — and changes nothing, saved
    /// profile included. The same route with « Activer » does.
    @MainActor @Test("« Non merci » ne change rien au menu ; « Activer », par le même chemin, si")
    func declineChangesNothing() {
        let defaults = UserDefaults.isolatedForTesting()
        let store = MenuConfigStore(capacity: 5, defaults: defaults)
        store.activate(serverId: "s", knownServerIds: ["s"])
        store.setLiveTvAvailable(true)
        let before = store.whatsNewSnapshot
        let tabs = store.resolvedTabs
        let saved = defaults.data(forKey: SettingsKey.menuProfiles)
        store.answerWhatsNewOffer(.libraryHub, accepted: false)
        store.answerWhatsNewOffer(.liveTvTab, accepted: false)
        #expect(store.whatsNewSnapshot == before)
        #expect(store.resolvedTabs == tabs)
        #expect(defaults.data(forKey: SettingsKey.menuProfiles) == saved)
        store.answerWhatsNewOffer(.libraryHub, accepted: true)
        #expect(store.libraryHub)
        store.answerWhatsNewOffer(.liveTvTab, accepted: true)
        #expect(tvShown(store))
    }

    @MainActor @Test("Barre par défaut sans fusion, « TV » demandée autrefois : pas de « ✓ Activé »")
    func requestWithoutHubIsNotEnabled() {
        let store = menu(capacity: 5, hub: true)
        store.setLiveTvInBar(true)
        store.setLibraryHub(false)
        #expect(!tvShown(store))
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: store.whatsNewSnapshot) == .pendingWithHub)
    }

    /// « Activer et regrouper », by the pager's only route: the hub AND « TV »
    /// in one answer — the bar goes from the canonical five to Accueil ·
    /// Bibliothèque · TV · Recherche · Réglages.
    @MainActor @Test("« Activer et regrouper » : la fusion et « TV » d'un seul geste")
    func acceptAndMergeInOneStep() {
        let store = menu(capacity: 5)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: store.whatsNewSnapshot) == .pendingWithHub)
        store.answerWhatsNewOffer(.liveTvTab, accepted: true)
        #expect(store.libraryHub)
        #expect(store.resolvedTabs.map(\.id) == ["home", MenuEntry.libraryHubID, MenuEntry.liveTvID, "search", "settings"])
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: store.whatsNewSnapshot) == .enabled)
        #expect(WhatsNewMenuOffers.state(for: .libraryHub, menu: store.whatsNewSnapshot) == .enabled)
    }

    /// M3 (fix round 1): « Activer et regrouper » can never turn the hub on
    /// and leave « TV » out — proved over every content-type arrangement
    /// (each optional entry off in turn, an old « TV » request, Live TV and
    /// the manager right either way), so the store needs no rollback branch.
    @MainActor @Test("« Activer et regrouper » met toujours la fusion ET « TV » — jamais à moitié", arguments: [5, 6])
    func mergeAcceptAlwaysLands(capacity: Int) {
        for mode in [MenuConfigStore.Mode.default, .custom] {
            for available in [false, true] {
                for manager in [false, true] {
                    for requested in [false, true] {
                        for off in [nil, MenuEntry.moviesID, MenuEntry.seriesID, MenuEntry.libraryHubID] {
                            let store = menu(capacity: capacity, mode: mode, available: available, manager: manager)
                            store.setLiveTvInBar(requested)
                            if let off { store.toggle(off) }
                            let label = "\(capacity) \(mode) live:\(available) manager:\(manager) req:\(requested) "
                                + "off:\(off ?? "-")"
                            guard WhatsNewMenuOffers.state(for: .liveTvTab, menu: store.whatsNewSnapshot) == .pendingWithHub
                            else { continue }
                            store.answerWhatsNewOffer(.liveTvTab, accepted: true)
                            #expect(store.libraryHub && tvShown(store), "\(label)")
                        }
                    }
                }
            }
        }
    }

    @MainActor @Test("Menu « type de contenu » plein avec Films et Séries : la fusion lui fait une place")
    func customListMergesToMakeRoom() {
        let store = menu(capacity: 5, mode: .custom)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: store.whatsNewSnapshot) == .pendingWithHub)
        let library = store.libraryEntries
        store.answerWhatsNewOffer(.liveTvTab, accepted: true)
        #expect(store.libraryHub)
        #expect(tvShown(store))
        #expect(store.libraryEntries == library)
        // Séries off: room already — the plain offer, the hub left alone.
        let roomy = menu(capacity: 5, mode: .custom)
        roomy.toggle(MenuEntry.seriesID)
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: roomy.whatsNewSnapshot) == .pending)
        roomy.answerWhatsNewOffer(.liveTvTab, accepted: true)
        #expect(!roomy.libraryHub)
        #expect(tvShown(roomy))
    }

    @MainActor @Test("Menu personnalisé : « Activer » coche « TV » dans la liste active, l'autre intacte")
    func acceptInCustomTicksActiveList() {
        let store = menu(capacity: 5, mode: .custom)
        #expect(store.toggle(MenuEntry.seriesID) == .disabled)
        let library = store.libraryEntries
        #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: store.whatsNewSnapshot) == .pending)
        store.acceptLiveTvOffer()
        #expect(store.contentTypeEntries.contains { $0.id == MenuEntry.liveTvID && $0.enabled })
        #expect(store.libraryEntries == library)
        #expect(tvShown(store))
        store.acceptLiveTvOffer()   // already on: nothing toggles it back off
        #expect(tvShown(store))
    }

    /// The invariant over every arrangement: `.pending` means « Activer » puts
    /// « TV » in the bar, `.enabled` that it is there, `.blocked` that it is
    /// not, `.announcement` only on Apple TV's default bar and with « TV » in
    /// it, `nil` only without Live TV — for a non-manager, or on Apple TV's
    /// default bar, where nothing would bring the tab (M1, owner 02/12);
    /// `.pendingWithHub` that « Activer et regrouper » puts the hub on AND
    /// « TV » in the bar, `.blocked` only in a custom menu.
    @MainActor @Test("« Activer » met « TV » dans la barre, « ✓ Activé » dit vrai", arguments: [5, 6])
    func stateMatchesTheBar(capacity: Int) {
        for mode in [MenuConfigStore.Mode.default, .custom] {
            for hub in [false, true] {
                for available in [false, true] {
                    for manager in [false, true] {
                        for seriesOff in [false, true] where mode == .custom || !seriesOff {
                            let store = menu(capacity: capacity, mode: mode, hub: hub, available: available, manager: manager)
                            if seriesOff { store.toggle(MenuEntry.seriesID) }
                            let label = "\(capacity) \(mode) hub:\(hub) live:\(available) manager:\(manager) seriesOff:\(seriesOff)"
                            switch WhatsNewMenuOffers.state(for: .liveTvTab, menu: store.whatsNewSnapshot) {
                            case .pending?:
                                store.answerWhatsNewOffer(.liveTvTab, accepted: true)
                                #expect(tvShown(store), "\(label)")
                                #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: store.whatsNewSnapshot) == .enabled,
                                        "\(label)")
                            case .pendingWithHub?:
                                // Never on Apple TV (its 6th slot is « TV »'s):
                                // the tvOS footer has no short-label fallback.
                                #expect(capacity == 5 && !hub, "\(label)")
                                store.answerWhatsNewOffer(.liveTvTab, accepted: true)
                                #expect(store.libraryHub && tvShown(store), "\(label)")
                                #expect(WhatsNewMenuOffers.state(for: .liveTvTab, menu: store.whatsNewSnapshot) == .enabled,
                                        "\(label)")
                            case .enabled?:
                                #expect(tvShown(store), "\(label)")
                            case .blocked?:
                                #expect(!tvShown(store), "\(label)")
                                #expect(mode == .custom, "\(label)")
                            case .announcement?:
                                #expect(capacity == 6 && mode == .default, "\(label)")
                                #expect(tvShown(store), "\(label)")
                            case nil:
                                #expect(!available && (!manager || (capacity == 6 && mode == .default)), "\(label)")
                            }
                        }
                    }
                }
            }
        }
    }
}

/// The 2.9.0 reel: the « Bibliothèque » hub and the « TV » tab, each in an
/// iPhone / iPad page and an Apple TV page (the rubriques are chosen
/// differently there), both carrying a menu offer; the two motifs are the
/// owner's variants B (« La barre », « Le nouvel onglet ») of the mock-up
/// « Illustrations Quoi de neuf 2.9 », timings included.
@Suite("Nouveautés 2.9.0")
struct WhatsNew290Tests {
    @Test("La 2.9.0 sur iPhone et iPad : la Bibliothèque, puis l'onglet TV")
    func shipped290iOS() {
        let pages = WhatsNewCatalogue.pages(since: ServerVersion(2, 8, 0), upTo: ServerVersion(2, 9, 0), platform: .iOS)
        #expect(pages.map(\.id) == ["libraryHub", "liveTvTab"])
        #expect(pages.map(\.offer) == [.libraryHub, .liveTvTab])
        #expect(pages.map(\.illustration) == [.libraryHub, .liveTvTab])
    }

    @Test("La 2.9.0 sur Apple TV : ses propres pages, mêmes offres, mêmes dessins")
    func shipped290tvOS() {
        let pages = WhatsNewCatalogue.pages(since: ServerVersion(2, 8, 0), upTo: ServerVersion(2, 9, 0), platform: .tvOS)
        #expect(pages.map(\.id) == ["libraryHubTV", "liveTvTabTV"])
        #expect(pages.map(\.offer) == [.libraryHub, .liveTvTab])
        #expect(pages.map(\.illustration) == [.libraryHub, .liveTvTab])
    }

    @Test("La 2.9.0 ouvre la relecture des Réglages, dans le plafond", arguments: [WhatsNewPlatform.iOS, .tvOS])
    func replayLeadsWith290(platform: WhatsNewPlatform) {
        let all = WhatsNewCatalogue.allPages(platform: platform)
        #expect(all.count <= WhatsNewCatalogue.maxPages)
        #expect(all.prefix(2).map(\.offer) == [.libraryHub, .liveTvTab])
        let release = WhatsNewCatalogue.releases.first { $0.version == ServerVersion(2, 9, 0) }
        #expect(WhatsNewCatalogue.releases.first?.version == ServerVersion(2, 9, 0))
        #expect((release?.pages.filter { $0.platforms.contains(platform) }.count ?? 0) <= WhatsNewCatalogue.maxPages)
    }

    @Test("Sans animations, les deux dessins sont au repos : la place libérée, l'onglet posé")
    func restIsStill() {
        #expect(MotifMotion.hub(at: nil) == MotifMotion.Hub())
        #expect(MotifMotion.drop(at: nil) == MotifMotion.Layer())
    }

    /// The mock-up starts the merge 2.4 s into its 4 s loop (`animation-delay:
    /// -2.4s`): at once the two pills have merged and the freed slot shows.
    @Test("La fusion démarre déjà fondue, puis les deux onglets se rejoignent")
    func hubTimeline() {
        let start = MotifMotion.hub(at: 0.4)                                 // phase 0.7
        #expect(start.left.opacity == 0 && start.right.opacity == 0)
        #expect(start.merged.opacity == 1 && start.ghost.opacity == 1)
        let apart = MotifMotion.hub(at: MotifMotion.hubPeriod * 0.1 + 1.6)   // phase 0.1
        #expect(apart.left.opacity == 1 && apart.left.dx == -7)
        #expect(apart.right.opacity == 1 && apart.right.dx == 17)
        #expect(apart.merged.opacity == 0 && apart.ghost.opacity == 0)
    }

    /// `drop`: 3.6 s, delay -1.6 s, an overshooting cubic-bezier(.3,1.4,.5,1).
    @Test("Le nouvel onglet tombe d'en haut, dépasse un peu et se pose")
    func dropTimeline() {
        let landed = MotifMotion.drop(at: 0)                                  // phase 0.44
        #expect(landed.dy == 0 && landed.opacity == 1)
        let above = MotifMotion.drop(at: MotifMotion.dropPeriod * 0.1 + 2.0)   // phase 0.1
        #expect(above.dy == -22 && above.opacity == 0)
        let overshoot = (0..<100).map { MotifMotion.drop(at: 2.0 + MotifMotion.dropPeriod * (0.15 + 0.23 * Double($0) / 100)) }
        #expect(overshoot.contains { $0.dy > 0 })
        #expect(overshoot.allSatisfy { $0.opacity >= 0 && $0.opacity <= 1 })
    }
}

/// Owner, 02/12: « chaque profil une fois ». The reel stays once per INSTALL;
/// its two menu offers (hub, « TV ») are owed once per ACCOUNT on top.
@Suite("Offres du menu, une fois par profil")
struct WhatsNewAccountOfferTests {
    private let hub = WhatsNewPage(id: "hub", illustration: .playOn, offer: .libraryHub)
    private let tv = WhatsNewPage(id: "tv", illustration: .playOn, offer: .liveTvTab)
    private let plain = WhatsNewPage(id: "plain", illustration: .playOn)
    private let later = WhatsNewPage(id: "later", illustration: .playOn)
    private var catalogue: [WhatsNewRelease] {
        [WhatsNewRelease(version: ServerVersion(9, 0, 0), pages: [hub, tv, plain])]
    }
    private let v9 = ServerVersion(9, 0, 0)

    // swiftlint:disable:next function_parameter_count
    private func decide(lastSeen: String?, account: String?, baseline: String? = nil, installed: ServerVersion? = nil,
                        firstRun: Bool = false, signedIn: Bool = true, tvOwed: Bool = false, known: Bool = true,
                        catalogue: [WhatsNewRelease]? = nil,
                        menu: @escaping ([WhatsNewPage]) -> [WhatsNewPage] = { $0 }) -> WhatsNewAccountOffers.Decision {
        WhatsNewAccountOffers.decide(
            lastSeenVersion: lastSeen, accountStamp: account, baseline: baseline, installed: installed ?? v9,
            isFirstRun: firstRun, isSignedIn: signedIn, liveTvOwed: tvOwed, liveTvKnown: known,
            catalogue: catalogue ?? self.catalogue, platform: .iOS, resolveMenu: menu)
    }

    /// Menus as the pager would read them.
    private func dropping(_ offers: Set<String>) -> ([WhatsNewPage]) -> [WhatsNewPage] {
        { pages in pages.filter { page in !offers.contains(page.id) } }
    }

    /// Fix round 1 (I1), scenario A: a non-manager in a « par bibliothèque »
    /// menu, Live TV answering after the wait. Nothing is shown, the « TV »
    /// offer stays owed; once the status is known it is shown, or settled.
    @Test("Réponse lente, menu « par bibliothèque » : rien, la page « TV » reste due puis vient une fois")
    func slowAnswerLibraryModeKeepsTvOwed() {
        let first = decide(lastSeen: "9.0.0", account: nil, known: false, menu: dropping(["hub", "tv"]))
        #expect(first.pages.isEmpty && first.stampsAccount && first.liveTvStillOwed)
        // Known, present: the page, once — closing it settles the offer.
        let present = decide(lastSeen: "9.0.0", account: "9.0.0", tvOwed: true, menu: dropping(["hub"]))
        #expect(present.pages == [tv] && !present.liveTvStillOwed && !present.stampsAccount)
        // Known, absent for a non-manager: nothing, and settled.
        let absent = decide(lastSeen: "9.0.0", account: "9.0.0", tvOwed: true, menu: dropping(["hub", "tv"]))
        #expect(absent.pages.isEmpty && !absent.liveTvStillOwed)
        // Still unknown: still owed, nothing shown.
        let again = decide(lastSeen: "9.0.0", account: "9.0.0", tvOwed: true, known: false, menu: dropping(["hub"]))
        #expect(again.pages.isEmpty && again.liveTvStillOwed)
    }

    /// Scenario B: an Apple TV manager on the default bar, Live TV unknown at
    /// the deadline: the hub page alone, « TV » still owed; known-absent → M1
    /// (no page) and settled; known-present → the page once.
    @Test("Administrateur Apple TV, statut inconnu : la fusion seule, puis « TV » réglée par la première réponse")
    func unknownStatusShowsHubOnly() {
        let first = decide(lastSeen: "9.0.0", account: nil, known: false, menu: dropping(["tv"]))
        #expect(first.pages == [hub] && first.liveTvStillOwed && first.stampsAccount)
        let absent = decide(lastSeen: "9.0.0", account: "9.0.0", tvOwed: true, menu: dropping(["tv"]))
        #expect(absent.pages.isEmpty && !absent.liveTvStillOwed)
        let present = decide(lastSeen: "9.0.0", account: "9.0.0", tvOwed: true)
        #expect(present.pages == [tv] && !present.liveTvStillOwed)
    }

    @Test("Une réponse connue règle toujours l'offre « TV » due")
    func aKnownAnswerAlwaysSettles() {
        for menu in [dropping([]), dropping(["tv"]), dropping(["hub", "tv"])] {
            #expect(!decide(lastSeen: "9.0.0", account: "9.0.0", tvOwed: true, menu: menu).liveTvStillOwed)
            #expect(!decide(lastSeen: "9.0.0", account: nil, menu: menu).liveTvStillOwed)
        }
        // A known answer at the first decision records nothing owed.
        let firstKnown = decide(lastSeen: "8.0.0", account: nil)
        #expect(firstKnown.pages == [hub, tv, plain] && !firstKnown.liveTvStillOwed)
        // An owed « TV » page is a launch-wait candidate.
        #expect(WhatsNewAccountOffers.owedPages(accountStamp: "9.0.0", baseline: nil, installed: v9, liveTvOwed: true,
                                                catalogue: catalogue, platform: .iOS) == [tv])
    }

    /// Fix round 2: the FIRST profile too. On a 2.8 → 2.9 upgrade the « TV »
    /// page is the install reel's own; decided against an unknown Live TV
    /// status it is held back and owed to that account — the install stamp
    /// still moves (the reel is not replayed), the hub page is never shown
    /// twice.
    @Test("Premier profil, réponse lente, « par bibliothèque » : tampon de l'installation, « TV » due")
    func firstProfileSlowAnswerLibraryMode() {
        let first = decide(lastSeen: "8.0.0", account: nil, known: false, menu: dropping(["hub", "tv"]))
        // The reel keeps its menu pages unresolved (the pager reads the menu
        // live): the hub page is in it, hidden by this menu; « TV » is not.
        #expect(first.pages == [hub, plain] && first.stampsInstall && first.stampsAccount && first.liveTvStillOwed)
        // A reel of menu pages alone: nothing shown, still owed.
        let onlyOffers = [WhatsNewRelease(version: ServerVersion(9, 0, 0), pages: [hub, tv])]
        let silent = decide(lastSeen: "8.0.0", account: nil, known: false, catalogue: onlyOffers,
                            menu: dropping(["hub", "tv"]))
        #expect(silent.pages.isEmpty && silent.stampsInstall && silent.liveTvStillOwed)
        // Next decision, the answer known: the « TV » page alone, once.
        let next = decide(lastSeen: "9.0.0", account: "9.0.0", tvOwed: true, catalogue: onlyOffers,
                          menu: dropping(["hub"]))
        #expect(next.pages == [tv] && !next.liveTvStillOwed && !next.stampsInstall)
    }

    @Test("Premier profil, administrateur Apple TV, statut inconnu : la fusion seule, « TV » réglée ensuite")
    func firstProfileUnknownShowsHubOnly() {
        let onlyOffers = [WhatsNewRelease(version: ServerVersion(9, 0, 0), pages: [hub, tv])]
        let first = decide(lastSeen: "8.0.0", account: nil, known: false, catalogue: onlyOffers, menu: dropping(["tv"]))
        #expect(first.pages == [hub] && first.stampsInstall && first.liveTvStillOwed)
        // Known absent: M1, no page, settled. Known present: the page once.
        let absent = decide(lastSeen: "9.0.0", account: "9.0.0", tvOwed: true, catalogue: onlyOffers,
                            menu: dropping(["tv"]))
        #expect(absent.pages.isEmpty && !absent.liveTvStillOwed)
        let present = decide(lastSeen: "9.0.0", account: "9.0.0", tvOwed: true, catalogue: onlyOffers)
        #expect(present.pages == [tv] && !present.liveTvStillOwed)
        // Signed out there is no account to owe it to.
        #expect(!decide(lastSeen: "8.0.0", account: nil, signedIn: false, known: false, catalogue: onlyOffers)
            .liveTvStillOwed)
    }

    /// M6: the rating invitation belongs to the full install reel only.
    @Test("« Noter JellyGlass » : la bobine de l'installation, jamais la bobine courte d'un profil")
    func ratingOnlyOnTheInstallReel() {
        #expect(decide(lastSeen: "8.0.0", account: nil).offersRating)
        #expect(!decide(lastSeen: "9.0.0", account: nil).offersRating)
        #expect(!decide(lastSeen: "9.0.0", account: "9.0.0", tvOwed: true).offersRating)
    }

    @Test("Premier profil d'une installation mise à jour : la bobine entière, deux tampons")
    func firstProfileGetsTheWholeReel() {
        let decision = decide(lastSeen: "8.0.0", account: nil)
        #expect(decision.pages == [hub, tv, plain])
        #expect(decision.stampsInstall && decision.stampsAccount && !decision.setsBaseline)
    }

    @Test("Profil suivant, installation déjà tamponnée : les seules pages d'offre")
    func nextProfileGetsTheOffersOnly() {
        let decision = decide(lastSeen: "9.0.0", account: nil)
        #expect(decision.pages == [hub, tv])
        #expect(!decision.stampsInstall && decision.stampsAccount)
        // A profile that has seen them: nothing, and its stamp left alone.
        let seen = decide(lastSeen: "9.0.0", account: "9.0.0")
        #expect(seen.pages.isEmpty && !seen.stampsAccount)
        // A downgrade never lowers an account's stamp.
        #expect(!decide(lastSeen: "10.0.0", account: "10.0.0").stampsAccount)
    }

    @Test("Aucune offre applicable à ce menu : rien n'est montré, le compte est tamponné")
    func noApplicableOfferStampsSilently() {
        let decision = decide(lastSeen: "9.0.0", account: nil, menu: { $0.filter { $0.offer != .libraryHub && $0.offer != .liveTvTab } })
        #expect(decision.pages.isEmpty)
        #expect(decision.stampsAccount && !decision.stampsInstall)
        // Only « TV » left (« par bibliothèque »): the short reel is that page.
        let tvOnly = decide(lastSeen: "9.0.0", account: nil, menu: { $0.filter { $0.offer != .libraryHub } })
        #expect(tvOnly.pages == [hub, tv])
    }

    /// Ruling: an install whose FIRST run is at ≥ 2.9.0 never showed the
    /// reel — its accounts get no offer page either.
    @Test("Premier lancement : tampon silencieux et ligne de base, ses comptes n'ont pas d'offres")
    func firstRunSetsTheBaseline() {
        let first = decide(lastSeen: nil, account: nil, firstRun: true, signedIn: false)
        #expect(first.pages.isEmpty && first.stampsInstall && first.setsBaseline && !first.stampsAccount)
        #expect(decide(lastSeen: "9.0.0", account: nil, baseline: "9.0.0").pages.isEmpty)
    }

    /// The trap the review named: a LATER release's reel must not stamp a
    /// profile that never saw the 2.9.0 offers — they ride along, after it.
    @Test("Une version suivante n'efface pas les offres dues à un profil")
    func laterReleaseCarriesTheOwedOffers() {
        let catalogue = self.catalogue + [WhatsNewRelease(version: ServerVersion(10, 0, 0), pages: [later])]
        let decision = decide(lastSeen: "9.0.0", account: nil, installed: ServerVersion(10, 0, 0), catalogue: catalogue)
        #expect(decision.pages == [later, hub, tv])
        #expect(decision.stampsInstall && decision.stampsAccount)
        // The profile that saw them at 9.0.0 gets the new page alone.
        #expect(decide(lastSeen: "9.0.0", account: "9.0.0", installed: ServerVersion(10, 0, 0), catalogue: catalogue).pages
                == [later])
    }

    @Test("Les pages dues au compte sont aussi celles que l'attente du lancement regarde")
    func owedPagesAreCandidates() {
        #expect(WhatsNewAccountOffers.owedPages(accountStamp: nil, baseline: nil, installed: v9, catalogue: catalogue,
                                                platform: .iOS) == [hub, tv])
        #expect(WhatsNewAccountOffers.owedPages(accountStamp: "9.0.0", baseline: nil, installed: v9, catalogue: catalogue,
                                                platform: .iOS).isEmpty)
        #expect(WhatsNewAccountOffers.owedPages(accountStamp: nil, baseline: "9.0.0", installed: v9, catalogue: catalogue,
                                                platform: .iOS).isEmpty)
        // A downgrade replays nothing.
        #expect(WhatsNewAccountOffers.owedPages(accountStamp: "10.0.0", baseline: nil, installed: v9, catalogue: catalogue,
                                                platform: .iOS).isEmpty)
    }

    @Test("Les tampons de compte sont rangés par compte, sur des réglages isolés")
    func stampsArePerAccount() {
        let defaults = UserDefaults.isolatedForTesting()
        #expect(WhatsNewAccountOffers.stamp(for: "a", in: defaults) == nil)
        WhatsNewAccountOffers.setStamp("9.0.0", for: "a", in: defaults)
        #expect(WhatsNewAccountOffers.stamp(for: "a", in: defaults) == "9.0.0")
        #expect(WhatsNewAccountOffers.stamp(for: "b", in: defaults) == nil)
        WhatsNewAccountOffers.setBaselineIfAbsent("9.0.0", in: defaults)
        WhatsNewAccountOffers.setBaselineIfAbsent("10.0.0", in: defaults)
        #expect(WhatsNewAccountOffers.baseline(in: defaults) == "9.0.0")
        #expect(!WhatsNewAccountOffers.liveTvOwed(for: "a", in: defaults))
        WhatsNewAccountOffers.setLiveTvOwed(true, for: "a", in: defaults)
        #expect(WhatsNewAccountOffers.liveTvOwed(for: "a", in: defaults))
        #expect(!WhatsNewAccountOffers.liveTvOwed(for: "b", in: defaults))
        WhatsNewAccountOffers.setLiveTvOwed(false, for: "a", in: defaults)
        #expect(!WhatsNewAccountOffers.liveTvOwed(for: "a", in: defaults))
        // A forgotten account leaves nothing behind; the others stay.
        WhatsNewAccountOffers.setStamp("9.0.0", for: "b", in: defaults)
        WhatsNewAccountOffers.setLiveTvOwed(true, for: "a", in: defaults)
        WhatsNewAccountOffers.forget("a", in: defaults)
        #expect(WhatsNewAccountOffers.stamp(for: "a", in: defaults) == nil)
        #expect(!WhatsNewAccountOffers.liveTvOwed(for: "a", in: defaults))
        #expect(WhatsNewAccountOffers.stamp(for: "b", in: defaults) == "9.0.0")
    }
}

/// Ce que l'illustration d'une page devient quand la page manque de place
/// (iPhone / iPad). Mesuré le 15/12 sur l'iPhone 17 Pro, en français, à la
/// taille de texte par défaut : la page « Noël sous le givre » rejouée depuis
/// Réglages, thème accepté (« ✓ Activé » sous les dates), avait 175,7 pt pour
/// une scène de 188,9 pt — et perdait la scène entière pour 13 pt.
@Suite("Illustration qui cède la place")
struct WhatsNewIllustrationFitTests {

    @Test("Une illustration qui tient garde sa taille")
    func fitsKeepsItsHeight() {
        for kind in WhatsNewIllustration.allCases {
            #expect(kind.fittedHeight(natural: 132, room: 132) == 132)
            #expect(kind.fittedHeight(natural: 132, room: 400) == 132)
        }
    }

    @Test("Une scène de saison rétrécit à la place qui reste plutôt que de disparaître")
    func sceneShrinksToTheRoomLeft() {
        #expect(WhatsNewIllustration.christmasFrost.fittedHeight(natural: 188.9, room: 175.7) == 175.7)
        #expect(WhatsNewIllustration.halloweenNight.fittedHeight(natural: 188.9, room: 175.7) == 175.7)
    }

    @Test("Trop petite, la scène cède la place comme les autres")
    func sceneGivesWayBelowItsFloor() {
        let natural: CGFloat = 200
        let floor = natural * WhatsNewIllustration.sceneMinimumScale
        #expect(WhatsNewIllustration.christmasFrost.fittedHeight(natural: natural, room: floor) == floor)
        #expect(WhatsNewIllustration.christmasFrost.fittedHeight(natural: natural, room: floor - 1) == nil)
        #expect(WhatsNewIllustration.christmasFrost.fittedHeight(natural: natural, room: -20) == nil)
    }

    @Test("Un motif ou la scène du Duo ne rétrécit pas : il cède la place (D2 inchangé)")
    func motifsStillGiveWay() {
        let scenes: Set<WhatsNewIllustration> = [.halloweenNight, .christmasFrost]
        for kind in WhatsNewIllustration.allCases where !scenes.contains(kind) {
            #expect(kind.fittedHeight(natural: 132, room: 131) == nil)
        }
        #expect(WhatsNewIllustration.allCases.filter(\.isSeasonScene) == [.halloweenNight, .christmasFrost])
    }
}

/// Comment la page pose l'illustration : à sa taille, rétrécie (une scène de
/// saison) ou absente. UNE seule forme pour « montrée » (`height` à `nil` =
/// sa taille) : la page la dessine dans une seule branche, pour que passer de
/// la taille pleine à la taille réduite ne recrée pas la scène.
@Suite("Pose de l'illustration")
struct WhatsNewIllustrationLayoutTests {

    @Test("Qui tient : à sa taille")
    func fitsIsNatural() {
        let fit = WhatsNewIllustrationFit(kind: .christmasFrost, natural: 188.9, room: 200)
        #expect(fit == .natural)
        #expect(fit.isShown)
        #expect(fit.height == nil)
    }

    @Test("Une scène entre le plancher et sa taille : rétrécie à la place qui reste")
    func sceneBetweenFloorAndNaturalIsShrunk() {
        let fit = WhatsNewIllustrationFit(kind: .christmasFrost, natural: 188.9, room: 175.7)
        #expect(fit == .shrunk(175.7))
        #expect(fit.isShown)
        #expect(fit.height == 175.7)
        #expect(WhatsNewIllustrationFit(kind: .halloweenNight, natural: 200, room: 150) == .shrunk(150))
    }

    @Test("Une scène sous le plancher : absente")
    func sceneUnderFloorIsHidden() {
        let fit = WhatsNewIllustrationFit(kind: .christmasFrost, natural: 200, room: 149)
        #expect(fit == .hidden)
        #expect(!fit.isShown)
    }

    @Test("Un motif ou le Duo : à sa taille ou absent, jamais rétréci")
    func otherKindsNeverShrink() {
        for kind in WhatsNewIllustration.allCases where !kind.isSeasonScene {
            #expect(WhatsNewIllustrationFit(kind: kind, natural: 132, room: 132) == .natural)
            #expect(WhatsNewIllustrationFit(kind: kind, natural: 132, room: 131) == .hidden)
        }
    }
}
