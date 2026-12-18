import SwiftUI
import SwiftData
import WoofitCore

/// 홈에서는 오늘의 날짜를, 상세에서는 반복 일정을 보여준다.
struct RoutineOverview: View {
    let routine: Routine
    let isToday: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label {
                    if isToday {
                        Text("오늘 · \(Date.now.formatted(.dateTime.month().day().weekday(.wide)))")
                    } else {
                        Text(routine.isScheduled ? Weekday.label(mask: routine.weekdayMask) : "요일 미지정")
                    }
                } icon: {
                    Image(systemName: "calendar")
                }
                Spacer()
                if isToday {
                    Image(systemName: "chevron.right").accessibilityHidden(true)
                }
            }
            .font(.subheadline.weight(.semibold))

            Text(routine.resolvedTitle)
                .font(Typography.screenTitle)
                .multilineTextAlignment(.leading)
                .padding(.trailing, 36)

            Text(routine.compositionLabel)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.9))
        }
        .foregroundStyle(.white)
        .padding(22)
        .background(alignment: .trailing) {
            Image(systemName: "dumbbell.fill")
                .resizable()
                .scaledToFit()
                .frame(width: 150)
                .rotationEffect(.degrees(-42))
                .offset(x: 28, y: 14)
                .foregroundStyle(.white.opacity(0.14))
                .accessibilityHidden(true)
        }
        .background(ColorRole.routineBackdrop)
        .clipShape(.rect(cornerRadius: 24, style: .continuous))
    }
}

struct RoutineStartBar: View {
    let routine: Routine
    @Environment(\.modelContext) private var modelContext
    @Environment(\.watchSyncService) private var syncService
    @Environment(SessionCoordinator.self) private var coordinator

    var body: some View {
        Button {
            coordinator.start(from: routine, in: modelContext, syncService: syncService)
        } label: {
            Label("운동 시작", systemImage: "play.fill")
                .font(Typography.itemName)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(routine.sortedExercises.isEmpty)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
