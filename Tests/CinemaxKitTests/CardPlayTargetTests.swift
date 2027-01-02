import Testing
import Foundation
import JellyfinAPI
import CinemaxKit
@testable import Cinemax

@Suite("CardPlayTarget")
struct CardPlayTargetTests {

    private func makeEpisode(id: String, name: String, positionTicks: Int, isPlayed: Bool) -> BaseItemDto {
        var ep = BaseItemDto()
        ep.id = id
        ep.name = name
        var data = UserItemDataDto(key: "test")
        data.playbackPositionTicks = positionTicks
        data.isPlayed = isPlayed
        ep.userData = data
        return ep
    }

    // MARK: - Film / épisode : tout est local, aucun appel réseau

    @Test("Film à demi vu : reprise appliquée, sans appel réseau")
    func movieWithResume() async {
        let api = MockAPIClient()
        let target = await CardPlayTargetResolver.resolve(
            itemId: "m1", type: .movie, title: "Film",
            positionTicks: 6_000_000_000,
            api: api, userId: "u1"
        )
        #expect(target.itemId == "m1")
        #expect(target.title == "Film")
        #expect(target.startSeconds == 600)
        #expect(api.getNextUpCallCount == 0)
    }

    /// Jellyfin remet la position à zéro dès qu'il marque un titre vu (fin de
    /// lecture, `/UserPlayedItems`) : une position sur un titre vu est un
    /// revisionnage interrompu, et elle reprend.
    @Test("Film déjà vu revu en partie : la reprise s'applique")
    func moviePlayedWithPositionResumes() async {
        let api = MockAPIClient()
        let target = await CardPlayTargetResolver.resolve(
            itemId: "m1", type: .movie, title: "Film",
            positionTicks: 6_000_000_000,
            api: api, userId: "u1"
        )
        #expect(target.startSeconds == 600)
    }

    /// Le cas mesuré le 2026-10-05 : Arrow S02E11, vu en entier, relancé puis
    /// arrêté à 36:33 — Jellyfin le range dans « Reprendre » avec sa barre, et
    /// la carte repartait de 0:00.
    @Test("Épisode vu, relancé et arrêté à 36:33 : la carte reprend à 36:33")
    func measuredRewatchResumes() async {
        let api = MockAPIClient()
        let target = await CardPlayTargetResolver.resolve(
            itemId: "b69daaa0670d6930140f183376a7a943", type: .episode, title: "Le masque tombe",
            positionTicks: 21_936_880_000,
            api: api, userId: "u1"
        )
        #expect(target.startSeconds == 2193.688)
        #expect(CardPlayTargetResolver.resumeSeconds(positionTicks: 21_936_880_000) == 2193.688)
    }

    @Test("Film jamais lancé : aucune reprise, aucun appel réseau")
    func movieWithoutResume() async {
        let api = MockAPIClient()
        let target = await CardPlayTargetResolver.resolve(
            itemId: "m1", type: .movie, title: "Film",
            positionTicks: 0,
            api: api, userId: "u1"
        )
        #expect(target.startSeconds == nil)
        #expect(api.getNextUpCallCount == 0)
    }

    @Test("Épisode à demi vu : reprise locale, aucun appel réseau")
    func episodeWithResume() async {
        let api = MockAPIClient()
        let target = await CardPlayTargetResolver.resolve(
            itemId: "e1", type: .episode, title: "S01E03",
            positionTicks: 3_000_000_000,
            api: api, userId: "u1"
        )
        #expect(target.itemId == "e1")
        #expect(target.startSeconds == 300)
        #expect(api.getNextUpCallCount == 0)
    }

    // MARK: - Série : un getNextUp, et seulement pour l'offset

    @Test("Série : cible l'épisode next-up et hérite de sa position")
    func seriesResolvesNextUp() async {
        let api = MockAPIClient()
        api.stubbedNextUp = makeEpisode(id: "e7", name: "Épisode 7", positionTicks: 1_200_000_000, isPlayed: false)
        let target = await CardPlayTargetResolver.resolve(
            itemId: "s1", type: .series, title: "Ma série",
            positionTicks: 0,
            api: api, userId: "u1"
        )
        #expect(target.itemId == "e7")
        #expect(target.title == "Épisode 7")
        #expect(target.startSeconds == 120)
        #expect(api.getNextUpCallCount == 1)
    }

