import Testing
import Foundation
@testable import Cinemax

/// Verrouille D2, trouvé en recette adversariale.
///
/// libVLC 4.0 n'a pas d'état `.ended` distinct : démontage, changement de
/// média, vraie fin de lecture et mort du flux amont arrivent tous en
/// `.stopped`. Le présentateur répondait par un unique `guard … else { return }`
/// qui confondait ces quatre cas — dont un est un défaut : quand le flux meurt
/// en cours de film, libVLC signale un EOF propre, le test de fin échoue, et
/// **rien** ne s'exécute. Écran noir, aucune alerte, aucune reprise, pas même
/// le loader. 95 s de silence mesurées en recette.
///
/// La trace de fin d'épisode capturée le 2026-08-12 confirme l'autre moitié :
/// à la fin naturelle, `currentMs=1438478` contre `lengthMs=1438656`, soit
/// 178 ms d'écart — la tolérance de 2 s est largement suffisante et ne doit
/// pas être resserrée.
@Suite("Fin de lecture — décision")
struct PlaybackEndDecisionTests {

    private let runtime: Int64 = 1_438_656 // épisode réel de la trace

    // MARK: - Vraie fin

    @Test("Fin naturelle : la lecture est terminée")
    func naturalEndIsEnded() {
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 440.92,
            currentMs: 1_438_478, lengthMs: runtime, mediaConfirmedOpen: true
        )
        #expect(decision == .ended)
    }

    @Test("Juste dans la tolérance de fin")
    func justInsideToleranceIsEnded() {
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 60,
            currentMs: runtime - PlaybackEndPolicy.endToleranceMs,
            lengthMs: runtime, mediaConfirmedOpen: true
        )
        #expect(decision == .ended)
    }

    // MARK: - Le défaut : arrêt prématuré

    @Test("Mort du flux en cours de film : arrêt inattendu, pas un no-op")
    func prematureStopOnOpenedMediaIsUnexpected() {
        // Les valeurs exactes de la recette : arrêt à 41 min de la fin.
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 228.23,
            currentMs: 4_620_782, lengthMs: 7_070_439, mediaConfirmedOpen: true
        )
        #expect(decision == .unexpectedStop)
    }

    @Test("Arrêt prématuré juste hors tolérance")
    func justOutsideToleranceIsUnexpected() {
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 60,
            currentMs: runtime - PlaybackEndPolicy.endToleranceMs - 1,
            lengthMs: runtime, mediaConfirmedOpen: true
        )
        #expect(decision == .unexpectedStop)
    }

    // MARK: - Ce qui doit rester silencieux

    @Test("Démontage : rien à faire")
    func teardownIsIgnored() {
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: true, secondsSincePlayStart: 300,
            currentMs: 1_000, lengthMs: runtime, mediaConfirmedOpen: true
        )
        #expect(decision == .ignore)
    }

    @Test("Changement de média : trop tôt pour être une fin")
    func mediaSwapIsIgnored() {
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 0.4,
            currentMs: 0, lengthMs: runtime, mediaConfirmedOpen: true
        )
        #expect(decision == .ignore)
    }

    @Test("Flux direct jamais ouvert : c'est le chien de garde d'ouverture qui décide")
    func neverOpenedIsIgnored() {
        // Le média n'a jamais produit de démuxeur : `noteMediaOpened()` n'a
        // pas été appelé. Traiter ça comme un arrêt inattendu doublerait la
        // reprise déjà pilotée par le chien de garde d'ouverture. Hors HLS
        // seulement : un manifeste jamais ouvert a sa propre issue (voir plus
        // bas).
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 30,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: false
        )
        #expect(decision == .ignore)
    }

    @Test("Longueur inconnue sur un média pourtant ouvert : on n'invente rien")
    func unknownLengthIsIgnored() {
        // `lengthMs == 0` veut dire qu'on ne sait pas où est la fin : on ne
        // peut donc pas qualifier l'arrêt de prématuré.
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 30,
            currentMs: 500_000, lengthMs: 0, mediaConfirmedOpen: true
        )
        #expect(decision == .ignore)
    }

    // MARK: - HLS jamais ouvert (#164 : RST HTTP/2 sur le manifeste)
    //
    // Un RST de l'origine sur le manifeste du transcodage forcé : libVLC ne
    // réessaie pas un manifeste, aucun démuxeur ne naît, et l'arrêt arrive en
    // `.stopped` propre, sans `.encounteredError`. La reprise attendait tout le
    // chien de garde d'ouverture (15 s, puis 30 s) sur un écran figé à 0:00.

    @Test("HLS jamais ouvert, hors fenêtre d'échange : échec d'ouverture, reprise immédiate")
    func neverOpenedHLSIsFailedOpen() {
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 2.3,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: false,
            isAdaptiveStream: true
        )
        #expect(decision == .failedOpen)
    }

    @Test("HLS jamais ouvert, dans la fenêtre d'échange : on redemande une fois la fenêtre passée")
    func neverOpenedHLSInsideSwapWindowIsRechecked() {
        // Un RST rapide fait échouer l'ouverture en moins d'une seconde, là où
        // l'arrêt peut encore être celui du média qu'on remplace. Ignorer
        // renverrait au chien de garde (30 s pour la reprise) : on redemande.
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 0.4,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: false,
            isAdaptiveStream: true
        )
        #expect(decision == .recheck(
            after: PlaybackEndPolicy.minPlayDuration - 0.4 + PlaybackEndPolicy.recheckMargin
        ))
    }

    @Test("La relecture tombe hors fenêtre : elle ne peut pas en programmer une troisième")
    func recheckLandsOutsideTheWindow() {
        // Ce que la relecture repasse à la politique : le délai écoulé depuis
        // le play() est au moins la fenêtre plus la marge.
        let elapsed = PlaybackEndPolicy.minPlayDuration + PlaybackEndPolicy.recheckMargin
        let stillStopped = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: elapsed,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: false,
            isAdaptiveStream: true, engineStopped: true
        )
        #expect(stillStopped == .failedOpen)
    }

    @Test("Relecture pendant qu'un nouveau média s'ouvre : c'était un échange, rien à faire")
    func recheckWithEngineOpeningIsIgnored() {
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 1.25,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: false,
            isAdaptiveStream: true, engineStopped: false
        )
        #expect(decision == .ignore)
    }

    @Test("Relecture après ouverture confirmée entre-temps : le moteur joue, pas d'arrêt inattendu")
    func recheckAfterOpenIsIgnored() {
        // Sans le garde `engineStopped`, un média ouvert entre-temps passerait
        // par la branche « arrêt inattendu » et relancerait une lecture saine.
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 1.25,
            currentMs: 1_200, lengthMs: runtime, mediaConfirmedOpen: true,
            isAdaptiveStream: true, engineStopped: false
        )
        #expect(decision == .ignore)
    }

    @Test("Aucun play() émis pour le nouveau média : l'arrêt est celui du média remplacé")
    func stopBeforeNewPlayIsIgnored() {
        // Le `.stopped` final d'une tentative ratée, après son
        // `.encounteredError` et une fois la reprise lancée : il ne doit pas
        // compter comme un second échec, sinon l'alerte tomberait par-dessus
        // la reprise et libérerait la session serveur qu'elle utilise.
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: nil,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: false,
            isAdaptiveStream: true
        )
        #expect(decision == .ignore)
        // Même garde pour un média ouvert : pas de fin inventée pendant
        // l'échange d'épisode.
        #expect(PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: nil,
            currentMs: runtime, lengthMs: runtime, mediaConfirmedOpen: true
        ) == .ignore)
    }

    @Test("Démontage d'un HLS jamais ouvert : silence")
    func teardownOfNeverOpenedHLSIsIgnored() {
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: true, secondsSincePlayStart: 5,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: false,
            isAdaptiveStream: true
        )
        #expect(decision == .ignore)
    }

    @Test("HLS ouvert : les issues existantes ne changent pas")
    func openedHLSKeepsExistingOutcomes() {
        #expect(PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 440,
            currentMs: 1_438_478, lengthMs: runtime, mediaConfirmedOpen: true,
            isAdaptiveStream: true
        ) == .ended)
        #expect(PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 228,
            currentMs: 600_000, lengthMs: runtime, mediaConfirmedOpen: true,
            isAdaptiveStream: true
        ) == .unexpectedStop)
    }

    // MARK: - Direct (TV en direct)

    @Test("Un arrêt près de la durée croissante d'un direct n'est pas une fin")
    func liveStopNearItsGrowingLengthIsNotAnEnd() {
        #expect(PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 30,
            currentMs: 29_500, lengthMs: 30_000, mediaConfirmedOpen: true,
            isAdaptiveStream: true, isLive: true
        ) == .unexpectedStop)
        #expect(PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 30,
            currentMs: 29_500, lengthMs: 30_000, mediaConfirmedOpen: true,
            isAdaptiveStream: true, isLive: false
        ) == .ended)
    }

    @Test("Un direct ne se termine jamais, même sans durée")
    func liveNeverEnds() {
        #expect(PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 30,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: true,
            isAdaptiveStream: true, isLive: true
        ) == .unexpectedStop)
    }

    @Test("Un direct garde les garde-fous : démontage, ouverture ratée")
    func liveKeepsTheGuards() {
        #expect(PlaybackEndPolicy.decide(
            isTearingDown: true, secondsSincePlayStart: 30,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: true,
            isAdaptiveStream: true, isLive: true
        ) == .ignore)
        guard case .recheck = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 0.2,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: false,
            isAdaptiveStream: true, isLive: true
        ) else { Issue.record("expected .recheck"); return }
        #expect(PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 5,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: false,
            isAdaptiveStream: true, isLive: true
        ) == .failedOpen)
        // A stop within the swap window is the outgoing media's, live or not.
        #expect(PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: PlaybackEndPolicy.minPlayDuration / 2,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: true,
            isAdaptiveStream: true, isLive: true
        ) == .ignore)
        // The engine is opening or playing again: it has not stopped.
        #expect(PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 30,
            currentMs: 0, lengthMs: 0, mediaConfirmedOpen: true,
            isAdaptiveStream: true, engineStopped: false, isLive: true
        ) == .ignore)
    }
}

