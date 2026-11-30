import XCTest
@testable import Visual_Timer

private final class AwayTestTransport: LiveRoutineTransport {
    var receiveLive: ((Data) -> Void)?
    var receiveCommand: ((Data, @escaping (Data) -> Void) -> Void)?
    var connectionChanged: (() -> Void)?
    var reachable = false
    func activate() {}
    func replayLiveContext() {}
    func publishLive(_ data: Data) {}
    func sendLiveCommand(_ data: Data, completion: @escaping (Data?) -> Void) { completion(nil) }
}

/// Sessions left alone end after the auto-end time, at the moment they went
/// quiet, reach History once, and can be resumed as the same record.
@MainActor
final class SessionAutoEndTests: XCTestCase {

    private let minute: TimeInterval = 60

    private func directory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func plan(_ durations: [Int] = [60, 120]) -> GameSequence {
        GameSequence(title: "Morning", rounds: durations.enumerated().map { index, seconds in
            Round(name: ["One", "Two", "Three"][index], durationSeconds: seconds, orderIndex: index, countsAsPlayer: false)
        })
    }

    private func endTime(_ record: GameRecord?) -> Date? {
        record?.session.events.compactMap { event -> Date? in
            if case .gameEnded(let timestamp) = event { return timestamp }
            return nil
        }.last
    }

    // MARK: Live sessions (every iPhone)

    @MainActor
    private struct Live {
        let model: GameViewModel
        let history: HistoryStore
        let transport: AwayTestTransport
        let advance: (TimeInterval) -> Void
        var now: Date { model.live!.now }
    }

    private func live(minutes: Int = 10, durations: [Int] = [60, 120], game: GameSequence? = nil) -> Live {
        var continuous: TimeInterval = 100
        let wall = Date(timeIntervalSince1970: 1_000_000)
        let clock = RoutineClock(boot: { "" }, wall: { wall }, continuous: { continuous })
        let history = HistoryStore(documentsDirectory: directory())
        let model = GameViewModel(timerViewModel: TimerViewModel(), historyStore: history)
        model.autoEnd = { SessionAutoEnd(minutes: minutes) }
        let transport = AwayTestTransport()
        model.enableLiveSync(directory: directory(), transport: transport, clock: clock)
        model.loadGame(game ?? plan(durations))
        return Live(model: model, history: history, transport: transport, advance: { continuous += $0 })
    }

    func testLiveNineMinutesAwayKeepsThePausedSession() {
        let session = live()
        session.model.toggleLiveRoutine()
        session.model.appWentAway()
        session.advance(9 * minute)
        session.model.appReturned()
        session.model.live?.tick()

        XCTAssertEqual(session.model.gamePhase, .playing)
        XCTAssertNil(session.model.awayEndedOffer)
        XCTAssertTrue(session.history.loadAll().isEmpty)
    }

