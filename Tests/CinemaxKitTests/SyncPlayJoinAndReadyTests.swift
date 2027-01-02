import Foundation
import os
import Testing
@testable import Cinemax
@testable import CinemaxKit

// MARK: - D2 — where a joiner opens

/// The position a participant opens at when a Watch Together queue names an
/// item. Measured on device 2026-09-06: the joiner opened at **its own** resume
/// (12:33) while the group carried 3:39, and nothing ever corrected the 9-minute
/// gap — the two people watched different parts of the film with no signal.
@Suite("SyncPlayJoinStart — la position du groupe fait autorité")
struct SyncPlayJoinStartTests {

    @Test("Une demande hors groupe garde la reprise locale")
    func nonGroupRequestKeepsLocalResume() {
        #expect(SyncPlayJoinStart.startSeconds(groupStartTicks: nil, localResumeSeconds: 409.2) == 409.2)
        #expect(SyncPlayJoinStart.startSeconds(groupStartTicks: nil, localResumeSeconds: nil) == nil)
    }

    @Test("La position du groupe l'emporte sur la reprise locale")
    func groupPositionWinsOverLocalResume() {
        // 3:39 en ticks Jellyfin (10 000 ticks par milliseconde).
        let groupTicks = 2_191_333_835
        let start = SyncPlayJoinStart.startSeconds(groupStartTicks: groupTicks, localResumeSeconds: 753.4)
        #expect(start != nil)
        #expect(abs(start! - 219.13) < 0.01)
    }

    /// Le cœur du défaut : un groupe qui commence au début porte la position 0,
    /// et 0 doit battre une reprise locale de 12:33. Traiter 0 comme « pas de
    /// position » est exactement ce qui laissait le joignant sur son générique
    /// de fin.
    @Test("Un groupe à 0 l'emporte AUSSI — c'est le cas qui a produit le défaut")
    func groupAtZeroStillWins() {
        #expect(SyncPlayJoinStart.startSeconds(groupStartTicks: 0, localResumeSeconds: 753.4) == nil)
    }

    @Test("Une position négative est traitée comme le début")
    func negativeTicksAreTreatedAsStart() {
        #expect(SyncPlayJoinStart.startSeconds(groupStartTicks: -5, localResumeSeconds: 753.4) == nil)
    }

    /// Ouverte en même temps que le titre du groupe, la salle d'attente faisait
    /// fermer la fiche qui portait le lecteur : il jouait hors d'atteinte.
    @Test("Rejoindre n'ouvre la salle d'attente que si le groupe n'a rien à lire", arguments: [
        (.idle, nil, true), (.idle, "film", false), (.waiting, nil, false),
        (.playing, nil, false), (.paused, nil, false)
    ] as [(SyncPlayGroupState, String?, Bool)])
    func joinOpensTheLobbyOnlyForAnIdleGroup(state: SyncPlayGroupState, queued: String?, opens: Bool) {
        #expect(SyncPlayJoinStart.opensLobby(groupState: state, queuedItemId: queued) == opens)
    }

    /// L'hôte qui OUVRE une séance sur un film entamé : la file du groupe part
    /// de sa reprise, pas de zéro. Partir de zéro écrasait définitivement son
    /// point de reprise côté serveur (« 4m restantes » → « 12m restantes »).
    @Test("La file créée par l'hôte part de SA reprise, pas de zéro")
    func hostQueueStartsAtOwnResume() {
        #expect(SyncPlayJoinStart.queueStartTicks(resumeTicks: 6_600_000_000) == 6_600_000_000)
        #expect(SyncPlayJoinStart.queueStartTicks(resumeTicks: nil) == 0)
        #expect(SyncPlayJoinStart.queueStartTicks(resumeTicks: -1) == 0)
    }
}

// MARK: - D3 — re-announcing readiness after a seek

/// Records what actually reached the server. `OSAllocatedUnfairLock` rather
/// than `NSLock`: the protocol method is `async`, where `NSLock.lock()` is
/// unavailable.
private final class RecordingSyncPlayAPI: SyncPlayAPI, @unchecked Sendable {
    struct Report { let ticks: Int; let isPlaying: Bool; let entry: String? }
    private let store = OSAllocatedUnfairLock<[Report]>(initialState: [])

    private let joins = OSAllocatedUnfairLock<[String]>(initialState: [])
    private let leaves = OSAllocatedUnfairLock<Int>(initialState: 0)

    var ready: [Report] { store.withLock { $0 } }
    var joined: [String] { joins.withLock { $0 } }
    var left: Int { leaves.withLock { $0 } }
    func reset() {
        store.withLock { $0.removeAll() }
        joins.withLock { $0.removeAll() }
        leaves.withLock { $0 = 0 }
    }

    private let failingJoins = OSAllocatedUnfairLock<Int>(initialState: 0)
    /// The next `count` joins throw (after being recorded).
    func failNextJoins(_ count: Int) { failingJoins.withLock { $0 = count } }

    func syncPlayJoinGroup(groupId: String) async throws {
        joins.withLock { $0.append(groupId) }
        let fails = failingJoins.withLock { left -> Bool in
            guard left > 0 else { return false }
            left -= 1
            return true
        }
        if fails { throw URLError(.badServerResponse) }
        await joinEcho.withLock { $0 }?()
    }

    /// What the socket delivers before a join's own answer.
    private let joinEcho = OSAllocatedUnfairLock<(@MainActor @Sendable () -> Void)?>(initialState: nil)
    func beforeJoinAnswers(_ deliver: @escaping @MainActor @Sendable () -> Void) { joinEcho.withLock { $0 = deliver } }
    func syncPlayLeaveGroup() async throws { leaves.withLock { $0 += 1 } }