/// Verrouille la carte « Épisode suivant dans N s ».
///
/// La carte compte à rebours jusqu'à la FIN DU MÉDIA — c'est là que
/// l'enchaînement se déclenche — et le segment « générique » ne dit que quand
/// commencer à l'afficher. Les deux divergent dès que le segment est faux, et
/// un générique détecté par le plugin s'est ouvert 13 minutes avant la fin :
/// « Épisode suivant dans 788 s » à l'écran, mesuré sur Apple TV le
/// 2026-09-04. Un compte qu'on ne peut pas lire comme un compte à rebours est
/// une nuisance, et 788 s n'est le générique d'aucune série.
///
/// Vit dans ce fichier faute de pouvoir en ajouter un depuis une session
/// distante (le `project.pbxproj` généré par XcodeGen ne peut pas y être
/// régénéré — voir la RULE « Adding a new file under `Shared/` »).
@Suite("Carte épisode suivant — admission")
struct NextUpCountdownPolicyTests {

    @Test("Un épisode : la carte n'apparaît qu'à moins de deux minutes de la fin")
    func episodeCardIsBoundedToTheLastTwoMinutes() {
        #expect(NextUpCountdownPolicy.episodeMaxSeconds == 120)
        #expect(NextUpCountdownPolicy.shouldShowCard(secondsRemaining: 45, isEpisode: true))
        #expect(NextUpCountdownPolicy.shouldShowCard(secondsRemaining: 120, isEpisode: true))
        #expect(!NextUpCountdownPolicy.shouldShowCard(secondsRemaining: 121, isEpisode: true))
    }

