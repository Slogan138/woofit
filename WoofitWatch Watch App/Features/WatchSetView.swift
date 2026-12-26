import SwiftUI
import SwiftData
import WatchKit
import WoofitCore

/// W3 · 워치 세트 실행. 화면이 작으므로 현재 세트 하나만 크게 보여주고
/// 성공·실패 두 버튼과 직전 기록 한 줄로 압축한다(F-3, F-9).
///
/// 배치는 판독값 → 버튼 → 진행률 → 되돌리기 순이다. 폰(계획 15)처럼 액션 바를 하단에
/// 고정하지 않는 것은 좁은 워치 화면에서 고정 바가 화면의 1/3 을 먹기 때문이다 — 워치의 답은
/// 고정이 아니라 순서 재배치이고, 가장 자주 누르는 버튼이 첫 화면 안에 들어오면 된다(계획 18).
struct WatchSetView: View {
    let runner: SessionRunner
    let onEnd: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.watchSyncService) private var syncService
    @Environment(\.workoutSessionController) private var workoutSessionController
    @State private var selectedPage = SessionPage.workout
    @State private var workoutScroll = ScrollPosition(edge: .top)
    @State private var isChoosingExercise = false
    @State private var pendingFailureSet: SessionSet?
    @State private var isConfirmingAbandon = false
    @State private var recordFeedback = RecordFeedback()
    /// 종료 처리를 한 번으로 묶는다. 아래 `finishSession()` 참고.
    @State private var didFinishSession = false
    /// 「계속」을 누른 시각. 누르고도 안내가 곧바로 다시 뜨면 안 된다(F-3).
    @State private var keptGoingAt: Date?

    // 설정에서 바꾼 값이 그대로 반영되도록 저장소를 직접 읽는다. 워치는 폰이 내려보낸
    // 값을 같은 키에 얹어두므로 읽는 코드가 양쪽 같다(F-3).
    @AppStorage(NudgeThresholds.askKey) private var askMinutes = NudgeThresholds.default.askMinutes
    @AppStorage(NudgeThresholds.offerEndKey) private var offerEndMinutes = NudgeThresholds.default.offerEndMinutes

    private var nudgeThresholds: NudgeThresholds {
        NudgeThresholds(askMinutes: askMinutes, offerEndMinutes: offerEndMinutes)
    }

    @ScaledMetric(relativeTo: .largeTitle) private var metricSize = Typography.heroMetricSize

    var body: some View {
        Group {
            if runner.phase == .finished {
                workoutPage
            } else {
                TabView(selection: $selectedPage) {
                    workoutPage
                        .disabled(selectedPage != .workout)
                        .scrollDisabled(selectedPage != .workout)
                        .allowsHitTesting(selectedPage == .workout)
                        .accessibilityHidden(selectedPage != .workout)
                        .tag(SessionPage.workout)

                    NavigationStack {
                        WatchMediaView()
                            .toolbar { closeButton }
                    }
                    .disabled(selectedPage != .media)
                    .allowsHitTesting(selectedPage == .media)
                    .accessibilityHidden(selectedPage != .media)
                    .tag(SessionPage.media)
                }
                // 시스템 플레이어는 화면 전체가 필요하다. 페이지 점도 별도 공간을 차지하지 않게 한다(F-20).
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
            }
        }
        // 손목에서는 화면을 안 볼 때도 기록됐음을 알아야 한다. 성공·실패를 다른 신호로 준다.
        .sensoryFeedback(trigger: recordFeedback) { _, feedback in
            guard feedback.sequence > 0 else { return nil }
            return feedback.isSuccess ? .success : .warning
        }
        .sheet(isPresented: $isChoosingExercise) {
            NavigationStack {
                List(runner.session.sortedExercises) { exercise in
                    Button {
                        guard let next = exercise.nextPendingSet else { return }
                        runner.focus(on: next)
                        isChoosingExercise = false
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(exercise.name)
                                let sets = exercise.sortedSets
                                Text(exercise.isComplete ? "완료" : "\(sets.count { $0.result.isRecorded })/\(sets.count)세트")
                                    .font(Typography.secondary)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if runner.focusedSet?.exercise?.id == exercise.id {
                                Image(systemName: "checkmark")
                                    .accessibilityLabel("현재 종목")
                            }
                        }
                    }
                    .disabled(exercise.isComplete)
                }
                .navigationTitle("종목 이동")
            }
        }
        .sheet(item: $pendingFailureSet) { set in
            WatchFailureInputView(set: set) { actualReps, actualWeight in
                recordFailure(for: set, actualReps: actualReps, actualWeight: actualWeight)
            }
        }
        .confirmationDialog(
            "운동을 중단할까요?",
            isPresented: $isConfirmingAbandon,
            titleVisibility: .visible
        ) {
            // watchOS는 cancel 역할을 상단 X로 대체하므로 계속하기를 명시적으로 표시한다.
            Button("운동 계속하기") { isConfirmingAbandon = false }
            Button("운동 중단하기", role: .destructive) {
                // 코디네이터가 저장·동기화·HealthKit 종료를 한 번에 처리한다(F-14).
                onEnd()
            }
        } message: {
            Text("지금까지의 기록은 저장됩니다.")
        }
        // 기록마다 즉시 큐에 넣는다 — 전송을 기다리게 하면 F-3 100ms 수용 기준이 깨진다(F-8).
        .onChange(of: runner.lastRecordedSet) { _, set in
            guard let set, let payload = SetResultPayload.make(for: set) else { return }
            try? syncService?.sendSetResult(payload)
        }
        // 세트 결과와 달리 종목 선택도 진행 상태를 바꾼다(F-4, F-8).
        .onChange(of: runner.localProgressChangedAt) { _, _ in
            try? syncService?.sendInProgressSession(.make(for: runner.session))
        }
        .onChange(of: runner.restingSet?.restStartedAt) { _, _ in
            try? syncService?.sendInProgressSession(SessionSnapshotPayload.make(for: runner.session))
        }
        // 마지막 세트를 기록하면 SessionRunner 가 세션을 자동으로 완료 처리한다(F-4).
        .onChange(of: runner.phase) { _, phase in
            guard case .finished = phase else { return }
            isConfirmingAbandon = false
            selectedPage = .workout
            if runner.session.state == .completed { finishSession() }
        }
    }

    private enum SessionPage: Hashable {
        case workout
        case media
    }

    private var workoutPage: some View {
        // 미디어가 운동용 내비게이션 여백을 상속하지 않도록 페이지 안에 둔다(F-20).
        NavigationStack {
            workoutContent
                .navigationTitle(runner.session.routineName)
                .navigationBarBackButtonHidden()
                .toolbar {
                    if runner.phase != .finished { closeButton }
                }
        }
    }

    private var closeButton: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("운동 중단", systemImage: "xmark") { isConfirmingAbandon = true }
                .labelStyle(.iconOnly)
        }
    }

    private var workoutContent: some View {
        Group {
            switch runner.phase {
            case .recording(let exercise):
                recordingContent(for: exercise)
            case .transition(let from, let to):
                WatchNextExerciseView(
                    from: from,
                    to: to,
                    lastRecordedSet: runner.lastRecordedSet,
                    onChooseExercise: { isChoosingExercise = true },
                    onStart: {
                        if let next = to.nextPendingSet {
                            runner.focus(on: next)
                        }
                    },
                    onUndoLast: {
                        if let last = runner.lastRecordedSet {
                            runner.undo(last)
                        }
                    }
                )
            case .finished:
                finishedContent
            }
        }
    }

    /// 세션 종료 스냅샷을 보내 세트별 전송 유실을 복구하고, 워치 저장소를 정리한다(F-8).
    /// 자동 완료는 결과 화면을 닫기 전에 전송한다. 중단 확정은 코디네이터가 담당한다(F-14).
    private func finishSession() {
        // 완료 경로에서는 `onChange(of: phase)` 와 「완료」 버튼이 둘 다 여기를 거친다.
        // 막지 않으면 세션마다 스냅샷이 두 번 전송된다 — `transferUserInfo` 는 큐에 쌓여
        // 보장 전송되므로 실제로 두 번 나간다. 반대로 「완료」 쪽을 빼면 빈 세션이
        // 깨진다. 빈 세션은 phase 가 변하지 않아 `onChange` 가 터지지 않고, 그때는
        // 「완료」가 유일한 경로다(계획 17).
        guard !didFinishSession else { return }
        didFinishSession = true

        let snapshot = SessionSnapshotPayload.make(for: runner.session)
        try? syncService?.sendSessionSnapshot(snapshot)
        // 폰이 "진행 중" 으로 계속 보여주지 않도록 이어받기 채널도 최종 상태로 갱신한다(F-8).
        try? syncService?.sendInProgressSession(snapshot)
        try? WatchRetention.prune(in: modelContext)
        Task { await workoutSessionController?.end() }
    }

    private func recordSuccess(for set: SessionSet) {
        runner.recordSuccess(for: set)
        playRecordFeedback(isSuccess: true)
    }

    private func recordFailure(for set: SessionSet, actualReps: Int, actualWeight: Double?) {
        runner.recordFailure(for: set, actualReps: actualReps, actualWeight: actualWeight)
        playRecordFeedback(isSuccess: false)
    }

    /// 기록 햅틱. 단, 이 기록으로 종목이 끝났으면 울리지 않는다.
    /// `WatchNextExerciseView` 가 `onAppear` 에서 `.notification` 을 치는데 여기서 한 번 더
    /// 치면 두 신호가 겹쳐 "종목이 끝났다"는 F-4 의 알림이 뜻을 잃는다(계획 18).
    private func playRecordFeedback(isSuccess: Bool) {
        guard case .recording = runner.phase else { return }
        recordFeedback = RecordFeedback(isSuccess: isSuccess, sequence: recordFeedback.sequence + 1)
    }

    @ViewBuilder
    private func recordingContent(for exercise: SessionExercise) -> some View {
        ScrollView {
            VStack(spacing: 5) {
                if let set = runner.focusedSet {
                    Button {
                        isChoosingExercise = true
                    } label: {
                        HStack(spacing: 5) {
                            Text(exercise.name)
                                .font(Typography.itemName)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption.bold())
                                .foregroundStyle(Color.accentColor)
                        }
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("종목 이동, \(exercise.name)")

                    SetProgressPips(sets: exercise.sortedSets, focusedSetID: set.id)

                    setReadout(for: set)

                    HStack(spacing: 6) {
                        Button("실패") { pendingFailureSet = set }
                            .buttonStyle(.bordered)
                            .tint(SetResult.failure.tintColor)
                        Button("성공") { recordSuccess(for: set) }
                            .buttonStyle(.borderedProminent)
                            // 바를 잡은 손·땀 손이 이 앱의 실제 사용 맥락이라 더블 탭으로도
                            // 기록되게 한다. 애플이 정한 표준 제스처다(원칙 1).
                            // 화면 밖 컨트롤도 단축키 후보가 되므로 선택 페이지로 제한한다(F-20).
                            .handGestureShortcut(.primaryAction, isEnabled: selectedPage == .workout && !isChoosingExercise && !isConfirmingAbandon)
                    }
                    // 땀 손으로 가장 자주 누르는 버튼이라 최소 터치 영역을 키운다(디자인 토큰 계획 ⑤).
                    .controlSize(.large)

                    SessionNudgeView(
                        idleSince: idleSince,
                        thresholds: nudgeThresholds,
                        onKeepGoing: { keptGoingAt = Date() },
                        onEnd: { isConfirmingAbandon = true }
                    )

                    Text("\(runner.session.completedExerciseCount)/\(runner.session.totalExerciseCount) 종목 · \(runner.session.recordedSetCount)/\(runner.session.totalSetCount) 세트")
                        .font(Typography.secondary)
                        .foregroundStyle(.secondary)
                }

                // 워치는 세트 목록을 전부 보여줄 수 없어 방금 기록한 세트 하나만 되돌릴 수 있게 한다.
                // 워치는 실수 탭이 잦아 되돌리기 경로가 반드시 있어야 한다(F-3).
                if let last = runner.lastRecordedSet {
                    Button("\(last.order + 1)세트 되돌리기") { runner.undo(last) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .font(Typography.secondary)
                }
            }
            .padding(.horizontal, 2)
            .contentShape(Rectangle())
            // 버튼·되돌리기 링크의 제스처가 더 안쪽이라 우선하므로, 여기 닿는 탭은
            // 그 밖의 화면 전체를 뜻한다(F-5 수용 기준). 배터리 때문에 Timer 대신
            // WatchRestView 가 TimelineView 로 표시만 갱신한다.
            .onTapGesture {
                guard selectedPage == .workout else { return }
                runner.toggleRest()
            }
        }
        .scrollPosition($workoutScroll)
        .onChange(of: runner.restingSet?.restStartedAt) { _, startedAt in
            if startedAt != nil { workoutScroll.scrollTo(edge: .top) }
        }
    }

    /// 안내 판정의 기준 시각. 「계속」을 눌렀으면 그 시각부터 다시 센다(계획 21).
    private var idleSince: Date {
        max(runner.session.lastActivityAt, keptGoingAt ?? .distantPast)
    }

    /// 휴식 전후 기록 버튼이 움직이지 않도록 두 표시가 같은 공간을 차지한다(F-5).
    private func setReadout(for set: SessionSet) -> some View {
        let startedAt = runner.restingSet?.restStartedAt
        return VStack(spacing: 2) {
            Group {
                if let startedAt {
                    WatchRestView(startedAt: startedAt)
                } else {
                    targetReadout(for: set)
                }
            }
            .frame(height: metricSize * 1.25)

            ZStack {
                Text("다음 \(WeightFormatter.target(weight: set.targetWeight, reps: set.targetReps))")
                    .font(Typography.secondary.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .opacity(startedAt == nil ? 0 : 1)
                    .accessibilityHidden(startedAt == nil)
                if let record = runner.focusedLastRecord {
                    lastRecordLine(record, targetWeight: set.targetWeight)
                        .opacity(startedAt == nil ? 1 : 0)
                        .accessibilityHidden(startedAt != nil)
                }
            }
        }
    }

    /// 이 화면의 주인공. 목표 무게를 가장 크게 두고 횟수는 그 절반으로 딸려 붙인다 —
    /// 손목을 흘긋 봤을 때 먼저 확인하는 값이 무게다.
    private func targetReadout(for set: SessionSet) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(WeightFormatter.string(set.targetWeight))
                .font(Typography.heroMetric(metricSize))
                .contentTransition(.numericText())
            Text("× \(set.targetReps)")
                .font(Typography.heroMetric(metricSize * 0.5))
                .foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.5)
    }

    /// 직전 기록과 오늘 목표의 차이를 한 줄에 붙여 둔다(F-9).
    /// 두 값이 같은 무게(`topWeight`)를 기준으로 삼는 것은 `compactSummary` 쪽에서 보장한다.
    private func lastRecordLine(_ record: LastRecord, targetWeight: Double) -> some View {
        HStack(spacing: 4) {
            Text(record.compactSummary)
                .font(Typography.secondary)
                .foregroundStyle(.secondary)
            if let delta = record.weightDelta(toTarget: targetWeight) {
                DeltaBadge(delta: delta)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private var finishedContent: some View {
        VStack(spacing: 10) {
            Text("모든 세트를 기록했습니다")
                .font(Typography.itemName)
                .multilineTextAlignment(.center)
            // 세션 완료 처리는 SessionRunner 가 phase 를 finished 로 바꿀 때 이미 끝났다(F-4).
            // 여기서 finishSession() 을 부르는 것은 onChange 한 경로에만 기대지 않으려는
            // 방어다. 두 번 실행되지 않는 것은 finishSession() 이 보장한다.
            Button("완료") {
                finishSession()
                onEnd()
            }
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 2)
    }
}

/// 기록 햅틱 트리거. `sensoryFeedback(trigger:)` 는 값이 바뀔 때만 울리므로,
/// 성공을 연달아 눌러도 값이 달라지도록 순번을 함께 담는다.
/// `sequence == 0` 은 초기값이라 화면이 뜨는 순간에는 울리지 않는다.
private struct RecordFeedback: Equatable {
    var isSuccess = true
    var sequence = 0
}

/// 현재 종목의 세트 진행. `"3세트"` 텍스트를 대체한다 — 좁은 화면에서 글자보다 싸면서
/// 몇 세트 중 몇 번째인지까지 한 번에 보인다.
///
/// 색만으로 구분하지 않기 위해 기록된 세트는 채운 원, 남은 세트는 테두리 원,
/// 현재 세트는 링을 두른 원으로 그린다(PRD §9).
private struct SetProgressPips: View {
    let sets: [SessionSet]
    let focusedSetID: UUID?

    var body: some View {
        HStack(spacing: 5) {
            ForEach(sets) { set in
                pip(for: set)
                    .frame(width: 7, height: 7)
                    .overlay {
                        if set.id == focusedSetID {
                            Circle().stroke(ColorRole.accent.opacity(0.3), lineWidth: 3)
                        }
                    }
            }
        }
        // 점은 장식이라 탭을 먹지 않아야 한다 — 여기서 막히면 "화면 아무 곳이나 탭"
        // (F-5)이 이 영역에서만 조용히 죽는다.
        .allowsHitTesting(false)
        // 대체한 `"3세트"` 텍스트가 읽어주던 정보를 그대로 남긴다.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        guard let index = sets.firstIndex(where: { $0.id == focusedSetID }) else {
            return "\(sets.count)세트"
        }
        return "\(sets.count)세트 중 \(index + 1)번째"
    }

    @ViewBuilder
    private func pip(for set: SessionSet) -> some View {
        if set.result.isRecorded {
            Circle().fill(set.result.tintColor)
        } else if set.id == focusedSetID {
            Circle().fill(ColorRole.accent)
        } else {
            Circle().stroke(Color.secondary.opacity(0.6), lineWidth: 1.5)
        }
    }
}

/// 직전 기록 대비 증감(F-9). 손목에서 뺄셈을 시키지 않는 것이 전부이고,
/// **다음 무게를 제안하지 않는다** — 제안은 F-11 이고 M3 다.
private struct DeltaBadge: View {
    let delta: Double

    /// 부호가 방향을 이미 말하므로 색은 "지난번보다 올렸다"만 강조한다.
    /// 감량도 정상적인 판단이라 경고색을 쓰지 않는다.
    private var tint: Color { delta > 0 ? ColorRole.accent : .secondary }

    var body: some View {
        Text(WeightFormatter.delta(delta))
            .font(Typography.secondary.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(tint.opacity(0.15), in: .capsule)
            .accessibilityLabel("지난 기록 대비 \(WeightFormatter.delta(delta))")
    }
}

#Preview {
    let container = try! WoofitModelContainer.makeInMemoryContainer()
    let routine = Routine(name: "월요일 가슴")
    container.mainContext.insert(routine)
    routine.appendExercise(named: "벤치프레스").appendSets(count: 3, weight: 40, reps: 10)

    let session = WorkoutSession.start(from: routine)
    container.mainContext.insert(session)
    let runner = SessionRunner(session: session)

    return WatchSetView(runner: runner, onEnd: {})
        .modelContainer(container)
}