    @Test("Série dont le next-up est vu mais entamé : on cible l'épisode, avec reprise")
    func seriesNextUpPlayed() async {
        let api = MockAPIClient()
        api.stubbedNextUp = makeEpisode(id: "e7", name: "Épisode 7", positionTicks: 1_200_000_000, isPlayed: true)
        let target = await CardPlayTargetResolver.resolve(
            itemId: "s1", type: .series, title: "Ma série",
            positionTicks: 0,
            api: api, userId: "u1"
        )
        #expect(target.itemId == "e7")
        #expect(target.startSeconds == 120)
    }

    @Test("Série sans next-up : on retombe sur l'id de série, getPlaybackInfo tranchera")
    func seriesWithoutNextUp() async {
        let api = MockAPIClient()
        api.stubbedNextUp = nil
        let target = await CardPlayTargetResolver.resolve(
            itemId: "s1", type: .series, title: "Ma série",
            positionTicks: 0,
            api: api, userId: "u1"
        )
        #expect(target.itemId == "s1")
        #expect(target.title == "Ma série")
        #expect(target.startSeconds == nil)
    }

    @Test("Série dont le sondage next-up échoue : dégrade sans jeter")
    func seriesNextUpThrows() async {
        let api = MockAPIClient()
        api.nextUpShouldThrow = true
        let target = await CardPlayTargetResolver.resolve(
            itemId: "s1", type: .series, title: "Ma série",
            positionTicks: 0,
            api: api, userId: "u1"
        )
        #expect(target.itemId == "s1")
        #expect(target.startSeconds == nil)
    }

    // MARK: - Série : sondage lent (course contre le délai)

    @Test("Série dont le sondage next-up est trop lent : dégrade au délai, sans attendre la réponse")
    func seriesNextUpTimesOut() async {
        let api = MockAPIClient()
        // Slower than the (short, test-only) probe deadline below, but the
        // mock still eventually resolves — proving the resolver returns on
        // the deadline rather than waiting for this to complete.
        api.nextUpDelay = .milliseconds(300)
        api.stubbedNextUp = makeEpisode(id: "e7", name: "Épisode 7", positionTicks: 1_200_000_000, isPlayed: false)
        let target = await CardPlayTargetResolver.resolve(
            itemId: "s1", type: .series, title: "Ma série",
            positionTicks: 0,
            api: api, userId: "u1",
            probeDeadline: .milliseconds(50)
        )
        #expect(target.itemId == "s1")
        #expect(target.title == "Ma série")
        #expect(target.startSeconds == nil)
    }

    /// The assertion the test above was missing, and without which it could not
    /// fail: it only ever checked the *result*, which is identical whether the
    /// resolver returns on the deadline or waits out the probe. It waited.
    ///
    /// `withTaskGroup` awaits every remaining child after its body returns, so
    /// `group.next()` + `cancelAll()` produced the deadline's *decision*
    /// immediately but only *returned* once the probe had finished — and
    /// `MockAPIClient.getNextUp` sleeps with `try? await Task.sleep`, which
    /// swallows `CancellationError`, so it slept its full 300 ms regardless of
    /// the cancel. The documented "raced against a 1.5 s deadline" was therefore
    /// advisory. Real-world exposure was limited only because URLSession
    /// cancellation is prompt; one non-cancellable await under `getNextUp` would
    /// have restored the 30 s client timeout to a path with, by its own comment,
    /// no loading affordance.
    @Test("Le délai est réellement appliqué : la résolution rend la main sans attendre le sondage")
    func seriesNextUpDeadlineIsEnforced() async {
        let api = MockAPIClient()
        api.nextUpDelay = .seconds(3)
        api.stubbedNextUp = makeEpisode(id: "e7", name: "Épisode 7", positionTicks: 1_200_000_000, isPlayed: false)

        let clock = ContinuousClock()
        let elapsed = await clock.measure {
            let target = await CardPlayTargetResolver.resolve(
                itemId: "s1", type: .series, title: "Ma série",
                positionTicks: 0,
                api: api, userId: "u1",
                probeDeadline: .milliseconds(50)
            )
            #expect(target.itemId == "s1")
            #expect(target.startSeconds == nil)
        }

        // Generous against CI scheduling noise while still an order of magnitude
        // below the 3 s probe: this fails outright if the probe is awaited.
        #expect(elapsed < .milliseconds(1000))
    }