    @Test("Le cas mesuré : 788 s restantes sur un épisode, pas de carte")
    func theMeasuredDefectIsRefused() {
        #expect(!NextUpCountdownPolicy.shouldShowCard(secondsRemaining: 788, isEpisode: true))
    }

    @Test("Un film enchaîné depuis une collection : son générique peut durer dix minutes")
    func aFilmKeepsTheFullCredits() {
        #expect(NextUpCountdownPolicy.shouldShowCard(secondsRemaining: 788, isEpisode: false))
        #expect(NextUpCountdownPolicy.shouldShowCard(secondsRemaining: 45, isEpisode: false))
    }

    @Test("Plus rien à compter : la fin appartient au gestionnaire de fin")
    func nothingLeftToCountShowsNoCard() {
        #expect(!NextUpCountdownPolicy.shouldShowCard(secondsRemaining: 0, isEpisode: true))
        #expect(!NextUpCountdownPolicy.shouldShowCard(secondsRemaining: -3, isEpisode: false))
    }
}

/// `RetryLoopGuard` — the bound on retries at one place in the film (audit
/// PL-04: a truncated file reopened and stopped at the same second for ever).
@Suite("Échec de lecture — même endroit")
struct RetryLoopGuardTests {
    /// The answers of a run of failures (`#expect` cannot hold a mutating call).
    private func answers(_ loop: inout RetryLoopGuard, at positions: [Int64], paused: Bool = false) -> [Bool] {
        positions.map { loop.isSpent(at: $0, paused: paused) }
    }

    @Test("two retries at one place, then no more")
    func givesUpAtTheSamePlace() {
        var loop = RetryLoopGuard()
        // The measured loop: stops at 59,377 / 59,705 / 59,706 ms.
        #expect(answers(&loop, at: [59_377, 59_705, 59_706]) == [false, false, true])
    }

    @Test("a drop that comes back after real progress is a new place")
    func progressRenewsTheCount() {
        var loop = RetryLoopGuard()
        let further = 61_000 + RetryLoopGuard.samePlaceMs + 1
        #expect(answers(&loop, at: [60_000, 61_000, further]) == [false, false, false])
        #expect(loop.retries == 1)
        // Backwards too: the user sought back before the next drop.
        #expect(answers(&loop, at: [10_000]) == [false])
        #expect(loop.retries == 1)
    }

    @Test("a retry that dies during its resume seek fails at the seek's target")
    func failureDuringResumeSeekIsAtItsTarget() {
        // The measured loop (2026-11-24): resume seek to 59 812 ms on a
        // cue-less truncated MKV, the engine still reading 5 174 ms.
        #expect(PlaybackRetryPolicy.failurePositionMs(stopPositionMs: 59_812, settlingTargetMs: nil, lastKnownMs: 5_174) == 59_812)
        #expect(PlaybackRetryPolicy.failurePositionMs(stopPositionMs: nil, settlingTargetMs: 59_812, lastKnownMs: 5_174) == 59_812)
        #expect(PlaybackRetryPolicy.failurePositionMs(stopPositionMs: nil, settlingTargetMs: nil, lastKnownMs: 41_000) == 41_000)
        // Fed to the guard, the three failures are one place: it gives up.
        var loop = RetryLoopGuard()
        let positions = [Int64(59_812), 59_812, 59_731].map {
            Int64(PlaybackRetryPolicy.failurePositionMs(stopPositionMs: $0, settlingTargetMs: nil, lastKnownMs: 5_174))
        }
        #expect(answers(&loop, at: positions) == [false, false, true])
        // And the retry resumes at the cut, not at 5 s.
        #expect(PlaybackRetryPolicy.resumeSeconds(lastKnownPositionMs: 59_812) == 59.812)
    }

    @Test("a paused player is never counted — its position cannot move")
    func pausedIsNotALoop() {
        var loop = RetryLoopGuard()
        #expect(answers(&loop, at: Array(repeating: 42_000, count: 10), paused: true).allSatisfy { !$0 })
        #expect(loop.retries == 0)
        // Playing again, the count starts from nothing.
        #expect(answers(&loop, at: [42_000, 42_000, 42_000]) == [false, false, true])
    }

    @Test("an open that never played fails at 0 and is bounded like any place")
    func neverOpened() {
        var loop = RetryLoopGuard()
        #expect(answers(&loop, at: [0, 0, 0]) == [false, false, true])
    }
}

