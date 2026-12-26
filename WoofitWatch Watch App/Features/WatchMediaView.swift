import SwiftUI
import WatchKit
import WoofitCore

/// W7 · 시스템 미디어 화면. 재생 소스와 조작은 NowPlayingView가 관리한다(F-20).
struct WatchMediaView: View {
    var body: some View {
        GeometryReader { geometry in
            let viewport = geometry.size
            let size = WatchMediaLayout.playerSize(
                in: viewport,
                version: ProcessInfo.processInfo.operatingSystemVersion
            )
            // 시스템 플레이어가 그리는 영역만 확대해 우측·하단이 페이지 밖으로 넘치지 않게 한다(F-20).
            NowPlayingView()
                .frame(width: size.width, height: size.height)
                .scaleEffect(
                    x: size.width > 0 ? viewport.width / size.width : 1,
                    y: size.height > 0 ? viewport.height / size.height : 1,
                    anchor: .topLeading
                )
        }
        // 바깥에서 clipped를 적용하면 확장된 미디어가 중앙 안전 영역에서 잘린다(F-20).
        .ignoresSafeArea()
    }
}

#Preview("운동 세션의 미디어 페이지") {
    @Previewable @State var selectedPage = 1

    TabView(selection: $selectedPage) {
        NavigationStack { Text("운동") }
            .tag(0)
        NavigationStack {
            WatchMediaView()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("운동 중단", systemImage: "xmark") {}
                            .labelStyle(.iconOnly)
                    }
                }
        }
        .tag(1)
    }
    .tabViewStyle(.page(indexDisplayMode: .never))
    .ignoresSafeArea()
}