    func testLivePausedSessionEndsWhenTheAppWasLeft() throws {
        let session = live()
        session.model.toggleLiveRoutine()
        let left = session.now
        session.model.appWentAway()
        session.advance(11 * minute)
        session.model.appReturned()

        XCTAssertEqual(session.model.gamePhase, .idle)
        let records = session.history.loadAll()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(try XCTUnwrap(endTime(records.first)).timeIntervalSince1970, left.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(session.model.awayEndedOffer, AwayEndedOffer(title: "Morning", place: "One, step 1 of 2"))
    }

    func testLiveRunningStepWithTimeLeftIsKept() {
        let session = live(durations: [30 * 60, 60])
        session.model.appWentAway()
        session.advance(11 * minute)
        session.model.appReturned()
        session.model.live?.tick()

        XCTAssertEqual(session.model.gamePhase, .playing)
        XCTAssertEqual(session.model.currentRound?.name, "One")
        XCTAssertTrue(session.history.loadAll().isEmpty)
    }

    func testLiveStepThatRanOutEndsTheSessionWhenItRanOut() throws {
        let session = live()
        let started = session.now
        session.model.appWentAway()
        session.advance(60 + 11 * minute)
        // The timer's own tick can arrive before the app hears it is active.
        session.model.live?.tick()

        XCTAssertEqual(session.model.gamePhase, .idle)
        let record = try XCTUnwrap(session.history.loadAll().first)
        let ranOut = started.addingTimeInterval(60)
        XCTAssertEqual(try XCTUnwrap(endTime(record)).timeIntervalSince1970, ranOut.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertTrue(record.session.events.contains { event in
            if case .roundFinished("One", _) = event { return true }
            return false
        })
        XCTAssertFalse(record.session.events.contains { event in
            if case .roundStarted("Two", _, _) = event { return true }
            return false
        }, "Nothing new starts after a step that ran out while away")
        XCTAssertEqual(session.model.awayEndedOffer?.place, "Two, step 2 of 2")
    }

    func testLiveResumeContinuesAsOneHistoryRecord() throws {
        let session = live()
        let started = session.now
        session.model.appWentAway()
        session.advance(60 + 11 * minute)
        session.model.appReturned()
        XCTAssertEqual(session.history.loadAll().count, 1)

        session.model.resumeAwayEndedSession()
        XCTAssertEqual(session.model.gamePhase, .playing)
        XCTAssertEqual(session.model.currentRound?.name, "Two")
        XCTAssertEqual(session.model.timerViewModel.state, .notStarted, "Resumes waiting, not running")
        XCTAssertNil(session.model.awayEndedOffer)
        XCTAssertTrue(session.history.loadAll().isEmpty, "The early ending is taken back")
        XCTAssertTrue(session.model.live?.journal.current?.valid() == true)

        session.model.endGame()
        let records = session.history.loadAll()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.playedAt.timeIntervalSince1970 ?? 0, started.timeIntervalSince1970, accuracy: 0.001)
    }

    /// One running step, then one that waits for a tap, so only the away
    /// time (not a countdown) decides whether the session ends.
    private func waitingSecondStep() -> GameSequence {
        GameSequence(title: "Morning", rounds: [
            Round(name: "One", durationSeconds: 30 * 60, orderIndex: 0, countsAsPlayer: false),
            Round(name: "Two", durationSeconds: 60, startPaused: true, orderIndex: 1, countsAsPlayer: false),
        ])
    }

    private func send(_ action: LiveRoutineCommand.Action, to session: Live, stale: Bool = false) throws {
        let state = try XCTUnwrap(session.model.live?.journal.current)
        let command = LiveRoutineCommand(session: state.id, revision: stale ? state.revision - 1 : state.revision,
                                         occurrence: state.occurrence, action: action)
        session.transport.receiveCommand?(try JSONEncoder().encode(command)) { _ in }
    }

    func testLiveCommandFromTheWatchWhileAwayCountsAsUse() throws {
        let session = live(game: waitingSecondStep())
        session.model.toggleLiveRoutine()
        session.model.appWentAway()
        session.advance(9 * minute)
        try send(.next, to: session)
        XCTAssertEqual(session.model.live?.journal.current?.phase, .waiting)
        session.advance(3 * minute)
        session.model.appReturned()
        session.model.live?.tick()

        XCTAssertEqual(session.model.gamePhase, .playing, "12 min since leaving, but only 3 since the Watch was used")
        XCTAssertEqual(session.model.currentRound?.name, "Two")
    }

    func testLiveStaleCommandDoesNotCountAsUse() throws {
        let session = live(game: waitingSecondStep())
        session.model.toggleLiveRoutine()
        session.model.appWentAway()
        session.advance(9 * minute)
        try send(.resume, to: session, stale: true)
        session.advance(2 * minute)
        session.model.appReturned()

        XCTAssertEqual(session.model.gamePhase, .idle)
    }

    func testLiveTickJustAfterLeavingNeverEndsBeforeItsLastEvent() throws {
        let session = live(game: GameSequence(title: "Morning", rounds: [
            Round(name: "One", durationSeconds: 60, orderIndex: 0, countsAsPlayer: false),
            Round(name: "Two", durationSeconds: 60, startPaused: true, orderIndex: 1, countsAsPlayer: false),
        ]))
        session.advance(59)
        session.model.appWentAway()
        session.advance(2)
        session.model.live?.tick()
        XCTAssertEqual(session.model.currentRound?.name, "Two", "A background tick moved on to the waiting step")
        session.advance(11 * minute)
        session.model.appReturned()

        let events = try XCTUnwrap(session.history.loadAll().first).session.events
        XCTAssertEqual(events.map(\.timestamp), events.map(\.timestamp).sorted(), "Ended no earlier than its last event")
    }

    func testLiveOffNeverEnds() {
        let session = live(minutes: 0)
        session.model.toggleLiveRoutine()
        session.model.appWentAway()
        session.advance(5 * 60 * minute)
        session.model.appReturned()
        session.model.live?.tick()

        XCTAssertEqual(session.model.gamePhase, .playing)
        XCTAssertNil(session.model.awayEndedOffer)
    }

    func testLiveRunningLastStepCompletesInsteadOfEnding() {
        let session = live(durations: [60])
        session.model.appWentAway()
        session.advance(20 * minute)
        session.model.appReturned()
        session.model.live?.tick()

        XCTAssertEqual(session.model.gamePhase, .gameOver)
        XCTAssertNil(session.model.awayEndedOffer)
    }

    func testAwayEndedOfferClearsWhenANewRoutineStarts() {
        let session = live()
        session.model.toggleLiveRoutine()
        session.model.appWentAway()
        session.advance(11 * minute)
        session.model.appReturned()
        XCTAssertNotNil(session.model.awayEndedOffer)

        session.model.loadGame(plan())
        XCTAssertNil(session.model.awayEndedOffer)
        XCTAssertNil(session.model.live?.journal.resumable)
        XCTAssertEqual(session.history.loadAll().count, 1, "Its History record stays")
    }

    func testResumedLiveSessionKeepsThePausedPlace() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        var state = try LiveRoutineSession(plan: plan(), authority: UUID(), now: start)
        XCTAssertTrue(state.apply(LiveRoutineCommand(session: state.id, revision: state.revision,
                                                     occurrence: state.occurrence, action: .pause), at: start.addingTimeInterval(5)))
        state.endAway(at: start.addingTimeInterval(100))
        let resumed = try XCTUnwrap(LiveRoutineSession(resuming: state, authority: UUID(), now: start.addingTimeInterval(900)))

        XCTAssertTrue(resumed.valid())
        XCTAssertNotEqual(resumed.id, state.id)
        XCTAssertEqual(resumed.phase, .paused)
        XCTAssertEqual(resumed.elapsed(at: start.addingTimeInterval(2_000)), 5)
        XCTAssertFalse(resumed.events.contains { if case .gameEnded = $0 { return true }; return false })
    }