    /// What the socket delivers before the creation's own answer.
    private let echo = OSAllocatedUnfairLock<(@MainActor @Sendable () -> Void)?>(initialState: nil)
    func beforeNewGroupAnswers(_ deliver: @escaping @MainActor @Sendable () -> Void) { echo.withLock { $0 = deliver } }
    func syncPlayNewGroup(name: String) async throws { await echo.withLock { $0 }?() }

    func syncPlayReady(positionTicks: Int, isPlaying: Bool, playlistItemId: String?) async throws {
        store.withLock { $0.append(Report(ticks: positionTicks, isPlaying: isPlaying, entry: playlistItemId)) }
    }
}

/// `reportReady` is fire-and-forget (`Task { … }`), so give the hop a bounded
/// chance to land rather than asserting on the same turn of the run loop.
@MainActor
private func settle(until condition: @MainActor () -> Bool, tries: Int = 50) async {
    for _ in 0..<tries {
        if condition() { return }
        await Task.yield()
    }
}

/// A seek puts the whole group into `Waiting` server-side, and the server only
/// leaves it when every participant re-announces readiness. Measured on device
/// 2026-09-06: after a ±10 s seek both clients went `Playing → Waiting` in the
/// same millisecond and **neither ever sent `Ready` again** — a full-screen
/// "En attente d'un participant" veil for at least 7 min 41 s over a picture
/// playing normally, ended by tearing the players down rather than by the app.
/// Parent of every suite driving `SyncPlayController.shared`: `.serialized` is
/// only honoured INSIDE a suite, so two sibling suites each marked serialized
/// still interleave at their `await`s over the one shared controller (review
/// of audit lot 7). Nested here, they run one after the other.
@Suite("SyncPlayController partagé", .serialized)
struct SyncPlayControllerSharedSuites {}

extension SyncPlayControllerSharedSuites {
@MainActor
@Suite("SyncPlayController — un calage de recherche réannonce la disponibilité")
struct SyncPlaySeekSettleReadyTests {

    private func inGroup(
        api: RecordingSyncPlayAPI,
        positionMs: @escaping @MainActor () -> Int
    ) async -> SyncPlayController {
        let c = SyncPlayController.shared
        _ = await c.createGroup(
            named: "test", api: api, loc: LocalizationManager(),
            toast: ToastCenter(), currentUserName: "moi"
        )
        c.bindPlayback(.init(
            play: {}, pause: {}, seekMs: { _ in }, positionMs: positionMs, stop: {}
        ), openedAt: c.titleCount)
        api.reset()
        return c
    }

    /// Audit 2026-11-19 (PL-15) : chaque Pause et chaque Unpause du groupe
    /// lançait un calage moteur, même quand le lecteur y était déjà.
    @Test("Pause / Unpause ne calent que si le lecteur est ailleurs ; Seek cale toujours")
    func transportSeeksOnlyWhenAway() async {
        final class Seeks { var targets: [Int] = [] }
        let seeks = Seeks()
        let c = SyncPlayController.shared
        _ = await c.createGroup(
            named: "test", api: RecordingSyncPlayAPI(), loc: LocalizationManager(),
            toast: ToastCenter(), currentUserName: "moi"
        )
        defer { c.leaveGroup() }
        var heading = 60_200
        c.bindPlayback(.init(
            play: {}, pause: {}, seekMs: { seeks.targets.append($0) }, positionMs: { 10_000 }, stop: {},
            headingMs: { heading }
        ), openedAt: c.titleCount)
        func command(_ kind: SyncPlayCommand.Kind, ms: Int) -> SyncPlayCommand {
            SyncPlayCommand(command: kind, positionTicks: ms * 10_000, when: nil, emittedAt: nil, playlistItemId: nil)
        }

        // À 200 ms de la cible (un calage vers 60,2 s est en vol) : rien.
        c.applyCommand(command(.pause, ms: 60_000))
        c.applyCommand(command(.unpause, ms: 60_000))
        #expect(seeks.targets.isEmpty)

        // Ailleurs : on cale.
        heading = 58_000
        c.applyCommand(command(.pause, ms: 60_000))
        c.applyCommand(command(.unpause, ms: 60_000))
        #expect(seeks.targets == [60_000, 60_000])

        // Un Seek cale toujours, même sur place.
        heading = 60_000
        c.applyCommand(command(.seek, ms: 60_000))
        #expect(seeks.targets.count == 3)

        #expect(!SyncPlayController.transportNeedsSeek(targetMs: 1_000, headingMs: 1_500))
        #expect(SyncPlayController.transportNeedsSeek(targetMs: 1_000, headingMs: 1_501))
    }

    // MARK: - Retour dans le groupe après une coupure du socket (PL-13)

    private func queue(item: String, ticks: Int, entry: String = "entry-1") -> SyncPlayGroupUpdate {
        SyncPlayGroupUpdate(
            type: .playQueue, rawType: "PlayQueue", groupId: "g1", group: nil, userName: nil, state: nil,
            playlist: [item], playlistItemIds: [entry], playingItemIndex: 0,
            startPositionTicks: ticks, isPlaying: false
        )
    }

    private nonisolated static func update(
        _ type: SyncPlayGroupUpdate.Kind, state: String? = nil
    ) -> SyncPlayGroupUpdate {
        SyncPlayGroupUpdate(
            type: type, rawType: type.rawValue, groupId: "g1",
            group: type == .groupJoined
                ? SyncPlayGroup(id: "g1", name: "test", participants: ["lea", "moi"], state: state) : nil,
            userName: nil, state: nil, playlist: [], playlistItemIds: [], playingItemIndex: nil,
            startPositionTicks: nil, isPlaying: nil
        )
    }

