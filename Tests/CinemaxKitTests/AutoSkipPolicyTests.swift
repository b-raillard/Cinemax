import Testing
import Foundation
import JellyfinAPI
@testable import Cinemax

/// Verrouille le saut automatique d'intro / de générique (#160).
///
/// Les deux réglages sont OPT-IN : tout éteint, la politique répond `.none`
/// quelle que soit l'entrée, et les présentateurs se comportent au bit près
/// comme avant. Le reste est ce qui empêche l'automatisme de faire pire que
/// le bouton : une seule action par segment, jamais en pause, jamais dans un
/// groupe « Regarder ensemble ».
@Suite("Saut automatique — politique")
struct AutoSkipPolicyTests {

    private func decide(
        _ type: MediaSegmentType?,
        intro: Bool = true, credits: Bool = true, recap: Bool = true,
        alreadySkipped: Bool = false, isPlaying: Bool = true,
        inGroup: Bool = false, canHandOff: Bool = false,
        remaining: Double = 60, isEpisode: Bool = true
    ) -> AutoSkipPolicy.Action {
        AutoSkipPolicy.decide(
            segmentType: type, autoSkip: .init(intro: intro, credits: credits, recap: recap),
            alreadySkipped: alreadySkipped, isPlaying: isPlaying,
            inSyncPlayGroup: inGroup,
            handOff: canHandOff ? .init(secondsRemaining: remaining, isEpisode: isEpisode) : nil
        )
    }

    @Test("Tout éteint : jamais d'action, pour aucun segment")
    func offMeansNone() {
        #expect(decide(.intro, intro: false, credits: false) == .none)
        #expect(decide(.outro, intro: false, credits: false, canHandOff: true) == .none)
    }

    @Test("Intro activée : saut à la fin du segment")
    func introSeeks() {
        #expect(decide(.intro, credits: false) == .seekToEnd)
    }

    @Test("Le réglage intro ne touche pas au générique, et réciproquement")
    func togglesAreIndependent() {
        #expect(decide(.outro, intro: true, credits: false) == .none)
        #expect(decide(.intro, intro: false, credits: true) == .none)
    }

    @Test("Résumé activé : saut à sa fin, avec son propre réglage")
    func recapSeeks() {
        #expect(decide(.recap, intro: false, credits: false) == .seekToEnd)
        #expect(decide(.recap, recap: false) == .none)
        #expect(decide(.intro, intro: false) == .none)
        #expect(decide(.outro, credits: false) == .none)
    }

    @Test("Un résumé n'est jamais un générique : pas d'enchaînement, même près de la fin")
    func recapNeverHandsOff() {
        #expect(decide(.recap, canHandOff: true, remaining: 60) == .seekToEnd)
        #expect(decide(.recap, canHandOff: true, remaining: 600, isEpisode: false) == .seekToEnd)
    }

    @Test("Résumé : déjà sauté, en pause ou en groupe, rien")
    func recapRefusals() {
        #expect(decide(.recap, alreadySkipped: true) == .none)
        #expect(decide(.recap, isPlaying: false) == .none)
        #expect(decide(.recap, inGroup: true) == .none)
    }

    @Test("Générique avec épisode suivant : enchaînement immédiat")
    func creditsHandOff() {
        #expect(decide(.outro, canHandOff: true) == .handOffToNext)
    }

    @Test("Générique sans suivant : saut à la fin, la fin de lecture ordinaire prend le relais")
    func creditsWithoutNextSeeks() {
        #expect(decide(.outro, canHandOff: false) == .seekToEnd)
    }

    @Test("Générique détecté 13 min avant la fin : pas d'enchaînement, saut à la fin du segment")
    func creditsTooEarlyDoNotHandOff() {
        // Mesuré le 2026-09-04 : un générique ouvert 788 s avant la fin. Enchaîner
        // là laissait 13 minutes non vues et rapportait l'arrêt au début du segment.
        #expect(decide(.outro, canHandOff: true, remaining: 788) == .seekToEnd)
    }

    @Test("Le plafond du compte à rebours borne l'enchaînement, au même seuil")
    func handOffObeysTheCountdownCap() {
        let cap = NextUpCountdownPolicy.episodeMaxSeconds
        #expect(decide(.outro, canHandOff: true, remaining: cap) == .handOffToNext)
        #expect(decide(.outro, canHandOff: true, remaining: cap + 1) == .seekToEnd)
        // Durée inconnue ou déjà dépassée : jamais d'enchaînement anticipé.
        #expect(decide(.outro, canHandOff: true, remaining: 0) == .seekToEnd)
        #expect(decide(.outro, canHandOff: true, remaining: -5) == .seekToEnd)
    }