    // MARK: Saved sessions (no live sync, such as iPad)

    private struct Saved {
        let model: GameViewModel
        let history: HistoryStore
        let store: ActiveSessionStore
    }

    private func saved(minutes: Int = 10, durations: [Int] = [60, 120, 300], store: ActiveSessionStore? = nil,
                       history: HistoryStore? = nil) -> Saved {
        let history = history ?? HistoryStore(documentsDirectory: directory())
        let store = store ?? ActiveSessionStore(directory: directory())
        let model = GameViewModel(timerViewModel: TimerViewModel(), historyStore: history)
        model.autoEnd = { SessionAutoEnd(minutes: minutes) }
        model.sessionStore = store
        return Saved(model: model, history: history, store: store)
    }

    private func startPaused(_ session: Saved) {
        session.model.loadGame(plan([60, 120, 300]))
        session.model.startGame()
        session.model.timerViewModel.pause()
        session.model.recordPause()
    }

    func testSavedSessionNineMinutesAwayIsKept() {
        let session = saved()
        startPaused(session)
        let left = Date()
        session.model.appWentAway(now: left)
        session.model.appReturned(now: left.addingTimeInterval(9 * minute))

        XCTAssertEqual(session.model.gamePhase, .playing)
        XCTAssertNil(session.store.load()?.awaySince, "Back in use clears the away time")
    }

