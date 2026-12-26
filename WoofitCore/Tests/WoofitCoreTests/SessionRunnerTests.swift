import Foundation
import SwiftData
import Testing
@testable import WoofitCore

private func makeRoutine(sets: Int = 2) -> Routine {
    let routine = Routine(name: "가슴")
    let bench = routine.appendExercise(named: "벤치프레스")
    bench.appendSets(count: sets, weight: 80, reps: 5)
    return routine
}

/// 종목 두 개(각 `setsPerExercise` 세트)짜리 루틴. 전환 테스트용.
private func makeTwoExerciseRoutine(setsPerExercise: Int = 1) -> Routine {
    let routine = Routine(name: "가슴")
    let bench = routine.appendExercise(named: "벤치프레스")
    bench.appendSets(count: setsPerExercise, weight: 80, reps: 5)
    let fly = routine.appendExercise(named: "펙덱플라이")
    fly.appendSets(count: setsPerExercise, weight: 40, reps: 10)
    return routine
}

/// 종목 세 개(각 1세트)짜리 루틴. 임의 이동 테스트용.
private func makeThreeExerciseRoutine() -> Routine {
    let routine = Routine(name: "가슴")
    let bench = routine.appendExercise(named: "벤치프레스")
    bench.appendSets(count: 1, weight: 80, reps: 5)
    let fly = routine.appendExercise(named: "펙덱플라이")
    fly.appendSets(count: 1, weight: 40, reps: 10)
    let dip = routine.appendExercise(named: "딥스")
    dip.appendSets(count: 1, weight: 0, reps: 12)
    return routine
}

// MARK: - 초점 진행

@MainActor
@Test("성공을 기록하면 다음 세트로 초점이 옮겨간다")
func recordingSuccessAdvancesFocus() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 2)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let first = try #require(runner.focusedSet)
    runner.recordSuccess()

    #expect(first.result == .success)
    #expect(runner.focusedSet?.id == session.allSets[1].id)
}

@MainActor
@Test("마지막 세트를 기록하면 종목이 완료되고 초점을 잃는다")
func recordingLastSetCompletesExercise() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 1)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    runner.recordSuccess()

    #expect(session.currentExercise == nil)
    #expect(runner.focusedSet == nil)
}

// MARK: - D1 불변식

@MainActor
@Test("실패 기록은 실제 횟수를 함께 남긴다")
func recordFailureCarriesActualReps() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 1)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let target = try #require(runner.focusedSet)
    runner.recordFailure(actualReps: 3, actualWeight: 70)

    #expect(target.result == .failure)
    #expect(target.actualReps == 3)
    #expect(target.performedWeight == 70)
}

@MainActor
@Test("실패 입력을 취소하면 세트가 pending 으로 남는다")
func cancellingFailureInputLeavesSetPending() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 1)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    // 실패 시트를 열었다가 recordFailure 를 호출하지 않고 닫은 경우를 흉내낸다.
    let runner = SessionRunner(session: session)
    let target = try #require(runner.focusedSet)

    #expect(target.result == .pending)
    #expect(runner.focusedSet?.id == target.id)
}

// MARK: - 되돌리기

@MainActor
@Test("기록을 되돌리면 다시 pending 이 되지만 측정된 휴식 시간은 남는다")
func undoRestoresPendingButKeepsRest() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 1)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let target = try #require(runner.focusedSet)
    target.restSeconds = 90
    runner.recordSuccess()

    runner.undo(target)

    #expect(target.result == .pending)
    #expect(target.restSeconds == 90)
}

@MainActor
@Test("되돌린 세트가 가장 앞이 아니어도 그 세트로 초점이 옮겨간다")
func undoRefocusesTheUndoneSetEvenWhenNotEarliestPending() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 4)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    // 세트 1·2·4 기록, 3은 pending 으로 남긴다.
    let sets = session.allSets
    sets[0].markSuccess()
    sets[1].markSuccess()
    sets[3].markSuccess()

    let runner = SessionRunner(session: session)
    runner.undo(sets[3])

    #expect(runner.focusedSet?.id == sets[3].id)
}