    /// Recette 2027-01-01 : la feuille montrait le groupe au repos, l'hôte
    /// avait lancé le film depuis — la salle s'ouvrait sur le film.
    @Test("Rejoindre : l'état dit par le serveur l'emporte sur celui de la liste", arguments: [
        ("Idle", "Playing"), ("Playing", "Idle")
    ])
    func joinKeepsTheServersState(listed: String, now: String) async {
        let api = RecordingSyncPlayAPI()
        let c = SyncPlayController.shared
        api.beforeJoinAnswers { SyncPlayController.shared.apply(Self.update(.groupJoined, state: now)) }
        let joined = await c.joinGroup(
            SyncPlayGroup(id: "g1", name: "test", participants: ["lea"], state: listed), api: api,
            loc: LocalizationManager(), toast: ToastCenter(), currentUserName: "moi"
        )
        defer { c.leaveGroup() }
        #expect(joined)
        #expect(c.groupState.rawValue == now)
        #expect(c.participants == ["lea", "moi"])
    }

    @Test("Une position du groupe déplace le départ tant que le film n'a pas d'heure", arguments: [
        (false, false, true), (false, true, true), (true, true, true), (true, false, false)
    ])
    func groupPositionMovesTheStart(hasTicked: Bool, pending: Bool, moves: Bool) {
        #expect(SyncPlayJoinStart.movesTheStart(hasTicked: hasTicked, startSeekPending: pending) == moves)
    }

    /// Recette 2027-01-01 : l'autre saute à 90 s pendant que le lecteur
    /// s'ouvre, la commande était ignorée et l'app restait à l'ancienne place.
    @Test("Saut reçu sans lecteur : donné au lecteur qui s'ouvre, une fois")
    func positionMissedWhileOpening() async {
        final class Seeks { var targets: [Int] = [] }
        let seeks = Seeks()
        let api = RecordingSyncPlayAPI()
        let c = SyncPlayController.shared
        api.beforeJoinAnswers { SyncPlayController.shared.apply(Self.update(.groupJoined, state: "Playing")) }
        _ = await c.joinGroup(
            SyncPlayGroup(id: "g1", name: "test", participants: []), api: api,
            loc: LocalizationManager(), toast: ToastCenter(), currentUserName: "moi"
        )
        defer { c.leaveGroup() }
        func command(_ kind: SyncPlayCommand.Kind, ms: Int) -> SyncPlayCommand {
            SyncPlayCommand(command: kind, positionTicks: ms * 10_000, when: nil, emittedAt: nil, playlistItemId: nil)
        }
        let bridge = SyncPlayController.PlaybackBridge(
            play: {}, pause: {}, seekMs: { seeks.targets.append($0) }, positionMs: { 0 }, stop: {}
        )
        c.unbindPlayback()
        c.apply(queue(item: "film", ticks: 600_000_000))
        c.applyCommand(command(.seek, ms: 90_000))
        c.applyCommand(command(.stop, ms: 0))
        c.bindPlayback(bridge, openedAt: c.titleCount)
        #expect(seeks.targets == [90_000])
        c.bindPlayback(bridge, openedAt: c.titleCount)
        #expect(seeks.targets == [90_000])
    }

    /// Recette 2027-01-01 : une pause du groupe reçue juste avant la première
    /// image faisait taire le `Ready` de l'ouverture, et le groupe attendait.
    @Test("L'ouverture s'annonce même juste après une commande du groupe")
    func openingReadySurvivesTheEcho() async {
        let api = RecordingSyncPlayAPI()
        let c = SyncPlayController.shared
        api.beforeJoinAnswers { SyncPlayController.shared.apply(Self.update(.groupJoined, state: "Playing")) }
        _ = await c.joinGroup(
            SyncPlayGroup(id: "g1", name: "test", participants: []), api: api,
            loc: LocalizationManager(), toast: ToastCenter(), currentUserName: "moi"
        )
        defer { c.leaveGroup() }
        c.bindPlayback(SyncPlayController.PlaybackBridge(
            play: {}, pause: {}, seekMs: { _ in }, positionMs: { 0 }, stop: {}
        ), openedAt: c.titleCount)
        c.applyCommand(SyncPlayCommand(command: .pause, positionTicks: 0, when: nil, emittedAt: nil, playlistItemId: nil))
        c.reportReady(isPlaying: false)
        c.reportReady(isPlaying: true, opened: true)
        await settle(until: { !api.ready.isEmpty })
        #expect(api.ready.map(\.isPlaying) == [true])
    }

    /// La salle se ferme sur ce signal : jamais pour le film lancé d'ici, dont
    /// l'écho arrive pendant qu'elle est ouverte.
    @Test("Le film du groupe s'annonce ; celui que cet appareil a mis en file, non")
    func onlyTheOthersFilmAnnouncesItself() async {
        let api = RecordingSyncPlayAPI()
        let c = SyncPlayController.shared
        api.beforeJoinAnswers { SyncPlayController.shared.apply(Self.update(.groupJoined, state: "Idle")) }
        _ = await c.joinGroup(
            SyncPlayGroup(id: "g1", name: "test", participants: []), api: api,
            loc: LocalizationManager(), toast: ToastCenter(), currentUserName: "moi"
        )
        await c.setQueue(itemId: "mien", startPositionTicks: 0)
        c.apply(queue(item: "mien", ticks: 0))
        #expect(c.currentItemId == "mien")
        #expect(c.openingItemId == nil)
        c.apply(queue(item: "autre", ticks: 0))
        #expect(c.openingItemId == "autre")
        c.leaveGroup()
        #expect(c.openingItemId == nil)
    }

    @Test("Rejoindre un groupe refusé par le serveur : dit, et on n'y est pas")
    func refusedJoinIsSaid() async {
        let api = RecordingSyncPlayAPI()
        let c = SyncPlayController.shared
        let toast = ToastCenter()
        api.beforeJoinAnswers { SyncPlayController.shared.apply(Self.update(.libraryAccessDenied)) }
        let joined = await c.joinGroup(
            SyncPlayGroup(id: "g1", name: "test", participants: ["lea"]), api: api,
            loc: LocalizationManager(), toast: toast, currentUserName: "moi"
        )
        #expect(!joined)
        #expect(!c.isInGroup)
        #expect(toast.current != nil)
    }

