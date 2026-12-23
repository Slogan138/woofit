import Testing
import Foundation
import SwiftData
@testable import WoofitCore

/// 세션 이어받기(F-8). 폰에서 시작한 세션이 워치에, 워치에서 시작한 세션이 폰에 나타나야 한다.
///
/// **이 기능은 절반만 구현된 채로 오래 남아 있었다.** `sendInProgressSession` 은 있었지만
/// 부르는 곳이 없었고, 받는 쪽도 그 키를 꺼내지 않았다. 테스트가 없어서 조용했다.
/// 아래는 화면을 거치지 않고 병합 규칙만 고정한다 — 전송 자체는 실기기에서 확인한다.

@MainActor
private func makeContainer() throws -> ModelContainer {
    try WoofitModelContainer.makeInMemoryContainer()
}

@MainActor
private func startedSession(named name: String, in context: ModelContext) -> WorkoutSession {
    let routine = Routine(name: name, category: "가슴")
    context.insert(routine)
    routine.appendExercise(named: "벤치프레스").appendSets(count: 3, weight: 40, reps: 10)
    let session = WorkoutSession.start(from: routine)
    context.insert(session)
    return session
}

@MainActor
@Test("다른 기기에서 시작한 세션이 그대로 반영된다")
func inProgressSessionArrives() throws {
    let container = try makeContainer()
    let source = container.mainContext
    let session = startedSession(named: "월요일 가슴", in: source)
    let payload = SessionSnapshotPayload.make(for: session)

    // 받는 쪽 — 아직 이 세션을 모른다. **컨테이너를 잡아둔다** — `mainContext` 만 받으면
    // 컨테이너가 해제되면서 컨텍스트가 함께 무너진다.
    let targetContainer = try makeContainer()
    let target = targetContainer.mainContext
    #expect(try target.fetch(FetchDescriptor<WorkoutSession>()).isEmpty)

    try SyncMerger.mergeInProgress(payload, into: target)

    let merged = try #require(try target.fetch(FetchDescriptor<WorkoutSession>()).first)
    #expect(merged.id == session.id)
    #expect(merged.routineName == "월요일 가슴")
    #expect(merged.state == .inProgress)
    #expect(merged.totalSetCount == 3)
}

@MainActor
@Test("이미 받은 세션이 다시 와도 중복되지 않는다")
func mergingTwiceKeepsOneSession() throws {
    let container = try makeContainer()
    let session = startedSession(named: "월요일 가슴", in: container.mainContext)
    let payload = SessionSnapshotPayload.make(for: session)

    let targetContainer = try makeContainer()
    let target = targetContainer.mainContext
    try SyncMerger.mergeInProgress(payload, into: target)
    try SyncMerger.mergeInProgress(payload, into: target)

    #expect(try target.fetch(FetchDescriptor<WorkoutSession>()).count == 1)
}

@MainActor
@Test("상대가 세션을 끝내면 그 상태까지 따라온다")
func finishedStateArrives() throws {
    let container = try makeContainer()
    let session = startedSession(named: "월요일 가슴", in: container.mainContext)

    let targetContainer = try makeContainer()
    let target = targetContainer.mainContext
    try SyncMerger.mergeInProgress(SessionSnapshotPayload.make(for: session), into: target)

    // 세트를 남긴 채 끝내면 중단으로 기록되므로(기존 규칙) 전부 기록한 뒤 끝낸다.
    for set in session.allSets { set.markSuccess() }
    session.finish()
    try SyncMerger.mergeInProgress(SessionSnapshotPayload.make(for: session), into: target)

    let merged = try #require(try target.fetch(FetchDescriptor<WorkoutSession>()).first)
    #expect(merged.state == .completed)
}

@MainActor
@Test("남아 있던 다른 진행 중 세션은 지워지지 않고 중단으로 남는다")
func staleSessionIsAbandonedNotDeleted() throws {
    // 두 기기에서 동시에 시작하는 일은 없다는 전제지만, 어긋났을 때 기록이 조용히
    // 사라지는 것이 이 앱에서 가장 나쁜 결과다. 중단으로 남으면 목록에서 확인할 수 있다.
    let container = try makeContainer()
    let target = container.mainContext
    let local = startedSession(named: "로컬 세션", in: target)
    let localID = local.id

    let otherContainer = try makeContainer()
    let incoming = startedSession(named: "다른 기기 세션", in: otherContainer.mainContext)
    try SyncMerger.mergeInProgress(SessionSnapshotPayload.make(for: incoming), into: target)

    let all = try target.fetch(FetchDescriptor<WorkoutSession>())
    #expect(all.count == 2)
    let stale = try #require(all.first { $0.id == localID })
    #expect(stale.state == .abandoned)
    let arrived = try #require(all.first { $0.id == incoming.id })
    #expect(arrived.state == .inProgress)
}