@MainActor
@Test("되돌리면 그 세트로 초점이 다시 옮겨간다")
func undoRefocusesTheUndoneSet() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 2)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let first = try #require(runner.focusedSet)
    runner.recordSuccess()
    #expect(runner.focusedSet?.id == session.allSets[1].id)

    runner.undo(first)

    #expect(runner.focusedSet?.id == first.id)
}

@MainActor
@Test("마지막 세트를 되돌리면 화면이 완료 상태에 머무르지 않는다")
func undoingLastSetRefocusesEvenAfterCompletion() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 1)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let target = try #require(runner.focusedSet)
    runner.recordSuccess()
    #expect(runner.focusedSet == nil)

    runner.undo(target)

    #expect(runner.focusedSet?.id == target.id)
}

@MainActor
@Test("가장 최근에 기록한 세트를 워치 화면에서 되돌릴 수 있다")
func lastRecordedSetTracksMostRecentRecordAndClearsOnUndo() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 2)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    #expect(runner.lastRecordedSet == nil)

    let first = try #require(runner.focusedSet)
    runner.recordSuccess()
    #expect(runner.lastRecordedSet?.id == first.id)

    runner.undo(first)
    #expect(runner.lastRecordedSet == nil)
}

// MARK: - 일시정지·재개·중단

@MainActor
@Test("일시정지하면 pausedAt 이 남고, 재개하면 지워진다")
func pauseAndResumeRoundTrip() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 1)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let pausedAt = Date()
    runner.pause(at: pausedAt)

    #expect(runner.isPaused)
    #expect(session.pausedAt == pausedAt)
    #expect(session.state == .inProgress)

    runner.resume()

    #expect(runner.isPaused == false)
    #expect(session.pausedAt == nil)
}

@MainActor
@Test("중단한 세션은 abandoned 로 남고 일시정지 표시는 지워진다")
func abandonClearsAndRecordsAsAbandoned() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 2)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    runner.pause()
    runner.abandon()

    #expect(session.state == .abandoned)
    #expect(session.pausedAt == nil)
}

// MARK: - 세션 복원

@MainActor
@Test("앱 재시작 시 진행 중 세션을 찾아 이어받는다")
func restoreFindsInProgressSession() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 2)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)
    session.allSets[0].markSuccess()

    let restored = try #require(try SessionRestore.fetchInProgress(in: context))
    #expect(restored.id == session.id)
}

@MainActor
@Test("종목이 0개인 루틴으로 세션을 시작해도 진행 중으로 남지 않는다")
func startingWithNoExercisesDoesNotStayInProgress() throws {
    // 마크다운 가져오기에서 모든 행이 파싱에 실패하면 종목 0개짜리 루틴이 만들어질 수 있다.
    // init 이 곧바로 .finished 로 판정하면서 session.finish() 를 부르지 않으면
    // phase 는 완료인데 state 는 계속 inProgress 로 남아 재시작마다 이 세션이 복원된다.
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = Routine(name: "빈 루틴")
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)

    #expect(runner.phase == .finished)
    #expect(session.state != .inProgress)
    #expect(try SessionRestore.fetchInProgress(in: context) == nil)
}

@MainActor
@Test("일시정지 중이어도 복원 대상에 포함된다")
func restoreFindsPausedSession() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 1)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)
    session.pause()

    let restored = try SessionRestore.fetchInProgress(in: context)
    #expect(restored?.id == session.id)
}

@MainActor
@Test("진행 중 세션이 없으면 복원 결과가 nil 이다")
func restoreIsNilWhenNothingInProgress() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 1)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)
    session.allSets[0].markSuccess()
    session.finish()

    let restored = try SessionRestore.fetchInProgress(in: context)
    #expect(restored == nil)
}

// MARK: - 전환 상태 (F-4)

@MainActor
@Test("마지막 세트를 기록하면 phase 가 다음 종목으로 전환된다")
func recordingLastSetOfExerciseTransitionsPhase() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeTwoExerciseRoutine()
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let bench = session.sortedExercises[0]
    let fly = session.sortedExercises[1]
    #expect(runner.phase == .recording(bench))

    runner.recordSuccess()

    #expect(runner.phase == .transition(from: bench, to: fly))
}

@MainActor
@Test("건너뛴 세트만 남아도 종목은 완료로 쳐서 전환된다")
func skippedSetsStillCompleteExerciseForTransition() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeTwoExerciseRoutine()
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    runner.skip()

    let bench = session.sortedExercises[0]
    let fly = session.sortedExercises[1]
    #expect(runner.phase == .transition(from: bench, to: fly))
}