    func testSavedPausedSessionEndsAndResumesAsOneRecord() throws {
        let session = saved()
        startPaused(session)
        let left = Date()
        session.model.appWentAway(now: left)
        session.model.appReturned(now: left.addingTimeInterval(11 * minute))

        XCTAssertEqual(session.model.gamePhase, .idle)
        XCTAssertEqual(try XCTUnwrap(endTime(session.history.loadAll().first)).timeIntervalSince1970, left.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(session.model.awayEndedOffer, AwayEndedOffer(title: "Morning", place: "One, step 1 of 3"))
        XCTAssertNil(session.store.load())

        session.model.resumeAwayEndedSession()
        XCTAssertEqual(session.model.gamePhase, .playing)
        XCTAssertEqual(session.model.currentRound?.name, "One")
        XCTAssertEqual(session.model.timerViewModel.state, .paused)
        XCTAssertTrue(session.history.loadAll().isEmpty)
        XCTAssertNil(session.model.awayEndedOffer)

        session.model.endGame()
        XCTAssertEqual(session.history.loadAll().count, 1)
    }

    func testSavedStepThatRanOutEndsWhenItRanOutAndResumesAtTheNext() throws {
        let session = saved()
        session.model.loadGame(plan([60, 120, 300]))
        session.model.startGame()
        let ranOut = try XCTUnwrap(session.model.timerViewModel.visualProgress.finishDate)
        session.model.appWentAway(now: Date())
        session.model.appReturned(now: ranOut.addingTimeInterval(11 * minute))

        XCTAssertEqual(session.model.gamePhase, .idle)
        XCTAssertEqual(try XCTUnwrap(endTime(session.history.loadAll().first)).timeIntervalSince1970, ranOut.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(session.model.awayEndedOffer?.place, "Two, step 2 of 3")

        session.model.resumeAwayEndedSession()
        XCTAssertEqual(session.model.currentRound?.name, "Two")
        XCTAssertEqual(session.model.timerViewModel.state, .notStarted)
        guard case .roundStarted("Two", _, _) = session.model.sessionEvents.last else {
            return XCTFail("Resuming starts the next step")
        }
    }

    func testRelaunchEndsASavedSessionLeftAloneAndKeepsTheOffer() throws {
        let store = ActiveSessionStore(directory: directory())
        let history = HistoryStore(documentsDirectory: directory())
        let first = saved(store: store, history: history)
        startPaused(first)
        let left = Date()
        first.model.appWentAway(now: left)

        let relaunch = saved(store: store, history: history)
        XCTAssertTrue(relaunch.model.restoreSavedSession())
        XCTAssertTrue(relaunch.model.endSessionIfAway(now: left.addingTimeInterval(11 * minute)))
        XCTAssertEqual(try XCTUnwrap(endTime(history.loadAll().first)).timeIntervalSince1970, left.timeIntervalSince1970, accuracy: 0.001)

        let later = saved(store: store, history: history)
        later.model.updateAwayEndedOffer()
        XCTAssertEqual(later.model.awayEndedOffer?.title, "Morning")
        later.model.dismissAwayEndedOffer()
        XCTAssertNil(store.loadResumable())
        XCTAssertEqual(history.loadAll().count, 1)
    }

    func testNewWindowBesideASessionInUseDoesNotEndIt() {
        let store = ActiveSessionStore(directory: directory())
        let history = HistoryStore(documentsDirectory: directory())
        let first = saved(store: store, history: history)
        startPaused(first)

        // A second iPad window restores the same session while the app is active.
        let second = saved(store: store, history: history)
        XCTAssertTrue(second.model.restoreSavedSession(now: Date().addingTimeInterval(11 * minute)))
        XCTAssertFalse(second.model.endSessionIfAway(now: Date().addingTimeInterval(11 * minute)))
        XCTAssertNotNil(store.load())
        XCTAssertTrue(history.loadAll().isEmpty)
    }

    func testTwoWindowsOnOneSessionWriteOneRecord() {
        let store = ActiveSessionStore(directory: directory())
        let history = HistoryStore(documentsDirectory: directory())
        let first = saved(store: store, history: history)
        startPaused(first)
        let second = saved(store: store, history: history)
        XCTAssertTrue(second.model.restoreSavedSession())

        let left = Date()
        first.model.appWentAway(now: left)
        second.model.appWentAway(now: left)
        first.model.appReturned(now: left.addingTimeInterval(11 * minute))
        second.model.appReturned(now: left.addingTimeInterval(11 * minute))

        XCTAssertEqual(first.model.gamePhase, .idle)
        XCTAssertEqual(second.model.gamePhase, .idle)
        XCTAssertEqual(history.loadAll().count, 1)
        XCTAssertNotNil(second.model.awayEndedOffer)
    }

    func testStepChangeWhileAwayKeepsTheAwayTime() {
        let session = saved()
        session.model.loadGame(plan([60, 120, 300]))
        session.model.startGame()
        let left = Date()
        session.model.appWentAway(now: left)
        session.model.skipCurrentRound()
        XCTAssertEqual(session.model.sessionStore?.load()?.awaySince, left)
    }

    func testOvernightFinalStepCompletesInOrder() throws {
        let store = ActiveSessionStore(directory: directory())
        let history = HistoryStore(documentsDirectory: directory())
        let first = saved(store: store, history: history)
        first.model.loadGame(plan([60]))
        first.model.startGame()
        first.model.appWentAway(now: Date())

        let relaunch = saved(store: store, history: history)
        let tomorrow = Date().addingTimeInterval(20 * 60 * minute)
        XCTAssertTrue(relaunch.model.restoreSavedSession(now: tomorrow))
        XCTAssertFalse(relaunch.model.endSessionIfAway(now: tomorrow), "A running last step completes instead")
        XCTAssertEqual(relaunch.model.timerViewModel.state, .running)
        relaunch.model.timerViewModel.onFinish = { relaunch.model.handleTimerFinished() }
        relaunch.model.timerViewModel.refreshCountdown(at: Date().addingTimeInterval(2 * minute))

        XCTAssertEqual(relaunch.model.gamePhase, .gameOver)
        let events = try XCTUnwrap(history.loadAll().first).session.events
        XCTAssertEqual(events.map(\.timestamp), events.map(\.timestamp).sorted())
    }

    func testAutoEndChoiceDefaultsToTenMinutes() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        XCTAssertEqual(SessionAutoEnd.saved(in: defaults).timeout, 10 * minute)
        defaults.set(0, forKey: SessionAutoEnd.minutesKey)
        XCTAssertNil(SessionAutoEnd.saved(in: defaults).timeout)
    }
}