@MainActor
@Test("이어받은 세션에 기록한 세트가 상대에게 반영된다")
func recordedSetsArrive() throws {
    let container = try makeContainer()
    let session = startedSession(named: "월요일 가슴", in: container.mainContext)

    let targetContainer = try makeContainer()
    let target = targetContainer.mainContext
    try SyncMerger.mergeInProgress(SessionSnapshotPayload.make(for: session), into: target)

    let first = try #require(session.allSets.first)
    first.markSuccess()
    try SyncMerger.mergeInProgress(SessionSnapshotPayload.make(for: session), into: target)

    let merged = try #require(try target.fetch(FetchDescriptor<WorkoutSession>()).first)
    #expect(merged.recordedSetCount == 1)
}

// MARK: - 옛 컨텍스트 재병합 (F-8, F-5)

/// `updateApplicationContext` 로 받은 것은 상대 기기에 계속 남아 있고, 앱이 앞으로 나올
/// 때마다(`consumeReceivedContext`) 다시 읽힌다. **손목을 올릴 때마다 같은 옛 스냅샷이
/// 병합된다**는 뜻이라, 그 병합이 지금 진행 중인 세션을 건드리면 안 된다.

@MainActor
@Test("끝난 세션 스냅샷이 도착해도 진행 중인 세션은 중단되지 않는다")
func finishedSnapshotDoesNotAbandonLiveSession() throws {
    let container = try makeContainer()
    let context = container.mainContext

    // 폰이 마지막으로 보낸 컨텍스트가 이미 끝난 세션일 수 있다.
    let previous = startedSession(named: "아침 가슴", in: context)
    for set in previous.allSets { set.markSuccess() }
    previous.finish()
    let stale = SessionSnapshotPayload.make(for: previous)

    let live = startedSession(named: "저녁 가슴", in: context)

    try SyncMerger.mergeInProgress(stale, into: context)

    #expect(live.state == .inProgress)
}

@MainActor
@Test("먼저 시작한 세션이 도착해도 나중에 시작한 진행 중 세션이 이긴다")
func olderInProgressSnapshotDoesNotAbandonNewerSession() throws {
    let container = try makeContainer()
    let context = container.mainContext
    let routine = Routine(name: "가슴", category: "가슴")
    context.insert(routine)
    routine.appendExercise(named: "벤치프레스").appendSets(count: 3, weight: 40, reps: 10)

    let earlier = WorkoutSession.start(from: routine, at: Date().addingTimeInterval(-3_600))
    context.insert(earlier)
    let payload = SessionSnapshotPayload.make(for: earlier)

    let later = WorkoutSession.start(from: routine)
    context.insert(later)

    try SyncMerger.mergeInProgress(payload, into: context)

    #expect(later.state == .inProgress)
    #expect(earlier.state == .inProgress)
}

@MainActor
@Test("옛 컨텍스트를 다시 병합해도 재던 휴식이 멈추지 않는다")
func staleContextKeepsRestRunning() throws {
    // 손목을 내렸다 올리면 휴식 타이머가 리셋되던 버그. 세션이 중단 처리되면서
    // `abandon()` 이 휴식 측정을 함께 끝냈고, 다음 세트를 기록하면 `reopen()` 으로
    // 되살아나 세션은 멀쩡해 보이고 타이머만 사라진 것처럼 보였다(F-5).
    let container = try makeContainer()
    let context = container.mainContext

    let previous = startedSession(named: "아침 가슴", in: context)
    for set in previous.allSets { set.markSuccess() }
    previous.finish()
    let stale = SessionSnapshotPayload.make(for: previous)

    let live = startedSession(named: "저녁 가슴", in: context)
    let runner = SessionRunner(session: live)
    let now = Date()
    runner.recordSuccess(for: live.allSets[0], at: now)
    runner.toggleRest(at: now.addingTimeInterval(2))

    try SyncMerger.mergeInProgress(stale, into: context)

    #expect(runner.restingSet != nil)
    #expect(live.allSets[0].restSeconds == nil)
}

@MainActor
@Test("뒤늦은 세트 기록과 스냅샷이 휴식 시작과 종료를 되돌리지 않는다")
func delayedUpdatesPreserveRest() throws {
    let watch = try makeContainer()
    let phone = try makeContainer()
    let session = startedSession(named: "워치 운동", in: watch.mainContext)
    let set = try #require(session.allSets.first)
    let recorded = session.startedAt
    set.markSuccess(at: recorded)
    let queued = try #require(SetResultPayload.make(for: set))

    let started = recorded.addingTimeInterval(5)
    set.startRest(at: started)
    let running = SessionSnapshotPayload.make(for: session)
    try SyncMerger.mergeInProgress(running, into: phone.mainContext)
    let received = try #require(try SyncMerger.merge(queued, into: phone.mainContext))
    #expect(received.restStartedAt == started)

    set.stopRest(at: started.addingTimeInterval(45))
    try SyncMerger.mergeInProgress(.make(for: session), into: phone.mainContext)
    try SyncMerger.mergeInProgress(running, into: phone.mainContext)
    #expect(received.restStartedAt == nil)
    #expect(received.restSeconds == 45)
}