/// `PlaybackRetryPolicy` — the decision half of `handlePlaybackError`, the
/// zone the B2 / B5 / B9 regressions came from. The presenter only runs the
/// effects of what this returns.
@Suite("Échec de lecture — nouvelle tentative")
struct PlaybackRetryPolicyTests {

    @Test("a first failure retries once, and pins the proxy only after a DIRECT failure")
    func firstFailureRetries() {
        #expect(PlaybackRetryPolicy.decide(didRetry: false, errorAlertShowing: false,
                                           retryPending: false, usingProxy: false)
                == .retry(noteDirectFailure: true))
        #expect(PlaybackRetryPolicy.decide(didRetry: false, errorAlertShowing: false,
                                           retryPending: false, usingProxy: true)
                == .retry(noteDirectFailure: false))
    }

    @Test("the retry budget is what decides — even an alert on screen cannot stop the first retry")
    func retryBudgetFirst() {
        // `recoverFromErrorIfNeeded` resets `didRetry` when a stalled open
        // recovers under the alert; the next failure is a fresh one.
        #expect(PlaybackRetryPolicy.decide(didRetry: false, errorAlertShowing: true,
                                           retryPending: true, usingProxy: false)
                == .retry(noteDirectFailure: true))
    }

    @Test("a late signal of a failure already handled is ignored")
    func lateSignalsIgnored() {
        // The alert is up: a trailing `.stopped` must not stack a second one.
        #expect(PlaybackRetryPolicy.decide(didRetry: true, errorAlertShowing: true,
                                           retryPending: false, usingProxy: false) == .ignore)
        // The retry is still readying the proxy: the failed attempt's own late
        // error is not the retry failing.
        #expect(PlaybackRetryPolicy.decide(didRetry: true, errorAlertShowing: false,
                                           retryPending: true, usingProxy: true) == .ignore)
    }

    @Test("the spent retry gives up, releasing the sticky proxy only when the last attempt used it")
    func givesUp() {
        #expect(PlaybackRetryPolicy.decide(didRetry: true, errorAlertShowing: false,
                                           retryPending: false, usingProxy: true)
                == .giveUp(releaseStickyProxy: true))
        #expect(PlaybackRetryPolicy.decide(didRetry: true, errorAlertShowing: false,
                                           retryPending: false, usingProxy: false)
                == .giveUp(releaseStickyProxy: false))
    }

    @Test("a retry resumes where playback dropped, but not before the first second")
    func resumePosition() {
        #expect(PlaybackRetryPolicy.resumeSeconds(lastKnownPositionMs: 0) == nil)
        #expect(PlaybackRetryPolicy.resumeSeconds(lastKnownPositionMs: 1000) == nil)
        #expect(PlaybackRetryPolicy.resumeSeconds(lastKnownPositionMs: 1001) == 1.001)
        #expect(PlaybackRetryPolicy.resumeSeconds(lastKnownPositionMs: 4_915_487) == 4915.487)
    }

    @Test("a first failure after a route change rebuilds on the current route")
    func routeChangeRebuilds() {
        #expect(PlaybackRetryPolicy.decide(didRetry: false, errorAlertShowing: false,
                                           retryPending: false, usingProxy: false,
                                           routeChanged: true) == .rebuildOnCurrentRoute)
        #expect(PlaybackRetryPolicy.decide(didRetry: false, errorAlertShowing: false,
                                           retryPending: false, usingProxy: true,
                                           routeChanged: true) == .rebuildOnCurrentRoute)
    }

    @Test("a route change after the spent retry gives up like any other failure")
    func routeChangeAfterRetryGivesUp() {
        #expect(PlaybackRetryPolicy.decide(didRetry: true, errorAlertShowing: false,
                                           retryPending: false, usingProxy: false,
                                           routeChanged: true) == .giveUp(releaseStickyProxy: false))
        #expect(PlaybackRetryPolicy.decide(didRetry: true, errorAlertShowing: true,
                                           retryPending: false, usingProxy: false,
                                           routeChanged: true) == .ignore)
    }

    @Test("the route changed when the negotiated stream is not on the base dialled now")
    func routeChangedCompare() throws {
        let lanStream = try #require(URL(string: "http://192.168.1.10:8899/Videos/1/stream"))
        let publicBase = try #require(URL(string: "https://media.example.com"))
        #expect(PlaybackRetryPolicy.routeChanged(negotiated: lanStream, currentDial: publicBase))
        let sameOrigin = try #require(URL(string: "http://192.168.1.10:8899"))
        #expect(!PlaybackRetryPolicy.routeChanged(negotiated: lanStream, currentDial: sameOrigin))
        let publicStream = try #require(URL(string: "https://media.example.com/Videos/1/stream?static=true"))
        #expect(!PlaybackRetryPolicy.routeChanged(negotiated: publicStream, currentDial: publicBase))
        // No dial known (a mock, no connection): never read as « the public route ».
        #expect(!PlaybackRetryPolicy.routeChanged(negotiated: lanStream, currentDial: nil))
    }

    @Test("a rebuild net with its budget spent gives up at once — never a retry outside the bound")
    func spentRecoveryBudgetGivesUp() {
        // Mid-film `didRetry` is false (every open renews it): without the flag
        // this would retry, and the retry's open would re-arm it — a loop of
        // re-negotiations the shared rebuild budget exists to prevent (PL-01).
        #expect(PlaybackRetryPolicy.decide(didRetry: false, errorAlertShowing: false,
                                           retryPending: false, usingProxy: false,
                                           recoveryExhausted: true) == .giveUp(releaseStickyProxy: false))
        #expect(PlaybackRetryPolicy.decide(didRetry: false, errorAlertShowing: false,
                                           retryPending: false, usingProxy: true,
                                           routeChanged: true,
                                           recoveryExhausted: true) == .giveUp(releaseStickyProxy: true))
    }

    @Test("a spent budget surfaces ONCE: a second net firing behind the alert is ignored")
    func spentRecoveryBudgetSurfacesOnce() {
        #expect(PlaybackRetryPolicy.decide(didRetry: false, errorAlertShowing: true,
                                           retryPending: false, usingProxy: false,
                                           recoveryExhausted: true) == .ignore)
        #expect(PlaybackRetryPolicy.decide(didRetry: false, errorAlertShowing: false,
                                           retryPending: true, usingProxy: false,
                                           recoveryExhausted: true) == .ignore)
    }

    @Test("a route rebuild reopens where playback dropped, else at the open's own resume point")
    func rebuildPosition() {
        #expect(PlaybackRetryPolicy.rebuildFromMs(lastKnownPositionMs: 4_915_487, startTime: 30) == 4_915_487)
        #expect(PlaybackRetryPolicy.rebuildFromMs(lastKnownPositionMs: 0, startTime: 1834.5) == 1_834_500)
        #expect(PlaybackRetryPolicy.rebuildFromMs(lastKnownPositionMs: 800, startTime: nil) == 0)
    }

    /// iPad du propriétaire, 21/11 : reconstruction à 817 s, le nouveau média
    /// s'ouvre puis se fige avant son premier tic — horloge à 0, saut de
    /// reprise jamais parti — et l'image figée reconstruisait « @ 0s » : le
    /// film repartait du début.
    @Test("a rebuild net reopens at the held position, never at a clock still reading 0")
    func netRebuildPosition() {
        let held = PlaybackReporter.heldPositionSeconds(
            endedAtMs: nil, pendingResumeSeconds: 817.302, settlingTargetMs: nil,
            engineClockReliable: true, lastKnownMs: 818_302
        )
        #expect(held == 817.302)
        #expect(PlaybackRetryPolicy.netRebuildFromMs(heldSeconds: held, clockMs: 0) == 817_302)
        // A re-anchor seek still settling: its target.
        #expect(PlaybackRetryPolicy.netRebuildFromMs(heldSeconds: 507.836, clockMs: 0) == 507_836)
        // Nothing held, clock healthy: the clock.
        #expect(PlaybackRetryPolicy.netRebuildFromMs(heldSeconds: nil, clockMs: 1_200_000) == 1_200_000)
        // Nothing held and the clock at 0 (a seek back to the start, rebuilt):
        // the start, not some older position.
        #expect(PlaybackRetryPolicy.netRebuildFromMs(heldSeconds: nil, clockMs: 0) == 0)
        #expect(PlaybackRetryPolicy.netRebuildFromMs(heldSeconds: .nan, clockMs: 4_000) == 4_000)
    }

    /// Recette 31/12 (A46) : serveur muet à 338 s, rendu 1 s après « Lecture
    /// impossible » — le film repartait à 0:00 et le point de reprise tombait à 0.
    @Test("a media that opens after the give-up never restarts a film in progress from 0")
    func lateOpenHoldsThePosition() {
        for seekable in [true, false] {
            #expect(PlaybackRetryPolicy.lateOpen(heldMs: 338_299, isSeekable: seekable, canRebuild: true) == .rebuild)
            // Budget spent: the alert stays, never the film from 0.
            #expect(PlaybackRetryPolicy.lateOpen(heldMs: 338_299, isSeekable: seekable, canRebuild: false) == .stayGivenUp)
        }
        // A first open from the start that only took long: it plays.
        #expect(PlaybackRetryPolicy.lateOpen(heldMs: 0, isSeekable: true, canRebuild: true) == .keep)
        #expect(PlaybackRetryPolicy.lateOpen(heldMs: 0, isSeekable: false, canRebuild: false) == .keep)
        #expect(PlaybackRetryPolicy.lateOpen(heldMs: 0, isSeekable: false, canRebuild: true) == .rebuild)
    }
}

