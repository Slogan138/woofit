import SwiftUI
import SwiftData
import WoofitCore

/// P2 · 루틴 상세. 전 종목·전 세트를 보여준다(F-2).
/// 이 화면에 들어오는 이유가 대부분 "시작"이므로 버튼을 하단에 고정한다(계획 16).
struct RoutineDetailView: View {
    let routine: Routine

    @State private var isEditing = false

    var body: some View {
        List {
            RoutineOverview(routine: routine, isToday: false)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            if !routine.note.isEmpty {
                Label(routine.note, systemImage: "note.text")
                    .font(.subheadline)
            }
            if routine.sortedExercises.isEmpty {
                ContentUnavailableView("종목이 없습니다", systemImage: "dumbbell",
                                       description: Text("편집에서 종목을 추가하세요."))
            }

            ForEach(routine.sortedExercises) { exercise in
                Section {
                    // 무게·횟수가 전부 같으면 한 줄로 접는다. 같은 값이 다섯 줄 반복되면
                    // 피라미드 세트처럼 값이 실제로 다른 종목과 구분이 안 된다.
                    if let uniform = exercise.uniformTarget {
                        LabeledContent(
                            "\(exercise.sortedSets.count)세트",
                            value: WeightFormatter.target(weight: uniform.weight, reps: uniform.reps)
                        )
                    } else {
                        ForEach(exercise.sortedSets) { set in
                            LabeledContent(
                                "\(set.order + 1)세트",
                                value: WeightFormatter.target(weight: set.targetWeight, reps: set.targetReps)
                            )
                        }
                    }
                } header: {
                    Text(exercise.name)
                        .font(Typography.itemName)
                        .foregroundStyle(.primary)
                        .textCase(nil)
                }
            }
        }
        .navigationTitle("루틴 상세")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("편집") { isEditing = true }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !routine.sortedExercises.isEmpty {
                RoutineStartBar(routine: routine)
            }
        }
        .sheet(isPresented: $isEditing) {
            NavigationStack {
                RoutineEditorView(routine: routine)
            }
        }
    }
}

#Preview {
    let routine = Routine(name: "월요일 가슴", category: "가슴", weekdayMask: Weekday.mask(of: [.monday]))
    let bench = routine.appendExercise(named: "벤치프레스")
    bench.appendSets(count: 5, weight: 80, reps: 5)

    return NavigationStack {
        RoutineDetailView(routine: routine)
    }
    .environment(SessionCoordinator())
    .modelContainer(try! WoofitModelContainer.makeInMemoryContainer())
}
