#if canImport(WatchConnectivity)
import Foundation
import SwiftData
import WatchConnectivity
import os

/// `WCSession` 래퍼(F-8). 전송·수신만 담당하고, 반영은 순수 함수인 `SyncMerger` 에 맡긴다.
///
/// 전송 방식은 방향별로 나뉜다(PRD §8).
/// - 루틴 + 진행 중 세션(폰 → 워치): `updateApplicationContext` — 덮어쓰기, 최신 것만 도착하면 충분
/// - 세트 결과 + 종료 스냅샷(워치 → 폰): `transferUserInfo` — 큐잉 보장 전달
///
/// `sendMessage` 는 쓰지 않는다. 상대가 그 순간 도달 가능해야만 동작해 헬스장에서 유실된다.
@MainActor
@Observable
public final class WatchSyncService: NSObject {
    // 상수 문자열이라 격리와 무관하지만, 델리게이트 콜백(nonisolated)에서 그대로 읽어야 해서 명시한다.
    private nonisolated static let routinesKey = "routines"
    private nonisolated static let inProgressSessionKey = "inProgressSession"
    private nonisolated static let thresholdsKey = "nudgeThresholds"
    /// 보낼 때마다 달라지는 값. `updateContext` 참고.
    private nonisolated static let sentAtKey = "sentAt"
    /// 워치 → 폰. "루틴이 하나도 없다, 다시 보내달라"(F-8).
    private nonisolated static let routineRequestKey = "routineRequest"
    private nonisolated static let setResultKey = "setResult"
    private nonisolated static let sessionSnapshotKey = "sessionSnapshot"
    private nonisolated static let logger = Logger(subsystem: "io.jwp.woofit", category: "WatchSync")

    private let container: ModelContainer
    private let session: WCSession

    /// 가장 최근에 받은 루틴 목록. 세션을 시작할 때 직전 기록을 꺼내 쓰는 데 쓴다(F-9).
    public private(set) var latestRoutines: [RoutinePayload] = []

    /// 가장 최근 전송 시도에서 발생한 오류. 화면 호출부는 대부분 `try?` 로 실패를 버리므로
    /// (헬스장에서 전송을 기다리게 할 수 없다, F-3) 실기기 진단은 이 값과 로그에 의존한다(리뷰 지적 ②).
    public private(set) var lastSendError: Error?

    /// 가장 최근에 받아 저장소에 반영한 세션. 끝난 세션의 최종 상태도 담는다.
    ///
    /// 화면은 이 값을 `onChange(of:)` 로 지켜보다가 그 세션을 열고, 끝난 상태면 닫는다(F-8).
    /// **저장이 끝난 뒤에 대입한다** — 화면이 곧바로 저장소를 다시 읽기 때문이다.
    ///
    /// **두 수신 경로 모두에서 갱신해야 한다.** 컨텍스트에서만 갱신하면, 워치가 보장
    /// 채널로 보낸 종료 스냅샷이 도착해도 열려 있는 화면이 그대로 남는다 — 폰 앱이
    /// 꺼진 채 워치로 운동을 마치면 다음에 폰을 열었을 때 첫 세트 화면이 떠 있었다.
    public private(set) var latestInProgressSession: SessionSnapshotPayload?

    /// 마지막으로 반영한 컨텍스트. 같은 것을 다시 병합하지 않기 위해 들고 있는다 —
    /// `receivedApplicationContext` 는 계속 남아 있고 앱이 앞으로 나올 때마다 읽기 때문이다.
    private var mergedRoutinesData: Data?
    private var mergedInProgressData: Data?
    private var mergedThresholdsData: Data?

    /// `.notActivated` 면 아직 `activate()` 가 끝나지 않은 것이다 — "워치 없음"과 구분해야 한다(리뷰 지적 ③).
    public var activationState: WCSessionActivationState { session.activationState }

    #if os(iOS)
    /// 워치가 페어링돼 있는지. false 면 애초에 동기화 대상이 없다는 뜻으로, 전송 실패와는 다른 원인이다.
    public var isPaired: Bool { session.isPaired }
    /// 짝지어진 워치에 Woofit 워치 앱이 설치돼 있는지.
    public var isWatchAppInstalled: Bool { session.isWatchAppInstalled }
    #endif

    #if os(watchOS)
    /// 짝지어진 폰에 Woofit 이 설치돼 있는지.
    public var isCompanionAppInstalled: Bool { session.isCompanionAppInstalled }
    #endif