/// La position jugée à l'arrêt. Mesuré le 2026-09-27 (« Le Rouge et le Noir »
/// ép. 2, recherche sur la fin bornée à `lengthMs − 250`) : EOF 0,3 s après la
/// recherche, puis `.stopped` avec `currentMs=0`. Lu comme « arrêté 41 min
/// avant la fin », donc comme une panne : nouvel essai 5 s avant la fin, et
/// sur l'Apple TV la fin rejouée en boucle, sans jamais se terminer.
@Suite("Fin de lecture — position à l'arrêt")
struct PlaybackStopPositionTests {

    private let runtime: Int32 = 2_503_936 // l'épisode mesuré

    @Test("Une recherche sur la fin qui tombe sur l'EOF est une fin, pas une panne")
    func seekIntoEOFIsAnEnd() {
        let position = PlaybackEndPolicy.stopPositionMs(
            engineMs: 0, lastKnownMs: 17_469, settlingSeekTargetMs: runtime - 250
        )
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 19.01,
            currentMs: position, lengthMs: Int64(runtime), mediaConfirmedOpen: true
        )
        #expect(decision == .ended)
    }

    @Test("Horloge remise à zéro sans recherche : la dernière position réelle compte")
    func zeroedClockFallsBackToLastKnown() {
        let position = PlaybackEndPolicy.stopPositionMs(
            engineMs: 0, lastKnownMs: runtime - 136, settlingSeekTargetMs: nil
        )
        #expect(position == Int64(runtime - 136))
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 6.18,
            currentMs: position, lengthMs: Int64(runtime), mediaConfirmedOpen: true
        )
        #expect(decision == .ended)
    }

    @Test("Le flux qui meurt en cours de film reste une panne")
    func midFilmDeathStaysUnexpected() {
        let position = PlaybackEndPolicy.stopPositionMs(
            engineMs: 0, lastKnownMs: 1_200_000, settlingSeekTargetMs: nil
        )
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 600,
            currentMs: position, lengthMs: Int64(runtime), mediaConfirmedOpen: true
        )
        #expect(decision == .unexpectedStop)
    }

    @Test("Une recherche en ARRIÈRE depuis la fin, interrompue, n'est pas une fin")
    func seekBackFromTheEndIsNotAnEnd() {
        // L'horloge tient encore l'ancienne position près de la fin : c'est la
        // cible qui dit où allait le moteur.
        let position = PlaybackEndPolicy.stopPositionMs(
            engineMs: runtime - 1_000, lastKnownMs: runtime - 1_000, settlingSeekTargetMs: 600_000
        )
        #expect(position == 600_000)
        let decision = PlaybackEndPolicy.decide(
            isTearingDown: false, secondsSincePlayStart: 600,
            currentMs: position, lengthMs: Int64(runtime), mediaConfirmedOpen: true
        )
        #expect(decision == .unexpectedStop)
    }

    @Test("Une horloge encore valide l'emporte sur une dernière position plus ancienne")
    func liveClockWinsOverOlderTick() {
        let position = PlaybackEndPolicy.stopPositionMs(
            engineMs: 2_503_800, lastKnownMs: 2_503_500, settlingSeekTargetMs: nil
        )
        #expect(position == 2_503_800)
    }
}