    /// Un participant en lecture dans le groupe `g1`, sur l'élément `film`.
    private func watching(api: RecordingSyncPlayAPI, seeks: @escaping @MainActor (Int) -> Void) async -> SyncPlayController {
        let c = SyncPlayController.shared
        api.beforeJoinAnswers { SyncPlayController.shared.apply(Self.update(.groupJoined)) }
        _ = await c.joinGroup(
            SyncPlayGroup(id: "g1", name: "test", participants: ["moi"]), api: api,
            loc: LocalizationManager(), toast: ToastCenter(), currentUserName: "moi"
        )
        c.apply(queue(item: "film", ticks: 600_000_000))
        c.bindPlayback(.init(play: {}, pause: {}, seekMs: seeks, positionMs: { 62_515 }, stop: {}), openedAt: c.titleCount)
        c.applyState("Playing")
        api.reset()
        return c
    }

    /// Banc 2027-01-01 : 2 coupures sur 3 sans retour dans le groupe. L'écho
    /// était passé avant la réponse de la création, qui effaçait son identifiant.
    @Test("Groupe créé, écho reçu avant la réponse : la coupure suivante le rejoint")
    func creationKeepsTheEchoedGroup() async {
        let api = RecordingSyncPlayAPI()
        let c = SyncPlayController.shared
        api.beforeNewGroupAnswers {
            SyncPlayController.shared.apply(SyncPlayGroupUpdate(
                type: .groupJoined, rawType: "GroupJoined", groupId: "g1",
                group: SyncPlayGroup(id: "g1", name: "test", participants: ["moi"]), userName: nil, state: nil,
                playlist: [], playlistItemIds: [], playingItemIndex: nil, startPositionTicks: nil, isPlaying: nil
            ))
        }
        _ = await c.createGroup(
            named: "test", api: api, loc: LocalizationManager(), toast: ToastCenter(), currentUserName: "moi"
        )
        defer { c.leaveGroup() }
        c.socketDidReconnect()
        await settle(until: { !api.joined.isEmpty })
        #expect(api.joined == ["g1"])
    }

    /// Tracé sur Jellyfin 10.11.0 le 2026-11-19 : le serveur retire du groupe
    /// la session dont le socket se ferme, et `Join` le remet en `Waiting`
    /// jusqu'au `Ready` du revenant, à la position du `PlayQueue`.
    @Test("Socket rétabli : on rejoint, on se cale sur la position du groupe, puis Ready")
    func reconnectionRejoinsAndReportsReady() async {
        final class Seeks { var targets: [Int] = []; var paused = 0 }
        let seeks = Seeks()
        let api = RecordingSyncPlayAPI()
        let c = await watching(api: api) { seeks.targets.append($0) }
        c.bindPlayback(.init(
            play: {}, pause: { seeks.paused += 1 }, seekMs: { seeks.targets.append($0) },
            positionMs: { 62_515 }, stop: {}
        ), openedAt: c.titleCount)
        defer { c.leaveGroup() }

        c.socketDidReconnect()
        await settle(until: { !api.joined.isEmpty })
        #expect(api.joined == ["g1"])
        // Un second signal pendant le retour ne rejoint pas deux fois.
        c.socketDidReconnect()

        c.apply(queue(item: "film", ticks: 625_150_855))
        #expect(seeks.targets == [62_515])
        // Jamais de pause avant le calage : elle ferme la fenêtre de calage
        // sans rapport, et le `Ready` ne part plus (vu au simulateur).
        #expect(seeks.paused == 0)
        #expect(c.isWaitingForParticipants)
        #expect(api.ready.isEmpty)

        c.reportSeekSettled(isPlaying: true)
        await settle(until: { !api.ready.isEmpty })
        #expect(api.ready.count == 1)
        #expect(api.ready.first?.entry == "entry-1")
        #expect(api.joined == ["g1"])
        #expect(c.isInGroup)
    }

    @Test("Socket rétabli, le groupe regarde autre chose : on l'y suit, sans le quitter")
    func reconnectionOntoAnotherItemFollows() async {
        let api = RecordingSyncPlayAPI()
        let c = await watching(api: api) { _ in }
        defer { c.leaveGroup() }

        c.socketDidReconnect()
        await settle(until: { !api.joined.isEmpty })
        c.apply(queue(item: "autre-film", ticks: 0))

        #expect(c.isInGroup)
        #expect(c.openingItemId == "autre-film")
        #expect(api.left == 0)
    }

    // MARK: - Le groupe passe à un autre titre, lecteur ouvert (2027-01-01)

    /// Ce que le contrôleur demande d'ouvrir, à la place de l'app qui héberge les tests.
    private final class Opened { var items: [String] = []; var ticks: [Int] = [] }
    private func recordingOpenings(_ c: SyncPlayController) -> (opened: Opened, restore: () -> Void) {
        let opened = Opened()
        let real = c.onQueueChanged
        c.onQueueChanged = { opened.items.append($0); opened.ticks.append($1) }
        return (opened, { c.onQueueChanged = real })
    }

    private func seek(ms: Int) -> SyncPlayCommand {
        SyncPlayCommand(command: .seek, positionTicks: ms * 10_000, when: nil, emittedAt: nil, playlistItemId: nil)
    }