    /// The probe must NOT be cancelled when the deadline wins. `getNextUp`
    /// populates the 10 s `nextup-` cache only after its response lands, so
    /// cancelling it discarded exactly what would make the next tap on the same
    /// card fast — turning a one-off timeout into a repeated one, in the
    /// situation where the resume offset is most wanted.
    @Test("Le sondage perdant continue en fond pour réchauffer le cache next-up")
    func losingProbeStillCompletes() async {
        let api = MockAPIClient()
        api.nextUpDelay = .milliseconds(100)
        api.stubbedNextUp = makeEpisode(id: "e7", name: "Épisode 7", positionTicks: 1_200_000_000, isPlayed: false)

        _ = await CardPlayTargetResolver.resolve(
            itemId: "s1", type: .series, title: "Ma série",
            positionTicks: 0,
            api: api, userId: "u1",
            probeDeadline: .milliseconds(10)
        )
        // Wait (bounded) for the detached probe to finish past its 100 ms delay.
        // Asserting the call count straight away would be a flake: with a 10 ms
        // deadline the resolver can return before the probe task has even been
        // scheduled.
        await eventually { api.getNextUpCompletedCount >= 1 }
        #expect(api.getNextUpCallCount == 1)
        // The point of the test: cancelled, this would still be 0.
        #expect(api.getNextUpCompletedCount == 1)
    }
}

/// Recette 2026-10-08, M2-15 : un titre à deux versions repris depuis une carte
/// ouvrait la 4K classée première à la position du 1080p, y rapportait sa
/// progression, et Sintel sortait de « Reprendre » après une relance.
@Suite("Source ouverte par une reprise")
struct ResumeSourceTests {
    @Test("Une reprise sans version choisie ouvre la source de l'élément")
    func resumeOpensTheItemsOwnSource() {
        #expect(CardPlayTargetResolver.sourceToOpen(itemId: "sintel", explicitSourceId: nil, startTime: 487) == "sintel")
    }

    @Test("Une version choisie l'emporte toujours")
    func explicitVersionWins() {
        #expect(CardPlayTargetResolver.sourceToOpen(itemId: "sintel", explicitSourceId: "4k", startTime: 487) == "4k")
        #expect(CardPlayTargetResolver.sourceToOpen(itemId: "sintel", explicitSourceId: "4k", startTime: nil) == "4k")
    }

    @Test("Un départ à 0 laisse le choix au classement")
    func startFromZeroLeavesTheRankedPick() {
        #expect(CardPlayTargetResolver.sourceToOpen(itemId: "sintel", explicitSourceId: nil, startTime: nil) == nil)
        #expect(CardPlayTargetResolver.sourceToOpen(itemId: "sintel", explicitSourceId: nil, startTime: 0) == nil)
    }
}

@Suite("Carte ouverte sur un autre appareil")
@MainActor
struct CardHandOffTests {
    @Test("Lecture / Reprendre part de l'autre appareil et l'arrête")
    func playTakesOver() {
        var stopped = 0
        let handOff = CardHandOff(startSeconds: { 742 }, onStart: { stopped += 1 })
        let opening = CardHandOff.opening(fromStart: false, ownStart: 60, handOff: handOff)
        #expect(opening.startTime == 742)
        #expect(stopped == 0, "seulement une fois la lecture partie ici")
        opening.onStart?()
        #expect(stopped == 1)
    }

    @Test("Sans position rapportée, la sienne ; l'autre appareil est quand même arrêté")
    func unknownPositionFallsBack() {
        let handOff = CardHandOff(startSeconds: { nil }, onStart: {})
        let opening = CardHandOff.opening(fromStart: false, ownStart: 60, handOff: handOff)
        #expect(opening.startTime == 60)
        #expect(opening.onStart != nil)
    }

    @Test("Depuis le début part de 0 et laisse l'autre appareil")
    func fromStartStaysAtZero() {
        let handOff = CardHandOff(startSeconds: { 742 }, onStart: {})
        let opening = CardHandOff.opening(fromStart: true, ownStart: 60, handOff: handOff)
        #expect(opening.startTime == nil)
        #expect(opening.onStart == nil)
    }

    @Test("Rien ailleurs : la carte garde sa propre reprise")
    func nothingElsewhere() {
        let opening = CardHandOff.opening(fromStart: false, ownStart: 60, handOff: nil)
        #expect(opening.startTime == 60)
        #expect(opening.onStart == nil)
    }
}

@Suite("Lecture depuis une carte, bouton Lecture/Pause")
struct CardRemoteStartTests {
    private let start = CardRemoteStart(itemId: "a", playersEnded: 3, at: .now)

    @Test("Un second appui sur la même carte est la même lecture, tant que rien ne s'est fermé")
    func secondPressIsTheSameStart() {
        #expect(start.covers(itemId: "a", playersEnded: 3, at: start.at))
        #expect(start.covers(itemId: "a", playersEnded: 3, at: start.at + .seconds(9)))
    }

