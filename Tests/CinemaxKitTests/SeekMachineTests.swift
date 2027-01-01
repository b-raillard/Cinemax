import Testing
import Foundation
@testable import Cinemax

/// Verrouille `SeekMachine`, l'état de recherche extrait de
/// `VLCStreamViewController` (#193) : cible en attente, validation groupée des
/// sauts ±N, fenêtre de stabilisation et entonnoir `engineSeek`.
///
/// Rien de tout cela n'était testable tant que l'état vivait dans le
/// contrôleur — seules les deux briques pures (`SeekCoalescer`,
/// `SeekSettleTracker`) l'étaient. Ici le moteur est simulé par trois
/// variables, l'horloge est injectée et les minuteries sont capturées au lieu
/// d'être posées sur la file principale : chaque test les déclenche à la main.
@MainActor
@Suite("Seek — machine d'état du lecteur")
struct SeekMachineTests {

    /// Le moteur, l'horloge et les minuteries d'un banc d'essai.
    @MainActor
    final class Bench {
        var position: Int32 = 0
        /// Position tenue par le contrôleur quand l'horloge ne dit rien.
        var held: Int32?
        var length: Int32 = 3_600_000
        var state: SeekMachine.EngineState = .playing
        var clock = Date(timeIntervalSinceReferenceDate: 0)
        var scheduled: [(delay: TimeInterval, work: DispatchWorkItem)] = []

        var engineSeeks: [Int32] = []
        var userSeeks: [Int32] = []
        var paints: [Int32] = []
        var spinnerShown = 0
        var settledReports: [Bool] = []
        var strandedTargets: [Int32] = []
        var landedTargets: [Int32] = []
        /// Ce que répond le contrôleur : une reconstruction a-t-elle pris le relais ?
        var recoveryTakesOver = true

        lazy var machine: SeekMachine = {
            let machine = SeekMachine(
                currentMs: { [unowned self] in position },
                viewerMs: { [unowned self] in held ?? position },
                lengthMs: { [unowned self] in length },
                engineState: { [unowned self] in state },
                now: { [unowned self] in clock },
                schedule: { [unowned self] delay, work in scheduled.append((delay, work)) }
            )
            machine.performSeek = { [unowned self] in engineSeeks.append($0) }
            machine.commitUserSeek = { [unowned self] in userSeeks.append($0) }
            machine.paint = { [unowned self] ms, _ in paints.append(ms) }
            machine.showSpinner = { [unowned self] in spinnerShown += 1 }
            machine.onSettled = { [unowned self] in settledReports.append($0) }
            machine.onStranded = { [unowned self] in
                strandedTargets.append($0)
                return recoveryTakesOver
            }
            machine.onLanded = { [unowned self] in landedTargets.append($0) }
            return machine
        }()

        /// Runs every timer that is due within `delay` and still armed —
        /// what the main queue would do.
        func fire(upTo delay: TimeInterval) {
            let due = scheduled.filter { $0.delay <= delay }
            scheduled.removeAll { $0.delay <= delay }
            for item in due where !item.work.isCancelled { item.work.perform() }
        }

        var armedTimers: Int { scheduled.filter { !$0.work.isCancelled }.count }
    }

    // MARK: - Sauts groupés

    @Test("Trois sauts rapprochés font UNE recherche, à la somme exacte")
    func burstCommitsOnce() {
        let bench = Bench()
        bench.position = 5_000
        bench.machine.skip(bySeconds: 10)
        bench.machine.skip(bySeconds: 10)
        bench.machine.skip(bySeconds: 10)

        // Le HUD suit chaque appui, la cible s'accumule depuis la précédente.
        #expect(bench.paints == [15_000, 25_000, 35_000])
        #expect(bench.machine.pendingTargetMs == 35_000)
        #expect(bench.userSeeks.isEmpty)
        // Chaque appui réarme le délai : seule la dernière minuterie vit.
        #expect(bench.armedTimers == 1)

        bench.fire(upTo: SeekMachine.commitDelay)
        #expect(bench.userSeeks == [35_000])
        // La cible reste tenue jusqu'à ce que le moteur l'atteigne.
        #expect(bench.machine.pendingTargetMs == 35_000)
    }