    @Test("Un film (« Tout lire ») n'a pas de plafond : son générique peut durer dix minutes")
    func filmCreditsHaveNoCap() {
        #expect(decide(.outro, canHandOff: true, remaining: 600, isEpisode: false) == .handOffToNext)
    }

    @Test("L'intro ne dépend pas du temps restant")
    func introIgnoresRemaining() {
        #expect(decide(.intro, credits: false, remaining: 3000) == .seekToEnd)
    }

    @Test("Un segment déjà sauté ne l'est pas deux fois (retour arrière dans l'intro)")
    func onlyOnce() {
        #expect(decide(.intro, alreadySkipped: true) == .none)
        #expect(decide(.outro, alreadySkipped: true, canHandOff: true) == .none)
    }

    @Test("En pause : rien ne bouge")
    func pausedIsSilent() {
        #expect(decide(.intro, isPlaying: false) == .none)
    }

    @Test("Dans un groupe SyncPlay : le groupe possède la tête de lecture")
    func groupIsSilent() {
        #expect(decide(.intro, inGroup: true) == .none)
        #expect(decide(.outro, inGroup: true, canHandOff: true) == .none)
    }

    @Test("Type inconnu ou absent : laissé tranquille")
    func unknownTypeIsSilent() {
        #expect(decide(nil) == .none)
        #expect(decide(.preview) == .none)
        #expect(decide(.commercial) == .none)
    }

    @Test("La clé d'identité distingue type et début")
    func keyIdentity() {
        #expect(AutoSkipPolicy.key(type: .intro, startTicks: 10) == AutoSkipPolicy.key(type: .intro, startTicks: 10))
        #expect(AutoSkipPolicy.key(type: .intro, startTicks: 10) != AutoSkipPolicy.key(type: .outro, startTicks: 10))
        #expect(AutoSkipPolicy.key(type: .intro, startTicks: 10) != AutoSkipPolicy.key(type: .intro, startTicks: 11))
    }

    @Test("Préférences : clé absente ⇒ défaut (éteint), clé posée ⇒ lue")
    func preferencesRead() {
        let suite = "AutoSkipPolicyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AutoSkipPreferences.current(defaults: defaults) == .off)
        defaults.set(true, forKey: SettingsKey.autoSkipIntro)
        #expect(AutoSkipPreferences.current(defaults: defaults) == AutoSkipPreferences(intro: true, credits: false, recap: false))
        defaults.set(true, forKey: SettingsKey.autoSkipRecap)
        #expect(AutoSkipPreferences.current(defaults: defaults) == AutoSkipPreferences(intro: true, credits: false, recap: true))
    }
}

/// What a segment puts on screen, tick by tick: the choice the VLC presenter
/// made inline in `updateSkipButton`, pinned as it stood.
@Suite("Segment — ce qui s'affiche")
struct SkipSegmentPresentationTests {

    private func segment(_ type: MediaSegmentType?, _ start: Double?, _ end: Double?) -> MediaSegmentDto {
        MediaSegmentDto(endTicks: end.map { Int($0 * 10_000_000) }, startTicks: start.map { Int($0 * 10_000_000) }, type: type)
    }

    private func decide(
        _ type: MediaSegmentType?, autoSkip: AutoSkipPreferences = .off, alreadySkipped: Bool = false,
        isPlaying: Bool = true, resuming: Bool = false, inGroup: Bool = false, canChain: Bool = true,
        remaining: Double = 60, isEpisode: Bool = true, opening: Bool = false, isLive: Bool = false
    ) -> SkipSegmentPresentation {
        SkipSegmentPresentation.decide(.init(
            segmentType: type, autoSkip: autoSkip, alreadySkipped: alreadySkipped, isPlaying: isPlaying,
            startSeekPending: resuming, inSyncPlayGroup: inGroup, canChain: canChain, secondsRemaining: remaining, isEpisode: isEpisode,
            openingOnScreen: opening, isLive: isLive
        ))
    }

    private let both = AutoSkipPreferences(intro: true, credits: true, recap: false)

