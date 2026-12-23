import SwiftUI
import SwiftData
import WoofitCore

@main
struct WoofitApp: App {

    /// 로컬 전용 저장소. CloudKit 전환은 여기에 컨테이너 식별자를 넘기면 된다(PRD D5).
    private let container: ModelContainer
    private let syncService: WatchSyncService
    /// 잠금화면·다이내믹 아일랜드 현황(F-16). 수신 경로와 화면 양쪽에서 쓰므로 앱이 하나만 만든다.
    private let liveActivity: LiveActivityController
    /// 세션 미종료 알림(F-18). 잠금화면과 같은 신호를 쓴다.
    private let sessionNotifications: SessionNotificationScheduler

    /// 앱이 앞으로 나올 때마다 이미 도착해 있는 컨텍스트를 읽는다. 백그라운드에 있는
    /// 동안 온 것은 delegate 로 오지 않는다(F-8).
    @Environment(\.scenePhase) private var scenePhase


    init() {
        do {
            container = try WoofitModelContainer.makeContainer()
        } catch {
            // 저장소를 못 열면 앱이 할 수 있는 일이 없다. 조용히 넘기지 않고 즉시 드러낸다.
            fatalError("SwiftData 저장소를 열지 못했습니다: \(error)")
        }
        liveActivity = LiveActivityController()
        sessionNotifications = SessionNotificationScheduler(container: container)
        syncService = WatchSyncService(
            container: container,
            presences: [liveActivity, sessionNotifications]
        )
        sessionNotifications.syncService = syncService
        sessionNotifications.register()
        syncService.activate()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(container)
        .environment(\.liveActivity, liveActivity)
        .environment(\.sessionNotifications, sessionNotifications)
        .environment(\.watchSyncService, syncService)
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            syncService.consumeReceivedContext()
            syncService.resendCurrentSession()
        }
    }
}