    /// L'appareil restait sur l'ancien titre et le groupe l'attendait sans fin.
    @Test("Le nouveau titre s'ouvre à la position du groupe, l'ancien lecteur se tait et ne quitte pas le groupe")
    func groupMovesUnderAnOpenPlayer() async {
        final class Seeks { var old: [Int] = []; var new: [Int] = [] }
        let seeks = Seeks()
        let api = RecordingSyncPlayAPI()
        let c = await watching(api: api) { seeks.old.append($0) }
        let (opened, restore) = recordingOpenings(c)
        defer { c.leaveGroup(); restore() }
        let oldPlayer = c.titleCount
        #expect(!c.movedToAnotherTitle) // rejoindre n'est pas un changement

        c.apply(queue(item: "autre", ticks: 300_000_000, entry: "entry-2"))
        #expect(opened.items == ["autre"])
        #expect(opened.ticks == [300_000_000])
        #expect(c.movedToAnotherTitle)

        // Avant sa fermeture : un `Ready` nommerait le nouveau titre depuis l'ancien film.
        c.reportReady(isPlaying: true, opened: true)
        c.applyState("Waiting")
        c.reportSeekSettled(isPlaying: true)
        c.applyCommand(seek(ms: 45_000))
        await settle(until: { !api.ready.isEmpty }, tries: 10)
        #expect(api.ready.isEmpty)
        #expect(seeks.old.isEmpty)
        c.playerDidClose(openedAt: oldPlayer)
        #expect(c.isInGroup)

        // Le lecteur du nouveau titre : la dernière position du groupe, un `Ready`, la bonne entrée.
        c.bindPlayback(.init(
            play: {}, pause: {}, seekMs: { seeks.new.append($0) }, positionMs: { 45_000 }, stop: {}
        ), openedAt: c.titleCount)
        #expect(seeks.new == [45_000])
        c.reportReady(isPlaying: true, opened: true)
        await settle(until: { !api.ready.isEmpty })
        #expect(api.ready.map(\.entry) == ["entry-2"])
        #expect(api.ready.map(\.ticks) == [450_000_000])

        // La file renvoyée pour le même titre ne rouvre rien.
        c.apply(queue(item: "autre", ticks: 500_000_000, entry: "entry-2"))
        #expect(opened.items == ["autre"])
        #expect(api.left == 0)

        // Fermer CE lecteur quitte le groupe, comme avant.
        c.playerDidClose(openedAt: c.titleCount)
        #expect(!c.isInGroup)
        #expect(await eventually { api.left == 1 })
    }

    /// Banc 2027-01-01 (Apple TV) : changement reçu 200 ms après avoir rejoint,
    /// l'ancien lecteur arrivait ensuite et sa fermeture quittait le groupe.
    @Test("Deux changements coup sur coup, retour au premier titre : le dernier compte, un lecteur en retard ne compte pas")
    func latePlayerOfATitleLeft() async {
        final class Seeks { var late: [Int] = [] }
        let seeks = Seeks()
        let api = RecordingSyncPlayAPI()
        let c = await watching(api: api) { _ in }
        let (opened, restore) = recordingOpenings(c)
        defer { c.leaveGroup(); restore() }
        let first = c.titleCount
        c.apply(queue(item: "autre", ticks: 0))
        let second = c.titleCount
        c.apply(queue(item: "film", ticks: 0))
        #expect(opened.items == ["autre", "film"])

        for late in [first, second] {
            c.bindPlayback(.init(
                play: {}, pause: {}, seekMs: { seeks.late.append($0) }, positionMs: { 0 }, stop: {}
            ), openedAt: late)
            c.applyCommand(seek(ms: 90_000))
            c.reportReady(isPlaying: true, opened: true)
            c.playerDidClose(openedAt: late)
        }
        await settle(until: { !api.ready.isEmpty }, tries: 10)
        #expect(seeks.late.isEmpty)
        #expect(api.ready.isEmpty)
        #expect(c.isInGroup)
        #expect(api.left == 0)
    }

    /// Un client web passe le groupe à l'épisode suivant pendant que l'app y
    /// passe d'elle-même.
    @Test("Lecteur déjà sur le titre où passe le groupe : calé, pas rouvert")
    func groupJoinsThePlayersTitle() async {
        final class Seeks { var targets: [Int] = [] }
        let seeks = Seeks()
        let api = RecordingSyncPlayAPI()
        let c = await watching(api: api) { _ in }
        let (opened, restore) = recordingOpenings(c)
        defer { c.leaveGroup(); restore() }
        c.bindPlayback(.init(
            play: {}, pause: {}, seekMs: { seeks.targets.append($0) }, positionMs: { 1_000 }, stop: {},
            itemId: { "suivant" }
        ), openedAt: c.titleCount)

        c.apply(queue(item: "suivant", ticks: 20_000_000, entry: "entry-2"))
        #expect(opened.items.isEmpty)
        #expect(seeks.targets == [2_000])
        c.reportSeekSettled(isPlaying: true)
        await settle(until: { !api.ready.isEmpty })
        #expect(api.ready.map(\.entry) == ["entry-2"])
    }

    @Test("Notre propre écho est oublié même s'il ne change rien : le retour des autres à ce titre s'ouvre")
    func ownEchoDoesNotOutliveItself() async {
        let c = await watching(api: RecordingSyncPlayAPI()) { _ in }
        let (opened, restore) = recordingOpenings(c)
        defer { c.leaveGroup(); restore() }
        await c.setQueue(itemId: "film", startPositionTicks: 0)
        c.apply(queue(item: "film", ticks: 0))
        #expect(opened.items.isEmpty)
        c.apply(queue(item: "autre", ticks: 0))
        c.apply(queue(item: "film", ticks: 0))
        #expect(opened.items == ["autre", "film"])
    }

    /// Un `Join` parti après le départ remettrait la session dans le groupe,
    /// sans personne pour annoncer `Ready` : tout le groupe resterait en attente.
    @Test("Quitter pendant le retour : aucun Join après le départ")
    func leavingDuringRejoinSendsNoJoin() async {
        let api = RecordingSyncPlayAPI()
        let c = await watching(api: api) { _ in }

        c.socketDidReconnect()
        c.leaveGroup()

        await settle(until: { api.left == 1 })
        #expect(api.left == 1)
        #expect(api.joined.isEmpty)
        #expect(!c.isInGroup)
    }