@MainActor
@Test("마지막 종목을 끝내면 phase 가 finished 가 된다")
func finishingLastExerciseSetsPhaseToFinished() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeTwoExerciseRoutine()
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    runner.recordSuccess()
    runner.recordSuccess()

    #expect(runner.phase == .finished)
}

@MainActor
@Test("전환 화면으로 넘어간 뒤에도 직전 종목의 마지막 세트를 되돌리면 그 종목 기록 화면으로 돌아온다")
func undoingLastSetAfterTransitionReturnsToRecordingPhase() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeTwoExerciseRoutine()
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let bench = session.sortedExercises[0]
    let fly = session.sortedExercises[1]
    let benchSet = try #require(bench.sortedSets.first)
    runner.recordSuccess()
    #expect(runner.phase == .transition(from: bench, to: fly))

    runner.undo(benchSet)

    #expect(runner.phase == .recording(bench))
}

@MainActor
@Test("임의 이동으로 순서상 다음 종목을 먼저 끝내도 아직 안 끝난 종목으로 전환된다")
func completingOutOfOrderExerciseTransitionsToRemainingIncompleteExercise() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeTwoExerciseRoutine()
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let bench = session.sortedExercises[0]
    let fly = session.sortedExercises[1]
    let flySet = try #require(fly.sortedSets.first)

    // 벤치프레스를 미룬 채 순서를 무시하고 펙덱플라이부터 끝낸다.
    runner.focus(on: flySet)
    #expect(runner.phase == .recording(fly))
    runner.recordSuccess()

    #expect(runner.phase == .transition(from: fly, to: bench))
}

@MainActor
@Test("전환 상태가 다음 종목의 세트 수와 목표를 담는다")
func transitionPhaseCarriesNextExerciseSetsAndTargets() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeTwoExerciseRoutine(setsPerExercise: 2)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    runner.recordSuccess()
    runner.recordSuccess()

    guard case .transition(_, let to) = runner.phase else {
        Issue.record("phase 가 transition 이 아니다: \(runner.phase)")
        return
    }
    #expect(to.sortedSets.count == 2)
    #expect(to.uniformTarget?.weight == 40)
    #expect(to.uniformTarget?.reps == 10)
}

@MainActor
@Test("마지막 세트를 기록하면 세션이 자동으로 완료 처리된다")
func recordingLastSetOfSessionAutoFinishesSession() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 1)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    runner.recordSuccess()

    #expect(runner.phase == .finished)
    #expect(session.state == .completed)
    #expect(session.endedAt != nil)
}

@MainActor
@Test("자동 완료 뒤 마지막 세트를 되돌리면 세션이 다시 진행 중이 된다")
func undoingAfterAutoFinishReopensSession() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 1)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let target = try #require(runner.focusedSet)
    runner.recordSuccess()
    #expect(session.state == .completed)

    runner.undo(target)

    #expect(session.state == .inProgress)
    #expect(session.endedAt == nil)
    #expect(runner.phase == .recording(session.sortedExercises[0]))
}

@MainActor
@Test("순서를 건너뛰어 3번째 종목으로 이동할 수 있다")
func canJumpDirectlyToThirdExerciseOutOfOrder() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeThreeExerciseRoutine()
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let dip = session.sortedExercises[2]
    let dipSet = try #require(dip.nextPendingSet)

    runner.focus(on: dipSet)

    #expect(runner.focusedSet?.id == dipSet.id)
    #expect(runner.phase == .recording(dip))
}

@MainActor
@Test("이동 후 미완료 종목으로 돌아올 수 있다")
func canReturnToAnIncompleteExerciseAfterJumping() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeThreeExerciseRoutine()
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let bench = session.sortedExercises[0]
    let dip = session.sortedExercises[2]
    let dipSet = try #require(dip.nextPendingSet)

    runner.focus(on: dipSet)
    #expect(runner.phase == .recording(dip))

    let benchSet = try #require(bench.nextPendingSet)
    runner.focus(on: benchSet)

    #expect(runner.focusedSet?.id == benchSet.id)
    #expect(runner.phase == .recording(bench))
}