    @Test("Une autre carte, un lecteur fermé ou une attente trop longue repartent")
    func aNewPressStartsOver() {
        #expect(!start.covers(itemId: "b", playersEnded: 3, at: start.at))
        #expect(!start.covers(itemId: "a", playersEnded: 4, at: start.at))
        #expect(!start.covers(itemId: "a", playersEnded: 3, at: start.at + CardRemoteStart.patience))
    }

    #if os(tvOS)
    /// What a card still resolving compares before it opens a player.
    @Test("Toute lecture demandée ailleurs se voit, avant même que son lecteur s'ouvre")
    @MainActor
    func anotherPlaybackIsNoticed() {
        let coordinator = VideoPlayerCoordinator()
        coordinator.localizationManager = LocalizationManager()
        let before = coordinator.currentGeneration
        // Signed out: `play` stops before any request.
        coordinator.play(itemId: "b", title: "B", using: .forTesting(api: MockAPIClient(), userId: nil))
        #expect(coordinator.currentGeneration != before)
    }

    /// « Lire sur… » received, its fiche waiting for the series' episodes, and
    /// the person presses « Lecture » themselves.
    @Test("Une lecture lancée à la main éteint la demande reçue qui attendait encore")
    @MainActor
    func playingByHandDropsTheRequest() {
        let coordinator = VideoPlayerCoordinator()
        coordinator.localizationManager = LocalizationManager()
        let appState = AppState.forTesting(api: MockAPIClient(), userId: nil)
        appState.pendingIntentPlaybackItemId = "series"
        appState.pendingIntentPlaybackStartTicks = 500
        coordinator.play(itemId: "b", title: "B", using: appState)
        #expect(appState.pendingIntentPlaybackItemId == nil)
        #expect(appState.pendingIntentPlaybackStartTicks == nil)
    }

    /// Menu, or another tab, while « Lecture » waits for a silent server.
    @Test("Une ouverture abandonnée : ni lecteur, ni message, et la session négociée est rendue")
    @MainActor
    func givenUpOpening() async {
        let api = MockAPIClient()
        let gate = TestLatch()
        api.playbackInfoGate = gate
        let coordinator = VideoPlayerCoordinator()
        coordinator.localizationManager = LocalizationManager()
        coordinator.play(itemId: "a", title: "A", using: .forTesting(api: api, userId: "u"))
        let pressed = coordinator.currentGeneration
        #expect(coordinator.opening == pressed)
        #expect(await eventually { api.playbackInfoCallCount == 1 && coordinator.slowOpening == pressed })
        let failures = coordinator.playbackFailures

        coordinator.cancelOpening()
        #expect(coordinator.opening == nil && coordinator.slowOpening == nil)
        #expect(coordinator.currentGeneration != pressed)
        #expect(coordinator.playbackFailures == failures + 1, "a host waiting for the player is told")

        gate.open()
        await coordinator.openingEnded()
        #expect(await eventually { api.stoppedEncodings == ["session1"] })
        #expect(coordinator.playerDismissals == 0)

        // Nothing on its way: nothing to give up.
        coordinator.cancelOpening()
        #expect(coordinator.playbackFailures == failures + 1)
    }

    /// Menu before a card knows what it plays: a series asks for its next
    /// episode first, and no `play()` has run yet.
    @Test("Une carte qui cherche encore quoi lire s'abandonne aussi, dès l'appui")
    @MainActor
    func givenUpWhileResolving() {
        let coordinator = VideoPlayerCoordinator()
        let before = coordinator.currentGeneration
        let first = coordinator.beginResolving()
        #expect(coordinator.isOpening, "Menu is ours from the press on")
        coordinator.cancelOpening()
        #expect(coordinator.currentGeneration != before, "what `CardPlayback.start` compares")
        #expect(!coordinator.isOpening, "the next Menu goes back")
        #expect(coordinator.playbackFailures == 0, "no playback was asked for")

        // The one given up lands late: the card pressed since is untouched.
        let second = coordinator.beginResolving()
        coordinator.endResolving(first)
        #expect(coordinator.isOpening)
        coordinator.endResolving(second)
        #expect(!coordinator.isOpening)

        // Nothing on its way: a player on screen keeps its generation.
        let idle = coordinator.currentGeneration
        coordinator.cancelOpening()
        #expect(coordinator.currentGeneration == idle)
    }

    @Test("La lecture demandée prend le relais de la recherche")
    @MainActor
    func playEndsResolving() {
        let coordinator = VideoPlayerCoordinator()
        coordinator.localizationManager = LocalizationManager()
        _ = coordinator.beginResolving()
        coordinator.play(itemId: "a", title: "A", using: .forTesting(api: MockAPIClient(), userId: nil))
        #expect(coordinator.resolving == nil && coordinator.opening != nil)
    }
    #endif
}