    @Test("Un saut pendant la stabilisation part de la cible en vol, pas de l'horloge périmée")
    func skipDuringSettleAddsToTheTargetInFlight() {
        // Recette 2026-10-08, D05-OBS-1.
        let bench = Bench()
        bench.position = 50_000
        bench.machine.engineSeek(60_000, byUser: true)   // le premier +10 se stabilise
        bench.machine.skip(bySeconds: 10)                  // libVLC lit encore 50 s
        #expect(bench.paints.last == 70_000)
    }

    @Test("Fermer avant la validation d'un saut garde la position affichée")
    func uncommittedSkipIsReported() {
        // Recette 2026-12-31 (A14) : +10 s puis ✕ dans les 0,3 s, 336,3 s au serveur au lieu de 346.
        let bench = Bench()
        bench.position = 336_300
        #expect(bench.machine.uncommittedTargetMs == nil)
        bench.machine.skip(bySeconds: 10)
        #expect(bench.machine.uncommittedTargetMs == 346_300)
        #expect(PlaybackReporter.heldPositionSeconds(
            endedAtMs: nil, pendingResumeSeconds: nil,
            settlingTargetMs: bench.machine.uncommittedTargetMs ?? bench.machine.settlingTargetMs,
            engineClockReliable: true, lastKnownMs: 336_300
        ) == 346.3)
        // Validé : la recherche en cours prend le relais, plus la cible du HUD.
        bench.fire(upTo: SeekMachine.commitDelay)
        #expect(bench.machine.uncommittedTargetMs == nil)
        #expect(bench.machine.pendingTargetMs == 346_300)
        bench.machine.skip(bySeconds: 10)
        bench.machine.cancelPending()
        #expect(bench.machine.uncommittedTargetMs == nil)
    }

    @Test("Pendant l'ouverture, un saut est refusé : rien de peint, rien de validé, la reprise tient")
    func skipDuringOpeningIsRefused() {
        // Recette 2026-12-16 (IPAD-1) : « Relais » repris à 5:00, cinq → au
        // clavier pendant l'écran d'ouverture. Le saut partait de ~0, sa
        // validation tombait après le seek de reprise : 300000 puis 50000.
        let bench = Bench()
        var opening = true
        bench.machine.acceptsUserSeek = { !opening }
        bench.position = 246
        for _ in 0..<5 { #expect(!bench.machine.skip(bySeconds: 10)) }
        #expect(!bench.machine.accumulate(toAbsoluteMs: 60_000))   // un chapitre
        #expect(bench.paints.isEmpty)
        #expect(bench.machine.pendingTargetMs == nil)
        #expect(bench.armedTimers == 0)

        bench.machine.engineSeek(300_000)                           // le seek de reprise
        bench.fire(upTo: SeekMachine.commitDelay)
        #expect(bench.engineSeeks == [300_000])
        #expect(bench.userSeeks.isEmpty)

        // L'écran parti, le saut repart de la reprise, pas de 0.
        opening = false
        #expect(bench.machine.skip(bySeconds: 10))
        #expect(bench.paints == [310_000])
        bench.fire(upTo: SeekMachine.commitDelay)
        #expect(bench.userSeeks == [310_000])
    }

    /// Le banc de `ResumeSeekPolicy.decide`, côté film : une reprise en
    /// attente, média ouvert, hors groupe.
    private func resumeDecision(lengthMs: Int32, playedMs: Int32?, live: Bool = false,
                                inGroup: Bool = false, pending: Bool = true) -> ResumeSeekPolicy.Decision {
        ResumeSeekPolicy.decide(resumePending: pending, isLive: live, lengthMs: lengthMs,
                                playedMs: playedMs, inSyncPlayGroup: inGroup)
    }

    @Test("Réouverture sans durée : la reprise est abandonnée après 5 s de lecture réelle, pas avant")
    func resumeWithoutLengthIsGivenUpAfterPlayback() {
        // Recette 2026-12-17 : « Abime » repris à 2:10, rouvert par le proxy,
        // aucune durée. La reprise attendait pour toujours, le film repartait
        // de 0 sous le sablier et seuls ✕ en sortaient (5 blocages sur 6).
        #expect(resumeDecision(lengthMs: 0, playedMs: nil) == .wait)       // pas encore de tic
        #expect(resumeDecision(lengthMs: 0, playedMs: 4_999) == .wait)
        #expect(resumeDecision(lengthMs: 0, playedMs: 5_000) == .giveUp)
        #expect(resumeDecision(lengthMs: 0, playedMs: 37_000) == .giveUp)
        // Sous la borne de l'écran d'ouverture.
        #expect(Double(ResumeSeekPolicy.giveUpAfterPlayedMs) / 1000 < OpeningLoaderPolicy.resumeFallback)
    }

    @Test("Avec une durée la reprise part, même tard : l'abandon ne la court-circuite jamais")
    func resumeWithLengthIsSent() {
        // « Relais » repris à 5:00 : la durée arrive avant le premier tic.
        #expect(resumeDecision(lengthMs: 3_600_000, playedMs: nil) == .send)
        #expect(resumeDecision(lengthMs: 3_600_000, playedMs: 0) == .send)
        #expect(resumeDecision(lengthMs: 3_600_000, playedMs: 60_000) == .send)
        // Rien à envoyer sans reprise demandée (ou déjà envoyée / abandonnée).
        #expect(resumeDecision(lengthMs: 3_600_000, playedMs: 60_000, pending: false) == .wait)
        #expect(resumeDecision(lengthMs: 0, playedMs: 60_000, pending: false) == .wait)
    }

    @Test("Jamais d'abandon sur une chaîne, en séance « Regarder ensemble », ni avant l'ouverture confirmée")
    func resumeGiveUpExclusions() {
        #expect(resumeDecision(lengthMs: 0, playedMs: 60_000, live: true) == .wait)
        // Un `Ready` parti d'une horloge proche de 0 reconstruisait l'horloge du groupe.
        #expect(resumeDecision(lengthMs: 0, playedMs: 60_000, inGroup: true) == .wait)
        // Pas de tic d'une ouverture confirmée (`playedMs` nil) : on attend.
        #expect(resumeDecision(lengthMs: 0, playedMs: nil) == .wait)
    }

    @Test("Une pause demandée pendant le saut de reprise attend qu'il soit arrivé")
    func pauseWaitsForTheResumeSeek() {
        // Recette 2027-01-01 : pause moins de 0,1 s après le saut de reprise,
        // horloge et image restées à 0:00, le serveur recevait 0 (310 s perdues).
        let bench = Bench()
        var resumePending = true
        func waits(live: Bool = false, hasTicked: Bool = true) -> Bool {
            ResumeSeekPolicy.pauseWaits(hasTicked: hasTicked, resumePending: resumePending, isSettlingOwnSeek: bench.machine.isSettlingOwnSeek,
                                        isLive: live)
        }
        #expect(waits())                                          // pas encore parti
        bench.machine.engineSeek(310_000)
        resumePending = false
        #expect(waits())                                          // parti, pas arrivé
        // Une chaîne a sa propre attente.
        #expect(!waits(live: true))
        bench.machine.sampleSettle()
        bench.position = 310_000
        bench.machine.sampleSettle()
        #expect(waits())                                          // un bond n'est pas une arrivée
        bench.position = 310_250
        bench.machine.sampleSettle()
        #expect(!waits())                                         // arrivé : la pause s'applique
        // Sans saut de départ : le premier battement (groupe en pause à 0:00).
        #expect(waits(hasTicked: false))
        #expect(!waits(live: true, hasTicked: false))
        // Un saut demandé par l'utilisateur se pose en pause : rien n'attend.
        bench.machine.engineSeek(500_000, byUser: true)
        #expect(bench.machine.isSettling)
        #expect(!waits())
    }

    @Test("Bout à bout : refusé tant que la reprise attend, accepté une fois abandonnée, depuis la tête de lecture")
    func skipAcceptedOnceResumeGivenUp() {
        // Le contrôleur : `userSeeksAllowed` = !startSeekPending (écran parti).
        let bench = Bench()
        var resumePending = true
        bench.machine.acceptsUserSeek = { !resumePending }
        bench.length = 0                                          // aucune durée
        let resume = 130.0
        var held: Double? { PlaybackReporter.heldResumeSeconds(pending: resumePending ? resume : nil,
                                                               givenUp: resumePending ? nil : resume) }
        for played: Int32 in [1_000, 3_000] {
            bench.position = played
            #expect(resumeDecision(lengthMs: bench.length, playedMs: played) == .wait)
            #expect(!bench.machine.skip(bySeconds: 10))
        }
        bench.position = 5_200
        if resumeDecision(lengthMs: bench.length, playedMs: 5_200) == .giveUp { resumePending = false }
        #expect(bench.machine.skip(bySeconds: 10))                // on peut enfin sortir
        #expect(bench.paints == [15_200])
        bench.fire(upTo: SeekMachine.commitDelay)
        #expect(bench.userSeeks == [15_200])
        #expect(held == resume)                                   // ✕ garde 2:10
    }

    @Test("Un saut ne dépasse jamais la marge de fin")
    func skipClampsBeforeTheEnd() {
        let bench = Bench()
        bench.length = 60_000
        bench.position = 55_000
        bench.machine.skip(bySeconds: 10)
        #expect(bench.machine.pendingTargetMs == 60_000 - SeekCoalescer.endGuardMs)
    }

    @Test("Annuler supprime la cible, la validation et la fenêtre en cours")
    func cancelDropsEverything() {
        let bench = Bench()
        bench.machine.skip(bySeconds: 10)
        bench.machine.engineSeek(1_000)
        #expect(bench.machine.isSettling)

        bench.machine.cancelPending()
        #expect(bench.machine.pendingTargetMs == nil)
        #expect(!bench.machine.isSettling)
        bench.fire(upTo: 60)
        #expect(bench.userSeeks.isEmpty)
        #expect(bench.spinnerShown == 0)
    }

    @Test("La position affichée tient la cible jusqu'à ce que le moteur l'atteigne")
    func displayHoldsTheTarget() {
        let bench = Bench()
        bench.position = 10_000
        bench.machine.hold(at: 70_000)

        #expect(bench.machine.displayPosition() == 70_000)
        bench.position = 68_000 // encore à 2 s : la cible tient
        #expect(bench.machine.displayPosition() == 70_000)
        bench.position = 69_000 // à 1 s : atteinte, on relâche
        #expect(bench.machine.displayPosition() == 69_000)
        #expect(bench.machine.pendingTargetMs == nil)
    }

    @Test("Une chaîne posée au-delà de sa cible relâche la cible engagée, jamais un saut en cours")
    func liveRestartReleasesTheCommittedTarget() {
        // Revue 29/11, M5 : un redémarrage posé à +1,3…+4 s restait figé sur la cible.
        let bench = Bench()
        bench.position = 50_000
        bench.machine.skip(bySeconds: -10)
        bench.machine.releaseCommittedTarget() // un saut encore en cours garde sa cible
        #expect(bench.machine.pendingTargetMs == 40_000)
        bench.fire(upTo: SeekMachine.commitDelay)
        bench.position = 43_000 // posé 3 s après la cible
        #expect(bench.machine.displayPosition() == 40_000)
        bench.machine.releaseCommittedTarget()
        #expect(bench.machine.pendingTargetMs == nil)
        #expect(bench.machine.displayPosition() == 43_000)
    }

    // MARK: - Entonnoir

    @Test("L'entonnoir borne une recherche sur la fin exacte (défaut H)")
    func funnelClampsTheExactEnd() {
        // Mesuré le 2026-08-21 : `target=2503936` pour `lengthMs=2503936`.
        // libVLC refuse cette cible et l'entrée ne s'en remet jamais.
        let bench = Bench()
        bench.length = 2_503_936
        bench.machine.engineSeek(2_503_936)
        #expect(bench.engineSeeks == [2_503_936 - SeekCoalescer.endGuardMs])
    }

    @Test("L'entonnoir ouvre la fenêtre de stabilisation")
    func funnelArmsTheSettleWindow() {
        let bench = Bench()
        bench.machine.engineSeek(90_000)
        #expect(bench.machine.isSettling)
        #expect(bench.scheduled.contains { $0.delay == SeekMachine.spinnerDelay })
    }

    // MARK: - Fenêtre de stabilisation

    @Test("Une recherche qui repart tout de suite n'affiche jamais le loader")
    func instantLandingNeverFlashesTheSpinner() {
        let bench = Bench()
        bench.position = 90_000
        bench.machine.engineSeek(90_000)
        #expect(bench.machine.sampleSettle()) // première mesure : la référence
        bench.position = 90_200
        #expect(!bench.machine.sampleSettle()) // 200 ms de progression : posé
        #expect(bench.settledReports == [true])

        bench.fire(upTo: SeekMachine.spinnerDelay)
        #expect(bench.spinnerShown == 0)
    }

    @Test("Une recherche qui fait attendre affiche le loader passé le délai")
    func slowLandingShowsTheSpinner() {
        let bench = Bench()
        bench.position = 90_000
        bench.machine.engineSeek(90_000)
        bench.fire(upTo: SeekMachine.spinnerDelay)
        #expect(bench.spinnerShown == 1)
        #expect(bench.machine.isSettling)
    }

    @Test("En chargement, deux progressions d'affilée sont exigées")
    func bufferingDemandsSustainedProgress() {
        let bench = Bench()
        bench.state = .buffering
        bench.position = 90_000
        bench.machine.engineSeek(90_000)
        bench.machine.sampleSettle() // référence
        bench.position = 90_150
        #expect(bench.machine.sampleSettle()) // un saut seul ne suffit pas
        bench.position = 90_300
        #expect(!bench.machine.sampleSettle())
        #expect(bench.settledReports == [false])
    }

    @Test("En pause, la recherche est posée d'emblée")
    func pausedLandsAtOnce() {
        let bench = Bench()
        bench.state = .paused
        bench.machine.engineSeek(90_000)
        #expect(!bench.machine.sampleSettle())
        #expect(!bench.machine.isSettling)
        #expect(bench.settledReports == [false])
    }

    @Test("Le garde-fou referme la fenêtre après 30 s sans progression")
    func backstopReleasesTheWindow() {
        let bench = Bench()
        bench.position = 90_000
        bench.machine.engineSeek(90_000)
        bench.machine.sampleSettle()
        bench.clock += SeekMachine.maxHold - 1
        #expect(bench.machine.sampleSettle())
        bench.clock += 2
        #expect(bench.machine.sampleSettle()) // le loader reste : rien n'a bougé
        #expect(!bench.machine.isSettling)
        // Un groupe bloqué en `Waiting` vaut moins qu'un rapport tardif.
        #expect(bench.settledReports == [true])
    }

    /// Le saut de reprise vers 300 s, serveur muet : 31 s sans que l'horloge quitte 248 ms.
    private func missResume(_ bench: Bench) {
        bench.position = 248
        bench.machine.engineSeek(300_000)
        bench.machine.sampleSettle()
        bench.clock += SeekMachine.maxHold + 1
        #expect(bench.machine.sampleSettle() == bench.machine.holdsMissedTarget())
    }

    @Test("Une reprise jamais arrivée reste tenue après l'attente, jusqu'à ce que la lecture bouge")
    func missedResumeIsHeld() {
        // Recette 2027-01-01 : à 38 s, reconstruction « @ 0s » et 0 écrit au serveur.
        let bench = Bench()
        var over: [Int32] = []
        bench.machine.onMissedSeekOver = { over.append($0) }
        missResume(bench)
        #expect(!bench.machine.isSettling) // les garde-fous reprennent la main
        bench.machine.sampleSettle()
        let held = PlaybackReporter.heldPositionSeconds(
            endedAtMs: nil, pendingResumeSeconds: nil, settlingTargetMs: bench.machine.heldTargetMs,
            engineClockReliable: true, lastKnownMs: 248
        )
        #expect(PlaybackRetryPolicy.netRebuildFromMs(heldSeconds: held, clockMs: 248) == 300_000)
        // Un +10 s part de la reprise, pas de 0.
        bench.machine.skip(bySeconds: 10)
        #expect(bench.paints.last == 310_000)
        bench.machine.cancelPending()
        #expect(bench.machine.heldTargetMs == nil)

        // Le serveur revient : l'horloge saute à la cible, puis avance.
        missResume(bench)
        bench.machine.sampleSettle()
        bench.position = 300_000
        bench.machine.sampleSettle()
        #expect(bench.machine.heldTargetMs == 300_000)
        bench.position = 300_200
        bench.machine.sampleSettle()
        #expect(bench.machine.heldTargetMs == nil)
        #expect(over == [300_000])
    }

    @Test("Le compteur et un +10 s partent de la position tenue, pas d'une horloge restée à 0")
    func heldPositionIsShown() {
        // Serveur muet plus de 30 s à la reprise : « 0:00 / -9:59 » au lieu de 5:00.
        let bench = Bench()
        bench.position = 248
        bench.held = 300_000
        #expect(bench.machine.displayPosition() == 300_000)
        bench.machine.skip(bySeconds: 10)
        #expect(bench.paints == [310_000])
        // Le film repart : l'horloge reprend la main.
        bench.held = nil
        bench.position = 309_500
        #expect(bench.machine.displayPosition() == 309_500)
    }

    @Test("Un saut de l'utilisateur fait pendant une renégociation reste connu une fois arrivé")
    func userTargetOutlivesLanding() {
        // Recette 2027-01-01 : arrivé à 355 s depuis le tampon de l'ancien
        // moteur, le film rouvert à 340 s.
        let bench = Bench()
        bench.machine.engineSeek(340_000) // le réancrage de l'app ne compte pas
        #expect(bench.machine.lastUserTargetMs == nil)
        bench.machine.engineSeek(355_000, byUser: true)
        bench.state = .paused
        bench.machine.sampleSettle()
        #expect(bench.machine.heldTargetMs == nil)
        #expect(bench.machine.lastUserTargetMs == 355_000)
        bench.machine.cancelPending()
        #expect(bench.machine.lastUserTargetMs == nil)
    }

    @Test("Rien n'est tenu après un saut à la main vers 0, une recherche de l'utilisateur, ni sur une chaîne")
    func missedTargetExclusions() {
        let bench = Bench()
        missResume(bench)
        bench.machine.engineSeek(0, byUser: true)
        #expect(bench.machine.heldTargetMs == 0)
        bench.machine.endSettle()
        #expect(bench.machine.heldTargetMs == nil)

        _ = strand(bench, byUser: true)
        #expect(bench.machine.heldTargetMs == nil)

        bench.state = .playing
        bench.machine.holdsMissedTarget = { false }
        missResume(bench)
        #expect(bench.machine.heldTargetMs == nil)
    }

    // MARK: - Recherche bloquée (filet)

    /// Une recherche de l'utilisateur tirée à 90 s, puis 31 s sans que la tête
    /// de lecture bouge — la forme du refus mesuré le 21/08.
    private func strand(_ bench: Bench, byUser: Bool, state: SeekMachine.EngineState = .playing) -> Bool {
        bench.state = state
        bench.position = 90_000
        bench.machine.engineSeek(90_000, byUser: byUser)
        bench.machine.sampleSettle() // référence
        bench.clock += SeekMachine.maxHold + 1
        return bench.machine.sampleSettle()
    }

    @Test("Une recherche de l'utilisateur jamais posée est signalée une fois, avec sa cible")
    func strandedUserSeekIsReported() {
        let bench = Bench()
        let spinnerStays = strand(bench, byUser: true)
        #expect(bench.strandedTargets == [90_000])
        // La reconstruction a pris le relais : le loader reste, la fenêtre est close.
        #expect(spinnerStays)
        #expect(!bench.machine.isSettling)
        // Le groupe est prévenu comme avant, et une seule fois.
        #expect(bench.settledReports == [true])
        #expect(!bench.machine.sampleSettle())
        #expect(bench.strandedTargets == [90_000])
    }

    @Test("Le moteur resté en chargement est signalé aussi — le cas que rien ne rattrapait")
    func strandedWhileBufferingIsReported() {
        let bench = Bench()
        _ = strand(bench, byUser: true, state: .buffering)
        #expect(bench.strandedTargets == [90_000])
    }

    @Test("Sans reconstruction possible, le loader s'éteint comme avant")
    func declinedRecoveryReleasesTheSpinner() {
        let bench = Bench()
        bench.recoveryTakesOver = false
        #expect(!strand(bench, byUser: true))
        #expect(bench.strandedTargets == [90_000])
    }

    @Test("Une recherche de l'app (reprise, recalage, piste, écho) ne déclenche jamais le filet")
    func appSeekIsNeverReported() {
        let bench = Bench()
        // Le loader reste : rien ne bouge encore à l'écran (Apple TV, 2027-01-01).
        #expect(strand(bench, byUser: false))
        #expect(bench.strandedTargets.isEmpty)
        #expect(bench.settledReports == [true])
    }

    @Test("Le loader d'une reprise jamais posée s'éteint dès que l'image repart, et tout de suite sur une chaîne")
    func missedResumeSpinnerEndsWithThePicture() {
        let bench = Bench()
        #expect(strand(bench, byUser: false))
        bench.position += SeekMachine.landedProgressMs
        #expect(!bench.machine.sampleSettle()) // référence
        bench.position += SeekMachine.landedProgressMs
        #expect(!bench.machine.sampleSettle())
        #expect(bench.machine.heldTargetMs == nil)

        bench.machine.holdsMissedTarget = { false }
        #expect(!strand(bench, byUser: false))
    }

    @Test("Une recherche de l'utilisateur qui se pose n'est pas signalée")
    func landedUserSeekIsNotReported() {
        let bench = Bench()
        bench.position = 90_000
        bench.machine.engineSeek(90_000, byUser: true)
        bench.machine.sampleSettle()
        bench.position = 90_200
        #expect(!bench.machine.sampleSettle())
        bench.clock += SeekMachine.maxHold + 1
        #expect(!bench.machine.sampleSettle())
        #expect(bench.strandedTargets.isEmpty)
    }

    @Test("En pause, une recherche de l'utilisateur est posée, jamais bloquée")
    func pausedUserSeekIsNotReported() {
        let bench = Bench()
        bench.state = .paused
        bench.machine.engineSeek(90_000, byUser: true)
        #expect(!bench.machine.sampleSettle())
        bench.clock += SeekMachine.maxHold + 1
        #expect(!bench.machine.sampleSettle())
        #expect(bench.strandedTargets.isEmpty)
    }

    @Test("Une recherche de l'utilisateur remplacée ne laisse pas son drapeau à la suivante")
    func userFlagDoesNotLeakToTheNextSeek() {
        let bench = Bench()
        bench.machine.engineSeek(90_000, byUser: true)
        bench.machine.cancelPending()
        // La reprise de l'app qui suit se bloque : ce n'est pas au filet d'agir.
        #expect(strand(bench, byUser: false))
        #expect(bench.strandedTargets.isEmpty)
    }

    @Test("La cible signalée est la cible bornée, pas la fin exacte")
    func strandedTargetIsTheClampedOne() {
        let bench = Bench()
        bench.length = 2_503_936
        bench.position = 1_000_000
        bench.machine.engineSeek(2_503_936, byUser: true)
        bench.machine.sampleSettle()
        bench.clock += SeekMachine.maxHold + 1
        bench.machine.sampleSettle()
        #expect(bench.strandedTargets == [2_503_936 - SeekCoalescer.endGuardMs])
    }

    // MARK: - Recherche posée : la position réelle suit

    @Test("Une recherche posée donne sa cible, là où le moteur est désormais")
    func landedSeekReportsItsTarget() {
        let bench = Bench()
        bench.position = 90_000
        bench.machine.engineSeek(90_000)
        bench.machine.sampleSettle()
        bench.position = 90_200
        #expect(!bench.machine.sampleSettle())
        #expect(bench.landedTargets == [90_000])
    }

    @Test("En pause — aucun tick à venir — la recherche posée donne aussi sa cible")
    func pausedLandingReportsItsTarget() {
        // Le trou relevé par la relecture : un retour en arrière en pause depuis
        // les 2 dernières secondes laissait l'ancienne position près de la fin,
        // et un arrêt avant le tick suivant se lisait comme la fin.
        let bench = Bench()
        bench.state = .paused
        bench.length = 2_503_936
        bench.machine.engineSeek(600_000, byUser: true)
        #expect(!bench.machine.sampleSettle())
        #expect(bench.landedTargets == [600_000])
    }

    @Test("Le garde-fou n'est pas un atterrissage")
    func backstopIsNotALanding() {
        let bench = Bench()
        _ = strand(bench, byUser: true)
        _ = strand(bench, byUser: false)
        #expect(bench.landedTargets.isEmpty)
    }

    @Test("Une recherche remplacée ne se pose jamais")
    func supersededSeekNeverLands() {
        let bench = Bench()
        bench.machine.engineSeek(90_000)
        bench.machine.cancelPending()
        bench.position = 95_000
        #expect(!bench.machine.sampleSettle())
        #expect(bench.landedTargets.isEmpty)
    }

    @Test("Une pause pendant le calage est un atterrissage, sans rapport de calage")
    func pauseDuringSettleLands() {
        let bench = Bench()
        bench.machine.engineSeek(90_000, byUser: true)
        bench.machine.endSettleInPause()
        #expect(bench.landedTargets == [90_000])
        #expect(bench.settledReports.isEmpty)
        #expect(bench.machine.settlingTargetMs == nil)
    }

    @Test("Une pause hors fenêtre n'annonce aucun atterrissage")
    func pauseWithoutAWindowLandsNothing() {
        let bench = Bench()
        bench.machine.endSettleInPause()
        #expect(bench.landedTargets.isEmpty)
    }

    @Test("Hors fenêtre, un échantillon ne fait rien")
    func samplingWithoutAWindowIsInert() {
        let bench = Bench()
        #expect(!bench.machine.sampleSettle())
        #expect(bench.settledReports.isEmpty)
    }
}