// MARK: - 직전 기록 연동 (F-9)

@MainActor
@Test("초점을 둔 세트의 종목으로 직전 기록을 찾는다")
func focusedLastRecordLooksUpByExercise() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 1)
    context.insert(routine)
    let past = WorkoutSession.start(from: routine, at: Date().addingTimeInterval(-86_400))
    context.insert(past)
    past.allSets[0].markSuccess()
    past.finish()

    let session = WorkoutSession.start(from: routine)
    context.insert(session)
    let lastRecords = try LastRecordLookup.fetchAll(for: session, in: context)

    let runner = SessionRunner(session: session, lastRecords: lastRecords)
    #expect(runner.focusedLastRecord?.succeededAllSets == true)
}

// MARK: - 휴식 측정 (F-5)

@MainActor
@Test("탭 한 번으로 방금 기록한 세트의 휴식이 시작되고, 다시 탭하면 종료된다")
func toggleRestStartsOnLastRecordedSetThenStops() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 2)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let first = try #require(runner.focusedSet)
    let start = Date()
    runner.recordSuccess(at: start)

    runner.toggleRest(at: start)
    #expect(runner.restingSet?.id == first.id)
    #expect(first.isRestRunning)

    runner.toggleRest(at: start.addingTimeInterval(90))
    #expect(runner.restingSet == nil)
    #expect(first.restSeconds == 90)
}

@MainActor
@Test("측정 중인 세트를 세션에서 찾을 수 있다")
func restingSetIsExposedByRunner() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 1)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    #expect(runner.restingSet == nil)

    let target = try #require(runner.focusedSet)
    runner.recordSuccess()
    runner.toggleRest()

    #expect(runner.restingSet?.id == target.id)
}

@MainActor
@Test("휴식 측정 중 다음 세트를 기록하면 이전 세트의 휴식이 자동 종료된다")
func recordingNextSetAutoStopsPreviousSetsRest() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    let routine = makeRoutine(sets: 2)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let first = try #require(runner.focusedSet)
    let start = Date()
    runner.recordSuccess(at: start)
    runner.toggleRest(at: start)
    #expect(first.isRestRunning)

    runner.recordSuccess(at: start.addingTimeInterval(60))

    #expect(first.isRestRunning == false)
    #expect(first.restSeconds == 60)
    #expect(runner.restingSet == nil)
}

@MainActor
@Test("세션을 복원해도 측정 중이던 휴식이 이어진다")
func restoringSessionKeepsRestingTimerRunning() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext

    // 세트가 하나만 남아 있으면 기록과 동시에 세션이 완료 처리되며 휴식도 함께
    // 종료되므로, 복원 시점에 측정이 이어지는 상황을 흉내내려면 세트가 더 남아 있어야 한다.
    let routine = makeRoutine(sets: 2)
    context.insert(routine)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let runner = SessionRunner(session: session)
    let target = try #require(runner.focusedSet)
    let startedAt = Date()
    runner.recordSuccess(at: startedAt)
    runner.toggleRest(at: startedAt)

    // 앱을 재시작한 것처럼 같은 세션으로 새 러너를 만든다 — restStartedAt 은
    // SwiftData 에 저장된 값이라 새 러너도 곧바로 이어받는다(F-5 설계 메모).
    let restoredRunner = SessionRunner(session: session)

    #expect(restoredRunner.restingSet?.id == target.id)
    #expect(restoredRunner.restingSet?.restStartedAt == startedAt)
}

@MainActor
@Test("앱이 다시 떠도 화면 탭으로 직전 세트의 휴식을 시작할 수 있다")
func restStartsAfterRunnerIsRecreated() throws {
    // 워치는 손목을 내리면 앱이 내려가고, 다시 뜨면 저장소에서 세션을 복원해 러너를
    // 새로 만든다. 직전 기록을 메모리에만 두면 그 뒤로 탭이 아무 일도 하지 않는다(F-5).
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let context = container.mainContext
    let routine = Routine(name: "가슴", category: "가슴")
    context.insert(routine)
    routine.appendExercise(named: "벤치프레스").appendSets(count: 3, weight: 40, reps: 10)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)

    let now = Date()
    SessionRunner(session: session).recordSuccess(for: session.allSets[0], at: now)

    let restored = SessionRunner(session: session)
    #expect(restored.lastRecordedSet?.id == session.allSets[0].id)

    restored.toggleRest(at: now.addingTimeInterval(3))
    #expect(restored.restingSet?.id == session.allSets[0].id)
}