/// La reconstruction qui re-négocie un PlaybackInfo neuf (réveil, filet des
/// gels, recherche bloquée) : une seule à la fois, et tant qu'elle négocie
/// c'est elle qui possède la reprise — une défaillance du vieux moteur ne
/// doit pas lancer un second `play(media)` en parallèle.
@Suite("Reconstruction en cours — défaillances du moteur")
struct ReResolveGateTests {

    private func carriedOn(
        from resume: Int32 = 247_000, clockAtStart: Int32 = 247_000, lastTick: Int32,
        pictures: UInt64 = 360, elapsed: TimeInterval = 15, rate: Float = 1, length: Int32 = 600_000
    ) -> Int32 {
        ReResolveGate.carriedOnMs(from: resume, clock: .init(
            atStartMs: clockAtStart, lastTickMs: lastTick, picturesShown: pictures, elapsed: elapsed, rate: rate
        ), lengthMs: length)
    }

    /// Mesuré le 01/01/2027 : 247 → 262 pendant la renégociation, reprise à 247.
    @Test("L'ancien tampon a continué de jouer : le film rouvre où il en est")
    func carriesOnFromWhatWasSeen() {
        #expect(carriedOn(lastTick: 262_000) == 262_000)
        #expect(carriedOn(lastTick: 269_000, rate: 1.5) == 269_000)
        #expect(carriedOn(lastTick: 262_000, length: 0) == 262_000)
    }

    @Test("Une horloge qui ne prouve rien : le film rouvre d'où la reconstruction est partie")
    func unprovenClockIsNotFollowed() {
        // Remise à 0, immobile, en pause.
        #expect(carriedOn(clockAtStart: 0, lastTick: 0) == 247_000)
        #expect(carriedOn(lastTick: 247_000) == 247_000)
        // Reprise manquée ou saut en cours : elle n'était pas là au départ.
        #expect(carriedOn(clockAtStart: 3_000, lastTick: 250_000) == 247_000)
        #expect(carriedOn(clockAtStart: 320_000, lastTick: 262_000) == 247_000)
        // Plus vite que le temps écoulé.
        #expect(carriedOn(lastTick: 300_000, pictures: 5_000) == 247_000)
        // Décodeur figé : l'horloge monte seule, aucune image.
        #expect(carriedOn(lastTick: 262_000, pictures: 0) == 247_000)
        #expect(carriedOn(lastTick: 262_000, pictures: 40) == 247_000)
        // La fin du film.
        #expect(carriedOn(from: 585_000, clockAtStart: 585_000, lastTick: 595_000) == 585_000)
    }

    @Test("Une négociation ratée est redemandée une fois si la route a changé pendant qu'elle courait")
    func failedNegotiationIsAskedAgainOnlyOnAnotherRoute() {
        let lan = URL(string: "https://192.168.1.10:8920")
        let identity = URL(string: "https://movies.example.net")
        #expect(ReResolveGate.renegotiatesAfterFailure(dialAtStart: lan, dialNow: identity))
        #expect(ReResolveGate.renegotiatesAfterFailure(dialAtStart: identity, dialNow: lan))
        #expect(!ReResolveGate.renegotiatesAfterFailure(dialAtStart: identity, dialNow: identity))
        #expect(!ReResolveGate.renegotiatesAfterFailure(dialAtStart: nil, dialNow: nil))
    }

    @Test("Hors reconstruction, une défaillance du moteur va au chemin d'erreur")
    func idleGateAdmitsFailures() {
        let gate = ReResolveGate()
        #expect(!gate.isNegotiating)
        #expect(gate.admitsEngineFailure)
    }