    @Test("nothing is skipped by itself before the resume seek has left")
    func resumeSeekPending() {
        let all = AutoSkipPreferences(intro: true, credits: true, recap: true)
        for type in [MediaSegmentType.recap, .intro, .outro] {
            if case .autoSkip = decide(type, autoSkip: all, resuming: true) { Issue.record("\(type) skipped") }
            guard case .autoSkip = decide(type, autoSkip: all) else { Issue.record("\(type) not skipped"); continue }
        }
    }

    @Test("a segment runs from its start to one second before its end")
    func window() {
        let segments = [segment(.intro, 10, 40)]
        func at(_ time: Double) -> Double? { SkipSegmentPresentation.activeSegment(in: segments, at: time)?.end }
        #expect(at(9.99) == nil)
        #expect(at(10) == 40)
        #expect(at(38.99) == 40)
        #expect(at(39) == nil)
        #expect(at(40) == nil)
    }

    @Test("a segment with no start opens at 0; one with no end, or one too short, never shows")
    func brokenBounds() {
        #expect(SkipSegmentPresentation.activeSegment(in: [segment(.intro, nil, 30)], at: 0)?.end == 30)
        #expect(SkipSegmentPresentation.activeSegment(in: [segment(.intro, 5, nil)], at: 6) == nil)
        #expect(SkipSegmentPresentation.activeSegment(in: [segment(.intro, 30, 10)], at: 20) == nil)
        #expect(SkipSegmentPresentation.activeSegment(in: [segment(.intro, 5, 6)], at: 5) == nil)
        #expect(SkipSegmentPresentation.activeSegment(in: [], at: 5) == nil)
    }

    @Test("two overlapping segments: the first in the server's order")
    func firstWins() {
        let segments = [segment(.outro, 100, 200), segment(.intro, 50, 150)]
        #expect(SkipSegmentPresentation.activeSegment(in: segments, at: 120)?.segment.type == .outro)
        #expect(SkipSegmentPresentation.activeSegment(in: segments, at: 60)?.segment.type == .intro)
    }

    @Test("two segments of the same type: the one under the playhead, whose end is ahead of it")
    func twoOfTheSameType() {
        let segments = [segment(.outro, 540, 599), segment(.outro, 700, 760)]
        func end(_ time: Double) -> Double? { SkipSegmentPresentation.activeSegment(in: segments, at: time)?.end }
        #expect(end(550) == 599)
        #expect(end(710) == 760)
        // Between the two, and in the second one's last second: nowhere to go.
        #expect(end(650) == nil)
        #expect(end(759.5) == nil)
    }

    @Test("an intro, or a type nobody knows: the button")
    func button() {
        #expect(decide(.intro) == .skipButton)
        #expect(decide(nil) == .skipButton)
        #expect(decide(.preview, autoSkip: both) == .skipButton)
    }

    @Test("a recap: its own button, never the next-up card")
    func recap() {
        #expect(decide(.recap) == .skipButton)
        #expect(decide(.recap, remaining: 60) == .skipButton)
        #expect(decide(.recap, remaining: 600, isEpisode: false) == .skipButton)
        #expect(decide(.recap, opening: true) == .unchanged)
        let on = AutoSkipPreferences(intro: false, credits: false, recap: true)
        #expect(decide(.recap, autoSkip: on, remaining: 60) == .autoSkip(.seekToEnd))
        #expect(decide(.recap, autoSkip: on, alreadySkipped: true) == .skipButton)
    }

    @Test("each type has its own words; an unknown one keeps the credits'")
    func words() {
        #expect(SkipSegmentPresentation.buttonKey(for: .intro) == "player.skipIntro")
        #expect(SkipSegmentPresentation.buttonKey(for: .recap) == "player.skipRecap")
        #expect(SkipSegmentPresentation.buttonKey(for: .outro) == "player.skipCredits")
        #expect(SkipSegmentPresentation.buttonKey(for: nil) == "player.skipCredits")
        #expect(SkipSegmentPresentation.skippedKey(for: .intro) == "player.autoSkipped.intro")
        #expect(SkipSegmentPresentation.skippedKey(for: .recap) == "player.autoSkipped.recap")
        #expect(SkipSegmentPresentation.skippedKey(for: .outro) == "player.autoSkipped.credits")
    }

    // MARK: A recap beside an intro

    /// The type and end of what is active at `time`, as « intro→90 ».
    private func active(_ segments: [MediaSegmentDto], _ time: Double) -> String? {
        SkipSegmentPresentation.activeSegment(in: SkipSegmentPresentation.timeline(segments), at: time)
            .map { "\($0.segment.type?.rawValue ?? "?")→\(Int($0.end))" }
    }