// MARK: - 미디어 화면을 보는 동안의 세션 유지 (F-20)

@MainActor
@Test("휴식 중 표시값을 다시 읽어도 기록과 초점은 유지되고 경과 시간만 증가한다")
func readingSessionDuringRestPreservesWorkout() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let routine = makeRoutine(sets: 3)
    container.mainContext.insert(routine)
    let session = WorkoutSession.start(from: routine)
    container.mainContext.insert(session)
    let runner = SessionRunner(session: session)
    let startedAt = Date(timeIntervalSince1970: 1_800_000_000)
    runner.recordSuccess(at: startedAt)
    runner.toggleRest(at: startedAt)
    let resting = try #require(runner.restingSet)
    let focusedID = try #require(runner.focusedSet).id
    let phase = runner.phase

    for elapsed in [30.0, 300.0, 1800.0] {
        #expect(runner.restingSet?.elapsedRest(at: startedAt.addingTimeInterval(elapsed)) == elapsed)
        #expect(runner.focusedSet?.id == focusedID)
        #expect(runner.phase == phase)
        #expect(session.recordedSetCount == 1)
        #expect(session.state == .inProgress)
        #expect(!runner.isPaused)
        #expect(resting.restStartedAt == startedAt)
        #expect(resting.restSeconds == nil)
    }
    runner.toggleRest(at: startedAt.addingTimeInterval(1805))
    #expect(resting.restSeconds == 1805)
}

@MainActor
@Test("미디어 이용 중 상대 기록을 반영해도 진행 중 휴식과 세션을 유지한다")
func remoteRefreshPreservesRunningRest() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let routine = makeRoutine(sets: 3)
    container.mainContext.insert(routine)
    let session = WorkoutSession.start(from: routine)
    container.mainContext.insert(session)
    let runner = SessionRunner(session: session)
    let startedAt = Date(timeIntervalSince1970: 1_800_000_000)
    runner.recordSuccess(at: startedAt)
    let first = try #require(runner.lastRecordedSet)
    // 병합 이후의 모델 상태: 폰에서 다음 세트를 기록하고 그 세트의 휴식을 시작했다.
    let remoteSet = try #require(runner.focusedSet)
    remoteSet.markSuccess(at: startedAt.addingTimeInterval(60))
    remoteSet.startRest(at: startedAt.addingTimeInterval(65))
    runner.refreshFromRemoteChange()

    #expect(session.state == .inProgress)
    #expect(session.recordedSetCount == 2)
    #expect(first.result == .success)
    #expect(runner.focusedSet?.id == session.allSets[2].id)
    #expect(runner.restingSet?.id == remoteSet.id)
    #expect(remoteSet.elapsedRest(at: startedAt.addingTimeInterval(95)) == 30)
}

@MainActor
@Test("화면을 닫으면 진행 중 세션을 중단하고 실제 기록과 휴식 시간을 보존한다")
func dismissSessionPreservesRecordsAndStopsRest() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let routine = makeRoutine(sets: 3)
    container.mainContext.insert(routine)
    let session = WorkoutSession.start(from: routine)
    container.mainContext.insert(session)
    let runner = SessionRunner(session: session)
    let date = Date()
    runner.recordFailure(actualReps: 3, actualWeight: 70, at: date)
    runner.toggleRest(at: date)
    let recorded = try #require(runner.lastRecordedSet)

    #expect(runner.closeForDismissal(at: date.addingTimeInterval(45)))
    #expect(session.state == .abandoned)
    #expect(runner.phase == .finished)
    #expect(runner.restingSet == nil)
    #expect(recorded.actualReps == 3)
    #expect(recorded.performedWeight == 70)
    #expect(recorded.restSeconds == 45)
    #expect(session.recordedSetCount == 1)
    #expect(session.endedAt == date.addingTimeInterval(45))
    try container.mainContext.save()
    #expect(try SessionRestore.fetchInProgress(in: container.mainContext) == nil)
    #expect(!runner.closeForDismissal(at: date.addingTimeInterval(90)))
    #expect(session.endedAt == date.addingTimeInterval(45))
}