    /// Avant la réponse du serveur, sa liste nomme encore le partant : la carte
    /// de l'Accueil disait « Vous y êtes » jusqu'à la relève suivante (20 s).
    @Test("Quitter : l'Accueil redemande la rangée une fois le serveur prévenu")
    func leavingAsksHomeAgainOnceTheServerKnows() async {
        let api = RecordingSyncPlayAPI()
        let c = await watching(api: api) { _ in }
        let told = OSAllocatedUnfairLock(initialState: false)
        let observer = NotificationCenter.default.addObserver(
            forName: .cinemaxLiveSessionsChanged, object: nil, queue: nil
        ) { _ in
            if api.left == 1 { told.withLock { $0 = true } }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        c.leaveGroup()

        #expect(await eventually { told.withLock { $0 } })
    }

    @Test("Retour refusé : une reconnexion réessaie ; sans elle, le délai fait quitter le groupe")
    func refusedRejoinRetriesThenLeaves() async {
        let api = RecordingSyncPlayAPI()
        let c = await watching(api: api) { _ in }
        let deadline = SyncPlayController.rejoinDeadline
        SyncPlayController.rejoinDeadline = .milliseconds(600)
        defer { SyncPlayController.rejoinDeadline = deadline }

        api.failNextJoins(2)
        c.socketDidReconnect()
        await eventually { api.joined.count == 1 }
        // Le socket retombe puis revient : nouvelle tentative, refusée aussi.
        await eventually { c.socketDidReconnect(); return api.joined.count == 2 }
        #expect(c.isInGroup)

        // Plus aucune reconnexion : le délai tranche.
        await eventually { !c.isInGroup }
        #expect(!c.isInGroup)
        await eventually { api.left == 1 }
        #expect(api.left == 1)
    }

    @Test("Un groupe encore sans identifiant ne tente aucun retour")
    func placeholderGroupDoesNotRejoin() async {
        let api = RecordingSyncPlayAPI()
        let c = await inGroup(api: api, positionMs: { 0 })
        defer { c.leaveGroup() }

        c.socketDidReconnect()
        await settle(until: { !api.joined.isEmpty }, tries: 10)
        #expect(api.joined.isEmpty)
    }

    @Test("Un calage réannonce la disponibilité à la position atteinte")
    func settledSeekAnnouncesReadyAtLandedPosition() async {
        let api = RecordingSyncPlayAPI()
        let c = await inGroup(api: api, positionMs: { 74_655 })
        defer { c.leaveGroup() }
        c.applyState("Waiting")

        c.reportSeekSettled(isPlaying: true)

        await settle(until: { !api.ready.isEmpty })
        #expect(api.ready.count == 1)
        #expect(api.ready.first?.ticks == 746_550_000)
        #expect(api.ready.first?.isPlaying == true)
    }

    /// Le test discriminant. Une recherche INBOUND lève la fenêtre d'écho, et
    /// c'est précisément elle qui met le groupe en `Waiting` : si le calage
    /// atterrit dans la seconde qui suit, `reportReady` se tait et le groupe
    /// n'en sort jamais. Le rapport de calage doit donc traverser la fenêtre —
    /// c'est ce qui le distingue de `reportReady`.
    @Test("Le rapport traverse la fenêtre d'écho d'une commande entrante")
    func settledSeekReportsThroughTheRemoteEchoWindow() async {
        let api = RecordingSyncPlayAPI()
        let c = await inGroup(api: api, positionMs: { 74_655 })
        defer { c.leaveGroup() }

        c.applyState("Waiting")
        // Une commande Seek entrante : elle lève la fenêtre d'écho pour 1 s.
        c.applyCommand(SyncPlayCommand(
            command: .seek, positionTicks: 746_550_000,
            when: nil, emittedAt: nil, playlistItemId: nil
        ))
        #expect(c.isApplyingRemoteCommand)

        // L'ancien chemin se tait pendant la fenêtre — c'est le défaut.
        c.reportReady(isPlaying: true)
        await settle(until: { !api.ready.isEmpty }, tries: 10)
        #expect(api.ready.isEmpty)

        // Le nouveau passe.
        c.reportSeekSettled(isPlaying: true)
        await settle(until: { !api.ready.isEmpty })
        #expect(api.ready.count == 1)
    }

    /// La boucle de rétroaction, mesurée sur appareil le 2026-09-06 après un
    /// premier correctif trop large : `Ready` → le serveur répond `Unpause` à
    /// une position 0,4 s en arrière → recherche → calage → `Ready` → … toutes
    /// les 0,6 s, indéfiniment, l'image reculant à chaque tour. Un groupe déjà
    /// en lecture n'attend la disponibilité de personne : il n'y a rien à
    /// annoncer, et l'annoncer quand même est ce qui referme la boucle.
    @Test("Groupe déjà en lecture : un calage n'annonce rien (pas de boucle)")
    func settledSeekIsSilentWhileTheGroupIsAlreadyPlaying() async {
        let api = RecordingSyncPlayAPI()
        let c = await inGroup(api: api, positionMs: { 220_067 })
        defer { c.leaveGroup() }
        c.applyState("Playing")

        c.reportSeekSettled(isPlaying: true)

        await settle(until: { !api.ready.isEmpty }, tries: 10)
        #expect(api.ready.isEmpty)
    }

    @Test("Hors groupe, un calage n'envoie rien")
    func settledSeekOutsideAGroupSendsNothing() async {
        let api = RecordingSyncPlayAPI()
        let c = SyncPlayController.shared
        c.leaveGroup()
        api.reset()

        c.reportSeekSettled(isPlaying: true)

        await settle(until: { !api.ready.isEmpty }, tries: 10)
        #expect(api.ready.isEmpty)
    }
}
}

// MARK: - Announcing readiness at a position the engine has actually reached

/// `Ready` is not a courtesy: Jellyfin reads its `PositionTicks` as "this is
/// where that participant is", and uses the difference against the group's own
/// position to decide whether the client is *lagging*. A report sent from a
/// position the engine has not reached yet therefore does not merely arrive
/// early — it makes the server believe the group must wait for a straggler.
///
/// Measured on the iPhone simulator against the real server on 2026-09-06,
/// with the group's queue seeded at 1:36 (`position=964460000`):
///
/// ```
/// 18:50:18.801  engine-state opening
/// 18:50:18.876  état du groupe : Paused → Waiting
/// 18:50:18.934  engine-state playing          ← 133 ms after `opening`
/// 18:50:18.935  Ready envoyé position=0       ← the lie
/// 18:50:20.774  seek-settle now=96446 landed=true   ← the truth, 1.8 s later
/// ```
///
/// libVLC reports `.playing` as soon as the input starts, **before the demuxer
/// has reached the position the group asked for** — the same fact the
/// `clearLoadingIfOpen` / `noteMediaOpened` RULE already documents for the
/// spinner. The server read `0` against its own `964460000`, concluded this
/// session was 96 s behind, and took `WaitingGroupState`'s "client is
/// recovering" branch, which sets `LastActivity = now + 96.4 s`. From then on
/// every command it issued carried a `When` up to 96 s in the future, and
/// `SyncPlayController.schedule` slept on each one (capped at 30 s) before
/// applying it — so pause, ±10 s and unpause all read as dead buttons, and a
/// later command cancelled the one still waiting. The group's `PositionTicks`
/// stopped advancing too (`Math.Max(elapsed, 0)` clamps a negative elapsed to
/// zero), so the `Pause` that eventually landed dragged the picture from 2:45
/// back to 1:36.
@Suite("SyncPlayReadyPolicy — n'annoncer qu'une position réellement atteinte")
struct SyncPlayReadyPolicyTests {

