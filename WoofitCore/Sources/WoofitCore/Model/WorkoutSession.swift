import Foundation
import SwiftData

/// 실제로 수행한 운동 한 회차.
///
/// 시작 시점의 루틴을 **복사해서** 담는다(PRD §7 스냅샷).
/// 참조만 하면 다음 주에 무게를 올리려고 루틴을 고쳤을 때 지난달 기록까지 같이 바뀐다.
@Model
public final class WorkoutSession {
    public var id: UUID = UUID()
    /// 어느 루틴에서 시작했는지 표시하기 위한 값. 조회에는 쓰지 않는다.
    public var routineID: UUID?
    public var routineName: String = ""
    public var category: String = ""
    public var startedAt: Date = Date()
    public var endedAt: Date?
    public var stateRaw: String = SessionState.inProgress.rawValue
    /// 일시정지 시작 시각. 일시정지 중일 때만 값이 있다. 세션 복원에 쓴다(F-3).
    public var pausedAt: Date?
    /// 기록 없이 종목만 옮긴 경우도 복원한다(F-4, F-8).
    public internal(set) var focusedSetID: UUID?
    public internal(set) var focusUpdatedAt: Date?
    /// 과거 운동일지 가져오기(F-13)의 비고 열. 무게를 그렇게 정한 판단 근거 등을 담는다.
    public var note: String = ""

    @Relationship(deleteRule: .cascade, inverse: \SessionExercise.session)
    public var exercises: [SessionExercise]? = []

    public init(
        id: UUID = UUID(),
        routineID: UUID? = nil,
        routineName: String = "",
        category: String = "",
        startedAt: Date = Date()
    ) {
        self.id = id
        self.routineID = routineID
        self.routineName = routineName
        self.category = category
        self.startedAt = startedAt
        self.stateRaw = SessionState.inProgress.rawValue
        self.exercises = []
    }
}

// MARK: - 스냅샷 생성

public extension WorkoutSession {
    /// 루틴 내용을 통째로 복사해 새 세션을 만든다.
    static func start(from routine: Routine, at date: Date = Date()) -> WorkoutSession {
        let session = WorkoutSession(
            routineID: routine.id,
            routineName: routine.resolvedTitle,
            category: routine.category,
            startedAt: date
        )

        var copiedExercises: [SessionExercise] = []
        for planned in routine.sortedExercises {
            let exercise = SessionExercise(name: planned.name, order: planned.order)
            exercise.session = session

            var copiedSets: [SessionSet] = []
            for plannedSet in planned.sortedSets {
                let set = SessionSet(
                    order: plannedSet.order,
                    targetWeight: plannedSet.targetWeight,
                    targetReps: plannedSet.targetReps
                )
                set.exercise = exercise
                copiedSets.append(set)
            }
            exercise.sets = copiedSets
            copiedExercises.append(exercise)
        }
        session.exercises = copiedExercises
        return session
    }
}

// MARK: - 상태와 진행

public extension WorkoutSession {
    var state: SessionState {
        get { SessionState(rawValue: stateRaw) ?? .inProgress }
        set { stateRaw = newValue.rawValue }
    }

    var sortedExercises: [SessionExercise] {
        (exercises ?? []).sorted { $0.order < $1.order }
    }

    var allSets: [SessionSet] {
        sortedExercises.flatMap(\.sortedSets)
    }

    var duration: TimeInterval {
        (endedAt ?? Date()).timeIntervalSince(startedAt)
    }

    var totalExerciseCount: Int { sortedExercises.count }

    var completedExerciseCount: Int { sortedExercises.count { $0.isComplete } }

    var totalSetCount: Int { allSets.count }

    /// 기록할 세트가 하나도 없는 세션. 운동 세션(F-14)을 시작할 이유가 없다.
    /// 이 판단을 화면에 두면 `swift test` 가 닿지 않는다 — 실제로 그래서 놓쳤다(계획 17).
    var hasRecordableSets: Bool { totalSetCount > 0 }

    var recordedSetCount: Int { allSets.count { $0.result.isRecorded } }

    var successSetCount: Int { allSets.count { $0.result == .success } }

    /// 아직 결과가 없는 세트가 하나라도 있으면 `false`.
    var isFullyRecorded: Bool { allSets.allSatisfy { $0.result.isRecorded } }