    @Test("Pendant la négociation, une défaillance du vieux moteur est ignorée")
    func negotiationSwallowsOldEngineFailures() {
        var gate = ReResolveGate()
        let started = gate.begin()
        #expect(started)
        #expect(gate.isNegotiating)
        #expect(!gate.admitsEngineFailure)
    }

    @Test("Une seule reconstruction à la fois")
    func oneShot() {
        var gate = ReResolveGate()
        let first = gate.begin()
        let second = gate.begin()
        #expect(first)
        #expect(!second)
        #expect(gate.isNegotiating)
    }

    @Test("Négociation terminée : les défaillances du nouveau média comptent de nouveau")
    func endReopensTheErrorPath() {
        var gate = ReResolveGate()
        _ = gate.begin()
        gate.end()
        #expect(gate.admitsEngineFailure)
        let next = gate.begin() // et une reconstruction suivante est permise
        #expect(next)
    }

    @Test("Négociation échouée après un nouvel essai remplacé : l'alerte, pas le watchdog")
    func supersededRetrySurfaces() {
        #expect(ReResolveGate.onNegotiationFailed(supersededRetry: true, surfacingFailure: false,
                                                  engineStopped: false) == .surfaceError)
        #expect(ReResolveGate.onNegotiationFailed(supersededRetry: true, surfacingFailure: false,
                                                  engineStopped: true) == .surfaceError)
    }

    @Test("Négociation échouée d'une recherche bloquée : l'alerte, jamais un loader sans fin")
    func strandedSeekSurfaces() {
        #expect(ReResolveGate.onNegotiationFailed(supersededRetry: false, surfacingFailure: true,
                                                  engineStopped: false) == .surfaceError)
    }

    @Test("Négociation échouée d'un réveil : le watchdog, avec le média marqué arrêté si rien ne joue")
    func wakeArmsTheWatchdog() {
        // Moteur arrêté — y compris une erreur que la garde a tenue à l'écart
        // du chemin d'erreur : le watchdog doit voir un média mort.
        #expect(ReResolveGate.onNegotiationFailed(supersededRetry: false, surfacingFailure: false,
                                                  engineStopped: true) == .armWatchdog(markStopped: true))
        // Le média joue encore : réarmer seulement, sans effacer l'image.
        #expect(ReResolveGate.onNegotiationFailed(supersededRetry: false, surfacingFailure: false,
                                                  engineStopped: false) == .armWatchdog(markStopped: false))
    }
}

/// Défaut du 2026-11-19 : « Vous avez terminé {série} » ne veut dire qu'une
/// chose — il n'y a plus d'épisode à lire.
@Suite("Fin d'épisode : enchaînement, carte de fin de série ou fermeture")
struct EpisodeEndPolicyTests {

    @Test("Un épisode suivant existe : jamais la carte de fin de série")
    func neverTheCardWhileAnEpisodeRemains() {
        #expect(EpisodeEndPolicy.action(autoPlayNext: true, nextUpCancelled: false,
                                        hasNext: true, hasNavigator: true) == .playNext)
        // Lecture automatique coupée, ou compte à rebours annulé : on ferme.
        #expect(EpisodeEndPolicy.action(autoPlayNext: false, nextUpCancelled: false,
                                        hasNext: true, hasNavigator: true) == .close)
        #expect(EpisodeEndPolicy.action(autoPlayNext: true, nextUpCancelled: true,
                                        hasNext: true, hasNavigator: true) == .close)
    }

    @Test("Dernier épisode disponible : la carte ; hors série : fermeture")
    func theCardOnlyOnTheLastEpisode() {
        #expect(EpisodeEndPolicy.action(autoPlayNext: true, nextUpCancelled: false,
                                        hasNext: false, hasNavigator: true) == .endOfSeries)
        #expect(EpisodeEndPolicy.action(autoPlayNext: false, nextUpCancelled: false,
                                        hasNext: false, hasNavigator: true) == .endOfSeries)
        #expect(EpisodeEndPolicy.action(autoPlayNext: true, nextUpCancelled: false,
                                        hasNext: false, hasNavigator: false) == .close)
    }

    @Test("The sleep timer's pause came too late: the end waits, whatever it would have done")
    func theSleepTimerHoldsTheEnd() {
        for hasNext in [true, false] {
            for hasNavigator in [true, false] {
                #expect(EpisodeEndPolicy.action(autoPlayNext: true, nextUpCancelled: false, hasNext: hasNext,
                                                hasNavigator: hasNavigator, sleepPausePending: true) == .hold)
            }
        }
    }
}

/// `DamagedFilePolicy` — « Fichier endommagé » instead of « Lecture
/// impossible », only when the failure came back at the same place AND libVLC
/// said the container was broken there (owner's Apple TV 2026-11-30, Wakfu;
/// reproduced on the bench with « Abime »).
@Suite("Échec de lecture — fichier endommagé")
struct DamagedFilePolicyTests {
    /// The bench run: three stops at 149 636 ms of a 300 124 ms film, the
    /// marker 1.1 s before the last one.
    private func verdict(
        reason: PlaybackGiveUpReason = .samePlace,
        open: Bool = true,
        markerAge: TimeInterval? = 1.1,
        positionMs: Int64 = 149_636,
        lengthMs: Int64 = 300_124
    ) -> PlaybackFailureVerdict {
        DamagedFilePolicy.verdict(
            reason: reason, transportAnswered: open, secondsSinceDamageMarker: markerAge,
            positionMs: positionMs, lengthMs: lengthMs
        )
    }