    @Test("Un « playing » qui précède l'ouverture du média n'annonce rien")
    func silentBeforeTheMediaIsOpen() {
        #expect(SyncPlayReadyPolicy.shouldAnnounceReady(
            mediaConfirmedOpen: false, startSeekPending: false, isSeekSettling: false) == false)
    }

    /// Le cas décisif, et celui qu'un premier correctif a manqué : le média est
    /// OUVERT et aucune recherche n'est en cours — parce que la recherche de
    /// reprise n'a pas encore été *émise*. Mesuré le 2026-09-06 après ce premier
    /// correctif, groupe à 7:04 :
    ///
    /// ```
    /// 19:06:30.748  Ready envoyé position=0     ← média ouvert, rien en calage
    /// 19:06:30.809  engine-state playing
    /// 19:06:30.810  Ready envoyé position=0
    /// 19:06:30.826  seek-fire target=424172 from=0   ← la reprise part APRÈS
    /// ```
    ///
    /// `VLCStreamPresenter` n'émet la recherche de reprise que depuis
    /// `onEngineTimeChanged`, une fois `lengthMs` connu — donc « ouvert » précède
    /// « au bon endroit », et la fenêtre entre les deux est exactement celle où
    /// la tête de lecture vaut 0.
    @Test("Une reprise encore à émettre n'annonce rien, même média ouvert")
    func silentWhileTheStartSeekIsStillPending() {
        #expect(SyncPlayReadyPolicy.shouldAnnounceReady(
            mediaConfirmedOpen: true, startSeekPending: true, isSeekSettling: false) == false)
    }

    /// Et une fois émise, elle doit encore atterrir : la position reste celle
    /// d'avant le saut. Le rapport appartient alors au calage
    /// (`SyncPlayController.reportSeekSettled`), qui connaît la position
    /// d'arrivée.
    @Test("Une recherche en cours de calage n'annonce rien — le calage a son propre rapport")
    func silentWhileASeekIsStillSettling() {
        #expect(SyncPlayReadyPolicy.shouldAnnounceReady(
            mediaConfirmedOpen: true, startSeekPending: false, isSeekSettling: true) == false)
    }

    /// Et il faut bien que quelqu'un parle : un groupe qui démarre à zéro n'a
    /// aucune reprise à émettre et n'arme aucune fenêtre de calage, donc si ce
    /// cas se taisait aussi, plus personne ne sortirait jamais le groupe de
    /// `Waiting`.
    @Test("Média ouvert, aucune reprise en attente, aucun calage : on annonce")
    func announcesOnceOpenAndSettled() {
        #expect(SyncPlayReadyPolicy.shouldAnnounceReady(
            mediaConfirmedOpen: true, startSeekPending: false, isSeekSettling: false) == true)
    }
}

/// Audit 2026-09-22 (bug bas) : pause → recherche → reprise partaient en trois
/// tâches indépendantes, dans un ordre quelconque, et un échec ne laissait
/// aucune trace.
private final class OrderedSyncPlayAPI: SyncPlayAPI, @unchecked Sendable {
    let slowPause = TestLatch()
    private let store = OSAllocatedUnfairLock<[String]>(initialState: [])
    var calls: [String] { store.withLock { $0 } }
    func reset() { store.withLock { $0.removeAll() } }

    func syncPlayPause() async throws {
        await slowPause.wait()
        store.withLock { $0.append("pause") }
    }
    func syncPlaySeek(positionTicks: Int) async throws { store.withLock { $0.append("seek") } }
    func syncPlayUnpause() async throws { store.withLock { $0.append("unpause") } }
}