    @Test("recap glued to the intro: no second without a button between the two")
    func gluedRecapThenIntro() {
        let segments = [segment(.intro, 60, 90), segment(.recap, 0, 60)]
        #expect(active(segments, 58.9) == "Recap→60")
        // The recap's last second already belongs to the intro.
        #expect(active(segments, 59) == "Intro→90")
        #expect(active(segments, 59.99) == "Intro→90")
        #expect(active(segments, 60) == "Intro→90")
        #expect(active(segments, 89) == nil)
    }

    @Test("a gap under a second is glued too, a longer one is not")
    func nearlyGlued() {
        let near = [segment(.recap, 0, 60), segment(.intro, 60.8, 90)]
        for time in [59, 60, 60.5, 60.8] { #expect(active(near, time) == "Intro→90", "\(time)") }
        let far = [segment(.recap, 0, 60), segment(.intro, 65, 90)]
        #expect(active(far, 59) == nil)
        #expect(active(far, 62) == nil)
        #expect(active(far, 65) == "Intro→90")
    }

    @Test("intro then recap, glued: the same the other way round")
    func gluedIntroThenRecap() {
        let segments = [segment(.intro, 0, 30), segment(.recap, 30, 75)]
        #expect(active(segments, 28) == "Intro→30")
        #expect(active(segments, 29.5) == "Recap→75")
        #expect(active(segments, 30) == "Recap→75")
    }

    @Test("overlap: the recap gives way, so one skip never lands inside the other")
    func overlap() {
        let recapFirst = [segment(.recap, 0, 70), segment(.intro, 60, 90)]
        #expect(active(recapFirst, 10) == "Recap→60")
        #expect(active(recapFirst, 65) == "Intro→90")
        let introFirst = [segment(.recap, 50, 120), segment(.intro, 0, 60)]
        #expect(active(introFirst, 55) == "Intro→60")
        #expect(active(introFirst, 60) == "Recap→120")
    }

    @Test("one inside the other: the intro and the credits stand as they always did")
    func containment() {
        #expect(active([segment(.recap, 5, 40), segment(.intro, 0, 60)], 20) == "Intro→60")
        let around = [segment(.recap, 0, 120), segment(.intro, 30, 60)]
        #expect(active(around, 10) == "Recap→30")
        #expect(active(around, 40) == "Intro→60")
        #expect(active(around, 70) == "Recap→120")
        #expect(active([segment(.recap, 1000, 1400), segment(.outro, 1300, 1400)], 1350) == "Outro→1400")
    }

    @Test("a scrap of recap left by an overlap shows nothing")
    func scraps() {
        #expect(active([segment(.recap, 0, 64), segment(.intro, 0, 60)], 61) == nil)
        #expect(active([segment(.recap, 0, 66), segment(.intro, 0, 60)], 61) == "Recap→66")
    }

    @Test("intro and credits alone: the timeline is what the server sent")
    func untouchedWithoutRecap() {
        let segments = [segment(.outro, 100, 200), segment(.intro, 50, 150), segment(.intro, 5, nil)]
        #expect(SkipSegmentPresentation.timeline(segments) == segments)
        // Glued or not, their last second still shows nothing.
        #expect(active([segment(.intro, 0, 30), segment(.outro, 30, 60)], 29.5) == nil)
    }

    @Test("credits with a next item: the card inside the countdown window, the button outside it")
    func card() {
        #expect(decide(.outro) == .nextUpCard)
        #expect(decide(.outro, remaining: 120) == .nextUpCard)
        #expect(decide(.outro, remaining: 120.5) == .skipButton)
        #expect(decide(.outro, remaining: 0) == .skipButton)
        #expect(decide(.outro, remaining: 788, isEpisode: false) == .nextUpCard)
        #expect(decide(.outro, canChain: false) == .skipButton)
        #expect(decide(.outro, isLive: true) == .skipButton)
        // Paused, or in a group: the card stands, only auto-skip refuses.
        #expect(decide(.outro, autoSkip: both, isPlaying: false) == .nextUpCard)
        #expect(decide(.outro, autoSkip: both, inGroup: true) == .nextUpCard)
    }

    @Test("auto-skip comes before everything, the opening screen included")
    func autoSkip() {
        #expect(decide(.intro, autoSkip: both) == .autoSkip(.seekToEnd))
        #expect(decide(.outro, autoSkip: both) == .autoSkip(.handOffToNext))
        #expect(decide(.outro, autoSkip: both, canChain: false) == .autoSkip(.seekToEnd))
        #expect(decide(.outro, autoSkip: both, remaining: 788) == .autoSkip(.seekToEnd))
        #expect(decide(.intro, autoSkip: both, opening: true) == .autoSkip(.seekToEnd))
    }

    @Test("a segment already skipped once falls back to the button or the card")
    func skippedOnce() {
        #expect(decide(.intro, autoSkip: both, alreadySkipped: true) == .skipButton)
        #expect(decide(.outro, autoSkip: both, alreadySkipped: true) == .nextUpCard)
    }

    @Test("the opening screen holds both back")
    func opening() {
        #expect(decide(.intro, opening: true) == .unchanged)
        #expect(decide(.outro, opening: true) == .unchanged)
    }
}

/// « Passer l'intro / le générique » slides in and out only when the segment
/// itself comes and goes (or the user presses it); every reset, auto-skip and
/// hand-off to the countdown card stays instant (spec 2026-11-14, `lecteur`).
@Suite("Bouton « Passer » — animation")
struct SkipButtonPresentationTests {
    @Test("animates only inside a segment, never with motion off")
    func skipButtonAnimatesOnlyInsideASegment() {
        let animated: [SkipButtonChange] = [.segmentEntered, .segmentLeft, .userSkipped]
        let instant: [SkipButtonChange] = [.setup, .itemReset, .invalidTime, .autoSkipped, .handedToNextUpCard]
        for change in animated {
            #expect(SkipButtonPresentation.animates(change, motionEnabled: true), "\(change)")
        }
        for change in instant {
            #expect(!SkipButtonPresentation.animates(change, motionEnabled: true), "\(change)")
        }
        for change in animated + instant {
            #expect(!SkipButtonPresentation.animates(change, motionEnabled: false), "\(change)")
        }
    }
}

/// The two prompts of the bottom-right corner while the HUD is up.
@Suite("Coin du lecteur : carte « Épisode suivant » et bouton « Passer »")
struct CornerPromptPolicyTests {
    @Test("slides with the HUD's fade, only on screen and with motion on")
    func slides() {
        #expect(CornerPromptPolicy.slides(hudFades: true, promptOnScreen: true, motionEnabled: true))
        #expect(!CornerPromptPolicy.slides(hudFades: true, promptOnScreen: true, motionEnabled: false))
        #expect(!CornerPromptPolicy.slides(hudFades: true, promptOnScreen: false, motionEnabled: true))
        #expect(!CornerPromptPolicy.slides(hudFades: false, promptOnScreen: true, motionEnabled: true))
    }