    /// 다음에 수행해야 할 세트. 앞에서부터 첫 `pending` 을 찾는다.
    var nextPendingSet: SessionSet? {
        allSets.first { $0.result == .pending }
    }

    /// 위치가 없는 기존 기록은 루틴 순서를 따르고, 이미 처리한 세트는 다시 열지 않는다.
    var resumeSet: SessionSet? {
        guard let focusedSetID, let selected = allSets.first(where: { $0.id == focusedSetID })
        else { return nextPendingSet }
        if selected.result == .pending { return selected }
        return selected.exercise?.nextPendingSet ?? nextPendingSet
    }

    /// 현재 진행 중인 종목. 남은 세트가 있는 첫 종목이다.
    var currentExercise: SessionExercise? {
        sortedExercises.first { !$0.isComplete }
    }

    /// 지정한 종목 다음으로 수행할 종목(F-4).
    func exercise(after exercise: SessionExercise) -> SessionExercise? {
        let all = sortedExercises
        guard let index = all.firstIndex(where: { $0.id == exercise.id }) else { return nil }
        return all[(index + 1)...].first
    }

    /// 이 세션에서 마지막으로 무언가 일어난 시각. 기록이 하나도 없으면 시작 시각이다.
    /// **새 저장 프로퍼티를 만들지 않는다** — 필요한 값이 이미 기록 안에 있고, 저장을
    /// 늘리면 CloudKit 제약(§7)과 동기화 payload 를 함께 손봐야 한다(계획 21).
    var lastActivityAt: Date { allSets.compactMap(\.recordedAt).max() ?? startedAt }

    /// 지금도 살아 있는 세션인가(PRD D14). 날이 바뀌었으면 끝난 것으로 본다 —
    /// "오늘 시작한 세션인가"가 사람이 판단하는 기준과 같고, 시간 기준(예: 6시간)은
    /// 자정 넘어 운동한 경우를 어중간하게 자른다.
    func isLive(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard state == .inProgress else { return false }
        return calendar.isDate(lastActivityAt, inSameDayAs: date)
    }

    /// 가장 최근에 기록한 세트. 앱이 다시 뜬 뒤에도 "직전 세트의 휴식"(F-5)과
    /// "직전 기록 되돌리기"(F-3)를 이어가려면 메모리가 아니라 저장소에서 찾아야 한다.
    var lastRecordedSet: SessionSet? {
        allSets.compactMap { set in set.recordedAt.map { (set, $0) } }
            .max { $0.1 < $1.1 }?.0
    }

    /// 측정 중인 휴식이 있으면 돌려준다. 세션 복원 시 이 값으로 타이머를 되살린다.
    var restingSet: SessionSet? {
        allSets.first { $0.restStartedAt != nil }
    }

    var isPaused: Bool { pausedAt != nil }

    /// 진행 중인 세션은 지울 수 없다 — 먼저 `abandon()` 으로 중단해야 한다(F-12, D7).
    var isDeletable: Bool { state != .inProgress }

    /// 일시정지한다. 진행 중이 아니거나 이미 일시정지 중이면 아무 일도 하지 않는다.
    func pause(at date: Date = Date()) {
        guard state == .inProgress, pausedAt == nil else { return }
        pausedAt = date
    }

    /// 재개한다.
    func resume() {
        pausedAt = nil
    }

    /// 측정하지 않은 세트를 뺀 평균 휴식 시간.
    var averageRestSeconds: Double? {
        let values = allSets.compactMap(\.restSeconds)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    /// 세션을 끝낸다. 남은 `pending` 세트가 있으면 중단으로 기록한다.
    func finish(at date: Date = Date()) {
        restingSet?.stopRest(at: date)
        pausedAt = nil
        endedAt = date
        state = isFullyRecorded ? .completed : .abandoned
    }

    /// 사용자가 명시적으로 그만둔 경우.
    func abandon(at date: Date = Date()) {
        restingSet?.stopRest(at: date)
        pausedAt = nil
        endedAt = date
        state = .abandoned
    }

    /// 완료 처리를 되돌린다. 마지막 세트를 자동 완료 후에 되돌리면 다시 진행 중으로
    /// 돌아가야 세션 복원 대상에 다시 잡히고 소요 시간이 그 시점에 멈춰 있지 않는다(F-4).
    func reopen() {
        endedAt = nil
        state = .inProgress
    }
}
