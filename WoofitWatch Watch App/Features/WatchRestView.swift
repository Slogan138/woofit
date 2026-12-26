import SwiftUI

/// 휴식 스톱워치 표시(F-5, W4). `RestTimerView`(폰) 와 같은 원리지만 워치 화면
/// 크기에 맞춘 별도 뷰다 — 공유 추상화를 만들 만큼 복잡하지 않다.
struct WatchRestView: View {
    let startedAt: Date
    @ScaledMetric(relativeTo: .largeTitle) private var metricSize = Typography.heroMetricSize

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            let seconds = max(0, context.date.timeIntervalSince(startedAt))
            let elapsed = Duration.seconds(seconds.rounded(.down))
            HStack(spacing: 5) {
                Image(systemName: "stopwatch")
                    .font(Typography.value)
                    .accessibilityHidden(true)
                Text(elapsed, format: .time(pattern: .minuteSecond(padMinuteToLength: 2)))
                    .font(Typography.heroMetric(metricSize))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityLabel("휴식 시간")
                    .accessibilityValue(elapsed.formatted(.units(allowed: [.minutes, .seconds])))
            }
            .monospacedDigit()
            .foregroundStyle(ColorRole.rest)
        }
    }
}

#Preview {
    WatchRestView(startedAt: Date().addingTimeInterval(-95))
}