@MainActor
@Test("완료 또는 중단된 세션을 닫아도 상태와 종료 시각은 바뀌지 않는다", arguments: [true, false])
func dismissEndedSessionKeepsState(completed: Bool) throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let routine = makeRoutine(sets: 1)
    container.mainContext.insert(routine)
    let session = WorkoutSession.start(from: routine)
    container.mainContext.insert(session)
    let runner = SessionRunner(session: session)
    if completed { runner.recordSuccess() } else { runner.abandon() }
    let state = session.state
    let endedAt = session.endedAt

    #expect(!runner.closeForDismissal(at: Date().addingTimeInterval(60)))
    #expect(session.state == state)
    #expect(session.endedAt == endedAt)
}

@MainActor
@Test("두 번째 종목부터 시작해 성공·실패·건너뜀 후에도 같은 종목을 이어가고 미룬 종목까지 마친다")
func finishSelectedExerciseBeforeReturning() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let routine = makeThreeExerciseRoutine()
    container.mainContext.insert(routine)
    routine.sortedExercises[1].appendSets(count: 3, weight: 40, reps: 10)
    let session = WorkoutSession.start(from: routine)
    container.mainContext.insert(session)
    let runner = SessionRunner(session: session)
    let exercises = session.sortedExercises
    let sets = exercises[1].sortedSets
    runner.focus(on: sets[0])
    runner.recordSuccess()
    #expect(runner.focusedSet?.id == sets[1].id)
    runner.recordFailure(actualReps: 7)
    #expect(runner.focusedSet?.id == sets[2].id)
    runner.skip()
    #expect(runner.focusedSet?.id == sets[3].id)
    runner.recordSuccess()
    #expect(runner.phase == .transition(from: exercises[1], to: exercises[2]))
    #expect(runner.focusedSet?.exercise?.id == exercises[2].id)
    runner.refreshFromRemoteChange()
    #expect(runner.phase == .transition(from: exercises[1], to: exercises[2]))
    #expect(exercises[0].sortedSets.first?.result == .pending)
    runner.recordSuccess()
    #expect(runner.focusedSet?.exercise?.id == exercises[0].id)
    runner.recordSuccess()
    #expect(session.state == .completed)
}

@MainActor
@Test("워치 휴식 중 다음 세트 목표를 유지하고 기록하면 휴식이 자동 종료된다")
func restPreservesNextTarget() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let routine = makeRoutine(sets: 1)
    container.mainContext.insert(routine)
    routine.sortedExercises[0].appendSet(weight: 85, reps: 4)
    let session = WorkoutSession.start(from: routine)
    container.mainContext.insert(session)
    let runner = SessionRunner(session: session)
    let start = session.startedAt
    runner.recordSuccess(at: start)
    runner.toggleRest(at: start)
    #expect(runner.restingSet?.restStartedAt == start)
    #expect(runner.focusedSet?.targetWeight == 85)
    #expect(runner.focusedSet?.targetReps == 4)
    runner.recordFailure(actualReps: 3, at: start.addingTimeInterval(155))
    #expect(runner.restingSet == nil)
    #expect(session.allSets.first?.restSeconds == 155)
}

@MainActor
@Test("워치 중단 확인 중 폰에서 완료되면 뒤늦은 중단이 완료 기록을 덮어쓰지 않는다")
func remoteCompletionWinsOverPendingDismissal() throws {
    let container = try WoofitModelContainer.makeInMemoryContainer()
    let routine = makeRoutine(sets: 2)
    container.mainContext.insert(routine)
    let session = WorkoutSession.start(from: routine)
    container.mainContext.insert(session)
    let runner = SessionRunner(session: session)
    let start = session.startedAt
    runner.recordSuccess(at: start)
    runner.toggleRest(at: start)
    let ended = start.addingTimeInterval(30)
    session.allSets[1].markSuccess(at: ended)
    session.finish(at: ended)
    runner.refreshFromRemoteChange()
    #expect(!runner.closeForDismissal(at: ended.addingTimeInterval(5)))
    #expect(session.state == .completed)
    #expect(session.endedAt == ended)
    #expect(session.allSets[0].restSeconds == 30)
}