    @Test("same place + a damage marker = a damaged file, resumed 30 s further")
    func damagedFile() {
        #expect(verdict() == .damagedFile(positionMs: 149_636, resumeFromMs: 179_636))
        // The first pass of the bench run: the marker 8.5 s before the stop.
        #expect(verdict(markerAge: 8.5) == .damagedFile(positionMs: 149_636, resumeFromMs: 179_636))
    }

    @Test("same place without a marker stays « Lecture impossible » (a truncated file)")
    func samePlaceWithoutMarker() {
        #expect(verdict(markerAge: nil) == .generic)
    }

    @Test("a marker with any other give-up stays « Lecture impossible »")
    func markerWithoutSamePlace() {
        #expect(verdict(reason: .retryFailed) == .generic)
        #expect(verdict(reason: .recoveryExhausted) == .generic)
    }

    @Test("a stream that never opened is a transport failure, marker or not")
    func neverOpened() {
        #expect(verdict(open: false) == .generic)
    }

    @Test("a marker older than the window does not explain the failure")
    func markerWindow() {
        #expect(verdict(markerAge: DamagedFilePolicy.markerWindow) != .generic)
        #expect(verdict(markerAge: DamagedFilePolicy.markerWindow + 0.1) == .generic)
        // A clock that went backwards is not « just now ».
        #expect(verdict(markerAge: -1) == .generic)
    }

    @Test("« Reprendre plus loin » is not offered past the end, nor without a length")
    func resumeFurther() {
        #expect(DamagedFilePolicy.resumeFurtherMs(failureMs: 290_000, lengthMs: 1_500_000) == 320_000)
        // The resume seek clamps to length − 5 s: a target there is not further on.
        #expect(DamagedFilePolicy.resumeFurtherMs(failureMs: 265_000, lengthMs: 300_000) == nil)
        #expect(DamagedFilePolicy.resumeFurtherMs(failureMs: 264_999, lengthMs: 300_000) == 294_999)
        #expect(DamagedFilePolicy.resumeFurtherMs(failureMs: 100_000, lengthMs: 0) == nil)
        // The alert then keeps the verdict, without the button.
        #expect(verdict(positionMs: 290_000) == .damagedFile(positionMs: 290_000, resumeFromMs: nil))
    }

    @Test("a second failure 30 s further is a new place, with its own verdict")
    func secondDamageFurtherOn() {
        var loop = RetryLoopGuard()
        let first = [Int64(149_636), 149_636, 149_636].map { loop.isSpent(at: $0, paused: false) }
        #expect(first == [false, false, true])
        // « Reprendre plus loin » starts a fresh guard; but even the old one
        // counts 30 s further as a new place.
        #expect(loop.isSpent(at: 179_636, paused: false) == false)
        #expect(verdict(positionMs: 181_000) == .damagedFile(positionMs: 181_000, resumeFromMs: 211_000))
    }
}

/// Review round 1 of « Fichier endommagé »: Watch Together, and the fallbacks
/// of « Reprendre plus loin » / a late signal after the same-place give-up.
@Suite("Échec de lecture — fichier endommagé, groupe et replis")
struct DamagedFileFallbackTests {

    @Test("in a Watch Together group the message stands, without « Reprendre plus loin »")
    func noSoloJumpInAGroup() {
        let verdict = DamagedFilePolicy.verdict(
            reason: .samePlace, transportAnswered: true, secondsSinceDamageMarker: 1.1,
            positionMs: 149_636, lengthMs: 300_124, inGroup: true
        )
        #expect(verdict == .damagedFile(positionMs: 149_636, resumeFromMs: nil))
    }

    @Test("a fallback after « Reprendre plus loin » reopens past the damage, not in it")
    func fallbackReopensPastTheDamage() throws {
        // `resumePastDamage` writes the jump target into `lastKnownPositionMs`:
        // an open watchdog before the resume seek has no stop position and no
        // settling target, so that is where it fails — and where a retry or a
        // route rebuild reopens.
        let target = try #require(DamagedFilePolicy.resumeFurtherMs(failureMs: 149_636, lengthMs: 300_124))
        let failedAt = PlaybackRetryPolicy.failurePositionMs(
            stopPositionMs: nil, settlingTargetMs: nil, lastKnownMs: Int32(target)
        )
        #expect(failedAt == 179_636)
        #expect(PlaybackRetryPolicy.resumeSeconds(lastKnownPositionMs: failedAt) == 179.636)
        #expect(PlaybackRetryPolicy.rebuildFromMs(lastKnownPositionMs: failedAt, startTime: nil) == 179_636)
    }

    @Test("with `didRetry` spent at the same-place give-up, a failed negotiation gives up and a late signal is ignored")
    func spentRetryAfterTheGiveUp() {
        // « Reprendre plus loin »'s negotiation fails: the alert is gone, no
        // retry is pending — « Lecture impossible », not a retry of the
        // released session.
        #expect(PlaybackRetryPolicy.decide(
            didRetry: true, errorAlertShowing: false, retryPending: false, usingProxy: false
        ) == .giveUp(releaseStickyProxy: false))
        // The trailing `.stopped` of an `.error` give-up, alert on screen:
        // nothing — no second release, upload or alert.
        #expect(PlaybackRetryPolicy.decide(
            didRetry: true, errorAlertShowing: true, retryPending: false, usingProxy: true
        ) == .ignore)
    }
}