@MainActor
@Test("구버전의 진행 중 휴식을 복원하고 늦게 온 세트 결과로 지우지 않는다")
func legacyRestSurvivesDelayedRecord() throws {
    let watch = try makeContainer()
    let phone = try makeContainer()
    let session = startedSession(named: "워치 운동", in: watch.mainContext)
    let set = try #require(session.allSets.first)
    set.markSuccess(at: session.startedAt)
    let queued = try #require(SetResultPayload.make(for: set))
    let started = session.startedAt.addingTimeInterval(10)
    var legacy = queued
    legacy.restStartedAt = started
    let decoded = try JSONDecoder().decode(SetResultPayload.self, from: JSONEncoder().encode(legacy))

    let received = try #require(try SyncMerger.merge(decoded, into: phone.mainContext))
    try SyncMerger.merge(queued, into: phone.mainContext)
    #expect(received.restStartedAt == started)
}

@MainActor
@Test("더 최신 세트 결과가 있어도 다른 기기의 휴식 종료는 반영된다")
func newerResultPreservesIndependentRestUpdate() throws {
    let watch = try makeContainer()
    let phone = try makeContainer()
    let session = startedSession(named: "워치 운동", in: watch.mainContext)
    let set = try #require(session.allSets.first)
    let recorded = session.startedAt
    set.markSuccess(at: recorded)
    let queued = try #require(SetResultPayload.make(for: set))
    let received = try #require(try SyncMerger.merge(queued, into: phone.mainContext))
    received.markFailure(actualReps: 3, at: recorded.addingTimeInterval(15))

    set.startRest(at: recorded.addingTimeInterval(5))
    set.stopRest(at: recorded.addingTimeInterval(25))
    try SyncMerger.mergeInProgress(.make(for: session), into: phone.mainContext)
    #expect(received.result == .failure)
    #expect(received.restSeconds == 20)
}

@MainActor
@Test("폰에서 기록 없이 바꾼 종목을 워치가 이어받고 재실행·역순 수신 후에도 최신 세트를 유지한다")
func selectedExerciseSurvivesHandoff() throws {
    let phone = try makeContainer()
    let watch = try makeContainer()
    let routine = Routine(name: "순서 변경")
    phone.mainContext.insert(routine)
    for name in ["스쿼트", "레그 컬"] {
        routine.appendExercise(named: name).appendSets(count: 3, weight: 40, reps: 10)
    }
    let session = WorkoutSession.start(from: routine)
    phone.mainContext.insert(session)
    let source = SessionRunner(session: session)
    let original = SessionSnapshotPayload.make(for: session)
    let target = watch.mainContext
    try SyncMerger.mergeInProgress(original, into: target)
    let stored = try #require(try SessionRestore.fetchInProgress(in: target))
    let receiver = SessionRunner(session: stored)
    let sets = session.sortedExercises[1].sortedSets
    source.focus(on: sets[0])
    let selected = SessionSnapshotPayload.make(for: session)
    #expect(selected != original)
    let data = try JSONEncoder().encode(selected)
    try SyncMerger.mergeInProgress(JSONDecoder().decode(SessionSnapshotPayload.self, from: data), into: target)
    receiver.refreshFromRemoteChange()
    #expect(receiver.focusedSet?.id == sets[0].id)
    source.recordSuccess()
    try SyncMerger.mergeInProgress(.make(for: session), into: target)
    try SyncMerger.mergeInProgress(selected, into: target)
    try SyncMerger.mergeInProgress(original, into: target)
    receiver.refreshFromRemoteChange()
    #expect(receiver.focusedSet?.id == sets[1].id)
    #expect(SessionRunner(session: stored).focusedSet?.id == sets[1].id)
    #expect(receiver.localProgressChangedAt == nil)
    #expect(SessionLiveSnapshot.make(for: stored)?.exerciseName == "레그 컬")
    let priorProgress = SessionSnapshotPayload.make(for: session)
    receiver.focus(on: stored.sortedExercises[0].sortedSets[1])
    try SyncMerger.mergeInProgress(priorProgress, into: target)
    receiver.refreshFromRemoteChange()
    #expect(receiver.focusedSet?.id == stored.sortedExercises[0].sortedSets[1].id)
    try SyncMerger.mergeInProgress(.make(for: stored), into: phone.mainContext)
    source.refreshFromRemoteChange()
    #expect(source.focusedSet?.id == session.sortedExercises[0].sortedSets[1].id)
}

@MainActor
@Test("재연결로 늦게 들어온 진행 스냅샷은 이미 종료한 세션을 다시 열지 않는다")
func progressRetryCannotReopenEndedSession() throws {
    let container = try makeContainer()
    let session = startedSession(named: "운동", in: container.mainContext)
    let stale = SessionSnapshotPayload.make(for: session)
    session.abandon()
    let end = session.endedAt
    try SyncMerger.mergeInProgress(stale, into: container.mainContext)
    #expect(session.state == .abandoned)
    #expect(session.endedAt == end)
}
