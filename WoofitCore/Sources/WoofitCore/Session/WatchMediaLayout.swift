import Foundation

/// 시스템 미디어 화면의 표시 영역 보정(F-20, 계획 26).
public enum WatchMediaLayout {
    /// 49mm에서 NowPlayingView가 우측·하단 6pt를 비우는 버전에만 적용한다.
    public static func playerSize(in viewport: CGSize, version: OperatingSystemVersion) -> CGSize {
        guard version.majorVersion == 27,
              (2...3).contains(version.minorVersion),
              viewport == CGSize(width: 211, height: 257) else { return viewport }
        return CGSize(width: 205, height: 251)
    }
}