    @Test("appearing takes the focus over bare video only, once")
    func focus() {
        #expect(CornerPromptPolicy.takesFocus(justAppeared: true, hudHidden: true))
        #expect(!CornerPromptPolicy.takesFocus(justAppeared: true, hudHidden: false))
        #expect(!CornerPromptPolicy.takesFocus(justAppeared: false, hudHidden: true))
    }

    @Test("the card is raised while the controls are up, except in table mode")
    func raisesCard() {
        #expect(CornerPromptPolicy.raisesCard(controlsUp: true, tableMode: false))
        #expect(!CornerPromptPolicy.raisesCard(controlsUp: false, tableMode: false))
        #expect(!CornerPromptPolicy.raisesCard(controlsUp: true, tableMode: true))
        #expect(!CornerPromptPolicy.raisesCard(controlsUp: false, tableMode: true))
    }

    @Test("the card's buttons: side by side in the usual width while they fit")
    func buttonsSideBySide() {
        #expect(CornerPromptPolicy.sideBySideCardWidth(needed: 294, shortHeight: false) == 320)
        #expect(CornerPromptPolicy.sideBySideCardWidth(needed: 294, shortHeight: true) == 320)
        #expect(CornerPromptPolicy.sideBySideCardWidth(needed: 320, shortHeight: false) == 320)
    }

    @Test("large text: stacked in portrait, a wider card where the height is short")
    func buttonsAtLargeText() {
        #expect(CornerPromptPolicy.sideBySideCardWidth(needed: 334, shortHeight: false) == nil)
        #expect(CornerPromptPolicy.sideBySideCardWidth(needed: 478.7, shortHeight: true) == 479)
        #expect(CornerPromptPolicy.sideBySideCardWidth(needed: 561, shortHeight: true) == nil)
    }
}