#if os(tvOS)
/// The veil on the card whose player is on its way (`CardActionPresenter.opening`).
@Suite("Carte en cours d'ouverture")
@MainActor
struct CardOpeningTests {
    /// A player whose opening ends when the test says so.
    private final class Player: CardPlayerOpening {
        private(set) var currentGeneration: UInt = 0
        var playersEnded = 0
        private(set) var plays = 0
        var latch = TestLatch()

        func play() {
            plays += 1
            currentGeneration &+= 1
        }
        func openingEnded() async { await latch.wait() }
    }

    private let player = Player()
    private let presenter = CardActionPresenter()
    /// Held: the 0.4 s have not passed. Opened: they have.
    private let delay = TestLatch()

    init() {
        presenter.wait = { [delay] _ in await delay.wait() }
    }

    private func press(_ item: String = "a", card: String = "rail/a", resolving: TestLatch? = nil) {
        presenter.startFromRemote(itemId: item, card: card, player: player) { [player] in
            await resolving?.wait()
            guard !Task.isCancelled else { return false }
            player.play()
            return true
        }
    }

    private func isOpening(_ card: String = "rail/a") -> Bool { presenter.isOpening(card, player: player) }

    @Test("Un serveur rapide ne montre rien")
    func fastServer() async {
        press()
        player.latch.open()
        await presenter.remoteStartTask?.value
        #expect(player.plays == 1)
        delay.open()
        for _ in 0..<20 { await Task.yield() }
        #expect(presenter.opening == nil)
    }

    @Test("Une attente qui dure se montre, sur la carte pressée seulement, et finit avec l'ouverture")
    func slowServer() async {
        press()
        await eventually { player.plays == 1 }
        #expect(!isOpening(), "not before the delay")
        delay.open()
        #expect(await eventually { isOpening() })
        #expect(!isOpening("autre rail/a"), "the same title in another rail")
        player.latch.open()
        #expect(await eventually { !isOpening() })
        #expect(presenter.opening == nil)
    }

    @Test("Elle se montre aussi pendant que la série cherche son épisode, sans clignoter ensuite")
    func whileResolving() async {
        let resolving = TestLatch()
        delay.open()
        press(resolving: resolving)
        #expect(await eventually { isOpening() })
        #expect(player.plays == 0)
        resolving.open()
        #expect(await eventually { player.plays == 1 && isOpening() })
        player.latch.open()
        #expect(await eventually { !isOpening() })
    }

    @Test("Un second appui pendant l'attente ne lance pas deux fois")
    func secondPress() async {
        delay.open()
        press()
        #expect(await eventually { isOpening() })
        press()
        await Task.yield()
        #expect(player.plays == 1)
        #expect(isOpening())
        player.latch.open()
        #expect(await eventually { !isOpening() })
    }

    @Test("Une autre carte reprend la main : la première s'éteint aussitôt")
    func anotherCard() async {
        delay.open()
        let resolving = TestLatch()
        press(resolving: resolving)
        #expect(await eventually { isOpening() })
        press("b", card: "rail/b")
        #expect(!isOpening())
        #expect(await eventually { isOpening("rail/b") })
        resolving.open()
        player.latch.open()
        #expect(await eventually { presenter.opening == nil })
        #expect(player.plays == 1, "the first card opened nothing")
    }

    @Test("Une lecture lancée ailleurs l'éteint aussitôt")
    func anotherPlayback() async {
        delay.open()
        press()
        #expect(await eventually { isOpening() })
        player.play()
        #expect(!isOpening())
        player.latch.open()
    }

    @Test("Menu pendant l'attente : la carte s'éteint, rien ne s'ouvre, et elle se laisse represser")
    func givenUp() async {
        delay.open()
        let resolving = TestLatch()
        press(resolving: resolving)
        #expect(await eventually { isOpening() })
        let start = presenter.remoteStartTask
        presenter.cancelOpening()
        #expect(!isOpening())
        resolving.open()
        await start?.value
        #expect(player.plays == 0)
        player.latch.open()
        press()
        #expect(await eventually { player.plays == 1 })
    }

    @Test("Rien à lire : la carte s'éteint et se laisse represser")
    func nothingToPlay() async {
        delay.open()
        var presses = 0
        for _ in 0..<2 {
            presenter.startFromRemote(itemId: "a", card: "rail/a", player: player) { presses += 1; return false }
            await presenter.remoteStartTask?.value
        }
        #expect(presses == 2)
        #expect(!isOpening())
    }
}
#endif