extension SyncPlayControllerSharedSuites {
@MainActor
@Suite("SyncPlayController — commandes sortantes dans l'ordre")
struct SyncPlayOutboundOrderTests {
    @Test("A slow pause does not let the seek and the unpause overtake it")
    func outboundCommandsKeepTheirOrder() async {
        let api = OrderedSyncPlayAPI()
        let c = SyncPlayController.shared
        _ = await c.createGroup(named: "test", api: api, loc: LocalizationManager(), toast: ToastCenter(), currentUserName: "moi")
        defer { c.leaveGroup() }
        await c.drainOutbound()
        api.reset()

        c.userDidPause()
        c.userDidSeek(toMs: 60_000)
        c.userDidPlay()
        api.slowPause.open()
        await c.drainOutbound()

        #expect(api.calls == ["pause", "seek", "unpause"])
    }
}
/// La fiche d'une séance reçue, fermée avant que son lecteur parte.
@MainActor
@Suite("Séance reçue : une fiche fermée avant la lecture rend la place")
struct SyncPlayUnopenedFicheTests {
    @Test("Seulement la sienne, et seulement si une séance l'attend encore")
    func dropsItsOwnSessionRequest() {
        let appState = AppState.forTesting(api: MockAPIClient(), userId: "u")
        appState.pendingIntentPlaybackItemId = "a"
        #expect(!appState.dropSessionRequest(of: "a")) // un « Lire sur… » n'est pas une séance
        #expect(appState.pendingIntentPlaybackItemId == "a")
        appState.pendingIntentPlaybackStartTicks = 0
        #expect(!appState.dropSessionRequest(of: "b")) // le groupe est passé à un autre titre
        #expect(appState.dropSessionRequest(of: "a"))
        #expect(appState.pendingIntentPlaybackItemId == nil)
        #expect(appState.pendingIntentPlaybackStartTicks == nil)
        #expect(!appState.dropSessionRequest(of: "a")) // déjà prise par le lecteur
    }
}
#if os(tvOS)
/// A session's player that never comes: the group would wait for this
/// device's « Ready » for good (review of the combined fixes, 2027-01-01).
@MainActor
@Suite("SyncPlayController — une ouverture qui n'aboutit pas quitte la séance")
struct SyncPlayUnopenedSessionTests {
    private let session = RecordingSyncPlayAPI()
    private let api = MockAPIClient()
    private let gate = TestLatch()
    private let coordinator = VideoPlayerCoordinator()
    private let sync = SyncPlayController.shared

    init() {
        api.playbackInfoGate = gate
        coordinator.localizationManager = LocalizationManager()
    }

    private func enterGroup() async {
        _ = await sync.createGroup(
            named: "test", api: session, loc: LocalizationManager(), toast: ToastCenter(), currentUserName: "moi"
        )
    }

    private func play(_ itemId: String, forSession: Bool) {
        coordinator.play(
            itemId: itemId, title: itemId, forSession: forSession, using: .forTesting(api: api, userId: "u")
        )
    }

    private func land() async {
        gate.open()
        await coordinator.openingEnded()
    }

    @Test("Abandonnée par Menu : le groupe est quitté")
    func givenUp() async {
        await enterGroup()
        play("a", forSession: true)
        #expect(sync.isInGroup)
        coordinator.cancelOpening()
        #expect(!sync.isInGroup)
        #expect(await eventually { session.left == 1 })
        await land()
    }

    @Test("Une lecture sans rapport, abandonnée, ne quitte pas le groupe qui attend sa file")
    func unrelatedOpening() async {
        await enterGroup()
        defer { sync.leaveGroup() }
        play("b", forSession: false)
        coordinator.cancelOpening()
        #expect(sync.isInGroup)
        await land()
        #expect(session.left == 0)
    }

    /// Its player would only be closed by the new title's.
    @Test("Le groupe change de titre pendant la négociation : ni lecteur ni message, la session est rendue, le groupe gardé", arguments: [false, true])
    func groupMovesOn(refused: Bool) async {
        await enterGroup()
        defer { sync.leaveGroup() }
        play("a", forSession: true)
        #expect(await eventually { api.playbackInfoCallCount == 1 })
        sync.apply(SyncPlayGroupUpdate(
            type: .playQueue, rawType: "PlayQueue", groupId: "g1", group: nil, userName: nil, state: nil,
            playlist: ["b"], playlistItemIds: ["e"], playingItemIndex: 0, startPositionTicks: 0, isPlaying: false
        ))
        if refused {
            api.shouldThrow = true
            api.stubbedError = URLError(.cannotConnectToHost)
        }
        await land()
        #expect(coordinator.playersEnded == 0)
        #expect(await eventually { api.stoppedEncodings == (refused ? [] : ["session1"]) })
        #expect(sync.isInGroup)
        #expect(session.left == 0)
    }

    /// Its player would be the group's: nothing else can answer « Ready ».
    @Test("Une lecture qui prend la place de celle de la séance en hérite")
    func takenOver() async {
        await enterGroup()
        play("a", forSession: true)
        play("b", forSession: false)
        #expect(sync.isInGroup)
        coordinator.cancelOpening()
        #expect(!sync.isInGroup)
        // And no later opening does.
        await enterGroup()
        defer { sync.leaveGroup() }
        play("c", forSession: false)
        coordinator.cancelOpening()
        #expect(sync.isInGroup)
        await land()
    }

    @Test("Négociation en échec : la place est gardée pour « Lecture » à nouveau, qui la rend si on l'abandonne")
    func failed() async {
        await enterGroup()
        // A network error: its message is the absent server's, no alert.
        api.shouldThrow = true
        api.stubbedError = URLError(.cannotConnectToHost)
        play("a", forSession: true)
        await land()
        #expect(sync.isInGroup)
        #expect(session.left == 0)
        play("a", forSession: false)
        coordinator.cancelOpening()
        #expect(!sync.isInGroup)
        #expect(await eventually { session.left == 1 })
    }
}
#endif
}