    /// 앱 밖의 표시(잠금화면·알림). 생성 시 한 번만 주입되므로 콜백처럼 나중에
    /// 덮어쓰일 여지가 없다(F-16, F-18).
    private let presences: [any SessionPresence]

    public init(
        container: ModelContainer,
        session: WCSession = .default,
        presences: [any SessionPresence] = []
    ) {
        self.container = container
        self.session = session
        self.presences = presences
        super.init()
        session.delegate = self
    }

    /// 세션이 도착할 때마다 워치 저장소를 정리한다(F-8 보관 범위).
    ///
    /// **정리를 세션 종료에만 두면 저장소가 계속 커진다** — 폰에서 동기화로 넘어온
    /// 세션은 워치에서 끝나는 일이 없어 쌓이기만 한다. 저장소가 커지면 직전 기록 조회가
    /// 느려지고, 앱이 앞으로 나올 때 10초 워치독에 걸려 강제 종료된다(0x8BADF00D).
    ///
    /// 늘어나는 자리에서 함께 줄이므로 평소에는 지울 것이 없어 비용이 없다.
    private func pruneWatchStore() {
        #if os(watchOS)
        try? WatchRetention.prune(in: container.mainContext)
        #endif
    }

    /// 워치에서 온 변경을 앱 밖의 표시에 반영한다. **화면이 아니라 여기서 부른다** —
    /// 폰이 주머니에 있으면 `onChange` 가 돌지 않는다(계획 22).
    private func refreshPresence(sessionID: UUID?) {
        guard !presences.isEmpty else { return }
        let context = container.mainContext
        let session: WorkoutSession?
        if let sessionID {
            var descriptor = FetchDescriptor<WorkoutSession>(predicate: #Predicate { $0.id == sessionID })
            descriptor.fetchLimit = 1
            session = try? context.fetch(descriptor).first
        } else {
            session = nil
        }
        for presence in presences {
            Task { await presence.sessionDidChange(to: session, focusedSet: nil) }
        }
    }

    /// 활성화 전에는 큐잉 전송을 부를 수 없다. **`WCSession` 이 Objective-C 예외를 던지고,
    /// Swift 에서 잡을 수 없어 앱이 그대로 죽는다** — `track` 은 Swift 오류만 잡는다.
    ///
    /// `activate()` 가 비동기라 앱이 뜨자마자 부르는 경로(루틴 요청)는 실제로 이 창에 걸린다.
    private var canTransfer: Bool { session.activationState == .activated }

    /// 활성화 전에 들어온 루틴 요청. 활성화가 끝나면 보낸다 — 버리면 워치에 루틴이
    /// 없는 채로 남고, 다음에 앱을 열 때까지 복구되지 않는다(F-8).
    private var pendingRoutineRequest = false

    public func activate() {
        guard WCSession.isSupported() else { return }
        session.activate()
    }

    // MARK: - 폰 → 워치

    /// 루틴 전체를 워치로 내려보낸다. 항상 최신 상태로 덮어쓴다.
    public func sendRoutines(_ payloads: [RoutinePayload]) throws {
        try track {
            latestRoutines = payloads
            try updateContext { $0[Self.routinesKey] = try JSONEncoder().encode(payloads) }
        }
    }

    /// 컨텍스트를 고쳐 보내는 유일한 통로.
    ///
    /// **내용이 이전과 같으면 상대 기기에 전달되지 않는다.** 그래서 매번 달라지는 값을
    /// 하나 심는다 — 워치 앱을 재설치하면 저장소가 비는데, 그때 폰이 보내는 루틴 payload 는
    /// 직전과 똑같아서 전달되지 않고 **루틴 없음이 계속 유지됐다.**
    ///
    /// 이 값은 별도 키라 루틴·세션 payload 자체는 그대로다. 받는 쪽은 payload 가 같으면
    /// 병합을 건너뛰므로(아래 `handleApplicationContext`) 헛일도 하지 않는다.
    private func updateContext(_ mutate: (inout [String: Any]) throws -> Void) throws {
        var context = session.applicationContext
        try mutate(&context)
        context[Self.sentAtKey] = Date().timeIntervalSince1970
        try session.updateApplicationContext(context)
    }

    /// 로컬 저장소의 루틴 전체와 직전 기록을 모아 payload 를 만들고 그대로 내려보낸다.
    /// 화면은 언제 다시 보낼지만 정하면 되고, payload 를 어떻게 만드는지는 몰라도 된다.
    public func pushRoutines(in context: ModelContext) throws {
        try track {
            let routines = try context.fetch(FetchDescriptor<Routine>())
            let payloads = try routines.map { routine in
                RoutinePayload.make(from: routine, lastRecords: try LastRecordLookup.fetchAll(for: routine, in: context))
            }
            try sendRoutines(payloads)
        }
    }

    /// 세션 안내 임계값을 워치로 내려보낸다(F-3). 설정 화면은 폰에만 있으므로
    /// 워치는 이 경로로만 값을 받는다 — 받지 못하면 기본값(20·45분)을 쓴다.
    public func sendNudgeThresholds(_ thresholds: NudgeThresholds) throws {
        try track {
            try updateContext { $0[Self.thresholdsKey] = try JSONEncoder().encode(thresholds) }
        }
    }

    /// 진행 상태를 상대 기기로 보낸다. **양방향이다** — 폰에서 시작해도 워치에서 시작해도
    /// 같은 경로를 쓴다. `updateApplicationContext` 는 각 기기가 자기 것을 따로 갖는다.
    /// `nil` 이면 이어받을 세션이 없다는 뜻이다(세션을 지웠을 때).
    public func sendInProgressSession(_ payload: SessionSnapshotPayload?) throws {
        try track {
            try updateContext { context in
                if let payload {
                    context[Self.inProgressSessionKey] = try JSONEncoder().encode(payload)
                } else {
                    context.removeValue(forKey: Self.inProgressSessionKey)
                }
            }
        }
    }

    #if os(iOS)
    /// 활성화 전이나 워치 재설치 중 놓친 전송은 저장소의 최신 진행 위치로 복구한다(F-8).
    public func resendCurrentSession() {
        guard canTransfer, session.isWatchAppInstalled else { return }
        do {
            if let current = try SessionRestore.fetchInProgress(in: container.mainContext) {
                try sendInProgressSession(.make(for: current))
            }
        } catch {
            Self.logger.error("진행 세션 재전송 실패: \(String(describing: error), privacy: .public)")
        }
    }
    #endif

    // MARK: - 워치 → 폰

    /// 세트 하나를 기록하자마자 큐에 넣는다. 기록 자체는 로컬에 이미 끝나 있으므로
    /// 이 호출이 세트 기록 흐름을 기다리게 만들지 않는다(F-3 100ms 수용 기준).
    public func sendSetResult(_ payload: SetResultPayload) throws {
        guard canTransfer else { return }
        try track {
            let data = try JSONEncoder().encode(payload)
            session.transferUserInfo([Self.setResultKey: data])
        }
    }

    /// 루틴이 하나도 없을 때 폰에 다시 보내달라고 알린다(F-8).
    ///
    /// **`transferUserInfo` 를 쓰는 이유** — 이 요청은 폰 앱이 꺼져 있어도 도착해야 한다.
    /// 큐잉 전달이라 폰을 백그라운드에서 깨운다. 앱이 켜지길 기다리면 헬스장에서
    /// 루틴 없는 화면을 보고 있어야 한다.
    public func requestRoutines() {
        guard canTransfer else {
            // 앱이 뜨는 중이라 아직 활성화 전이다. 활성화가 끝나면 보낸다.
            pendingRoutineRequest = true
            Self.logger.notice("활성화 전이라 루틴 요청을 미룬다")
            return
        }
        track {
            // 돌려받는 전송 객체는 취소용이다. 큐에 넣는 것이 목적이라 쓰지 않는다.
            // 버리지 않으면 `track` 의 반환값이 되어 호출부에서 미사용 경고가 난다.
            _ = session.transferUserInfo([Self.routineRequestKey: true])
            // 보냈다는 기록이 없으면, 루틴이 안 올 때 "요청이 안 나간 것"과 "폰이 못
            // 받은 것"을 가릴 수 없다.
            Self.logger.info("루틴을 요청했다")
        }
    }

    /// 세션 종료 스냅샷. 세트별 전송이 하나라도 새면 이것으로 복구된다.
    public func sendSessionSnapshot(_ payload: SessionSnapshotPayload) throws {
        guard canTransfer else { return }
        try track {
            let data = try JSONEncoder().encode(payload)
            session.transferUserInfo([Self.sessionSnapshotKey: data])
        }
    }

    /// 전송 성공·실패를 `lastSendError` 에 남기고, 실패는 로그로도 남긴다(리뷰 지적 ②).
    /// 호출부의 `try?` 가 오류를 버려도 여기서는 사라지지 않는다.
    private func track<T>(_ operation: () throws -> T) rethrows -> T {
        do {
            let value = try operation()
            lastSendError = nil
            return value
        } catch {
            lastSendError = error
            Self.logger.error("동기화 전송 실패: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    // MARK: - 수신 처리

    private func handleUserInfo(setResultData: Data?, snapshotData: Data?, wantsRoutines: Bool = false) {
        #if os(iOS)
        // 워치가 루틴을 잃었다(재설치 등). 지금 바로 다시 내려보낸다.
        if wantsRoutines {
            Self.logger.info("워치가 루틴을 요청했다")
            try? pushRoutines(in: container.mainContext)
            resendCurrentSession()
        }
        #endif
        // **화면과 같은 컨텍스트에 반영한다.** 별도 컨텍스트에 저장하면 열려 있는
        // 세션 화면이 이미 들고 있는 객체가 즉시 갱신되지 않아, 상대가 기록한 세트가
        // 화면에 안 나타난다(F-8). 이 타입은 `@MainActor` 라 `mainContext` 를 써도 안전하다.
        let context = container.mainContext
        do {
            if let setResultData {
                let payload = try JSONDecoder().decode(SetResultPayload.self, from: setResultData)
                if try SyncMerger.merge(payload, into: context) != nil {
                    try context.save()
                    refreshPresence(sessionID: payload.sessionID)
                }
            }
            if let snapshotData {
                let payload = try JSONDecoder().decode(SessionSnapshotPayload.self, from: snapshotData)
                guard try SyncMerger.merge(payload, into: context) else { return }
                try context.save()
                refreshPresence(sessionID: payload.sessionID)
                // 열려 있는 화면이 이 변화를 알아야 닫힌다. 컨텍스트 경로에만 두면
                // 그쪽은 최선 노력 전달이라 언제 올지 모른다.
                latestInProgressSession = payload
            }
            pruneWatchStore()
        } catch {
            assertionFailure("동기화 수신 실패: \(error)")
        }
    }

    /// `activate()` 는 비동기라, 그 전에 호출된 `pushRoutines` 는 실기기에서 조용히 실패해 있을 수 있다.
    /// 활성화가 끝난 시점에 최신 루틴을 다시 내려보내 재시도한다(리뷰 지적 ①).
    /// 루틴은 폰 → 워치 방향뿐이라 워치 쪽에서는 재전송할 것이 없다.
    private func handleActivationDidComplete(activationState: WCSessionActivationState, error: Error?) {
        if let error {
            lastSendError = error
            Self.logger.error("WCSession 활성화 실패: \(String(describing: error), privacy: .public)")
        }
        guard activationState == .activated else {
            Self.logger.notice("WCSession 활성화 미완료 (state=\(activationState.rawValue, privacy: .public))")
            return
        }
        Self.logger.info("WCSession 활성화 완료")
        if pendingRoutineRequest {
            pendingRoutineRequest = false
            requestRoutines()
        }
        // 앱이 꺼져 있는 동안 도착한 컨텍스트는 delegate 로 오지 않는다. 활성화 직후
        // 한 번 읽어줘야 한다 — 이것이 없어서 세션 이어받기가 실기기에서 동작하지
        // 않았다(F-8). 폰에서 세션을 시작할 때 워치 앱은 대개 꺼져 있다.
        consumeReceivedContext()
        #if os(iOS)
        try? pushRoutines(in: container.mainContext)
        try? sendNudgeThresholds(.stored())
        resendCurrentSession()
        #endif
    }

    /// 이미 도착해 있는 `receivedApplicationContext` 를 delegate 와 똑같이 처리한다.
    ///
    /// 활성화 직후와 앱이 앞으로 나올 때 부른다. **여러 번 불러도 안전하다** —
    /// 루틴은 전체 교체이고 세션 병합은 같은 `sessionID` 를 갱신할 뿐이다.
    public func consumeReceivedContext() {
        #if os(iOS)
        // 워치 앱을 지워도 아이폰의 과거 수신 컨텍스트는 남을 수 있다(F-12).
        guard session.isWatchAppInstalled else { return }
        #endif
        let context = session.receivedApplicationContext
        guard !context.isEmpty else { return }
        handleApplicationContext(
            routinesData: context[Self.routinesKey] as? Data,
            inProgressData: context[Self.inProgressSessionKey] as? Data,
            thresholdsData: context[Self.thresholdsKey] as? Data
        )
    }

    /// **두 키를 독립적으로 처리한다.** 워치가 보내는 컨텍스트에는 루틴이 없고, 폰이 보내는
    /// 컨텍스트에는 둘 다 들어 있다. 하나가 비었다고 먼저 빠져나오면 나머지를 놓친다.
    private func handleApplicationContext(routinesData: Data?, inProgressData: Data?, thresholdsData: Data?) {
        // 이미 반영한 것과 같으면 아무것도 하지 않는다. 루틴 병합은 전체 삭제 후 재생성이라
        // 손목을 올릴 때마다 치르기에는 비싸다.
        guard routinesData != mergedRoutinesData
            || inProgressData != mergedInProgressData
            || thresholdsData != mergedThresholdsData else { return }
        mergedRoutinesData = routinesData
        mergedInProgressData = inProgressData
        mergedThresholdsData = thresholdsData

        // 화면이 `@AppStorage` 로 읽는 자리에 그대로 얹는다. 별도 상태를 두면 폰과 워치의
        // 읽는 경로가 갈라진다(F-3).
        if let thresholdsData,
           let thresholds = try? JSONDecoder().decode(NudgeThresholds.self, from: thresholdsData) {
            thresholds.save()
        }

        // **화면과 같은 컨텍스트에 반영한다.** 별도 컨텍스트에 저장하면 열려 있는
        // 세션 화면이 이미 들고 있는 객체가 즉시 갱신되지 않아, 상대가 기록한 세트가
        // 화면에 안 나타난다(F-8). 이 타입은 `@MainActor` 라 `mainContext` 를 써도 안전하다.
        let context = container.mainContext
        var changed = false
        var arrived: SessionSnapshotPayload?

        if let routinesData,
           let payloads = try? JSONDecoder().decode([RoutinePayload].self, from: routinesData) {
            latestRoutines = payloads
            do {
                try SyncMerger.replaceRoutines(with: payloads, in: context)
                changed = true
            } catch {
                assertionFailure("루틴 동기화 수신 실패: \(error)")
            }
        }

        // 상대 기기에서 시작한 세션을 그대로 반영한다(F-8 이어받기).
        if let inProgressData,
           let payload = try? JSONDecoder().decode(SessionSnapshotPayload.self, from: inProgressData) {
            do {
                if try SyncMerger.mergeInProgress(payload, into: context) {
                    changed = true
                    arrived = payload
                }
            } catch {
                assertionFailure("세션 동기화 수신 실패: \(error)")
            }
        }

        guard changed else { return }
        do {
            try context.save()
        } catch {
            assertionFailure("동기화 저장 실패: \(error)")
            return
        }
        if let arrived {
            latestInProgressSession = arrived
            refreshPresence(sessionID: arrived.sessionID)
            pruneWatchStore()
        }
    }
}

extension WatchSyncService: WCSessionDelegate {
    public nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor in
            self.handleActivationDidComplete(activationState: activationState, error: error)
        }
    }

    #if os(iOS)
    public nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.resendCurrentSession() }
    }

    public nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            if self.session.isReachable { self.resendCurrentSession() }
        }
    }

    public nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    public nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
    #endif

    // `[String: Any]` 는 Sendable 이 아니라 MainActor 클로저로 그대로 넘길 수 없다.
    // Data 만 미리 꺼내 넘긴다 — Data 는 Sendable 이다.
    public nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        let setResultData = userInfo[Self.setResultKey] as? Data
        let snapshotData = userInfo[Self.sessionSnapshotKey] as? Data
        let wantsRoutines = userInfo[Self.routineRequestKey] as? Bool ?? false
        Task { @MainActor in
            self.handleUserInfo(
                setResultData: setResultData,
                snapshotData: snapshotData,
                wantsRoutines: wantsRoutines
            )
        }
    }

    public nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let routinesData = applicationContext[Self.routinesKey] as? Data
        let inProgressData = applicationContext[Self.inProgressSessionKey] as? Data
        let thresholdsData = applicationContext[Self.thresholdsKey] as? Data
        Task { @MainActor in
            self.handleApplicationContext(
                routinesData: routinesData,
                inProgressData: inProgressData,
                thresholdsData: thresholdsData
            )
        }
    }
}
#endif
