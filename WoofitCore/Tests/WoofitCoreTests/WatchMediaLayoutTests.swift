import Foundation
import Testing
@testable import WoofitCore

@Test("49mm 미디어의 원본 크기를 27.2와 27.3에서 동일하게 보정한다", arguments: [2, 3])
func watchMediaFitsUltra(minor: Int) {
    let version = OperatingSystemVersion(majorVersion: 27, minorVersion: minor, patchVersion: 0)
    let viewport = CGSize(width: 211, height: 257)
    #expect(WatchMediaLayout.playerSize(in: viewport, version: version) == CGSize(width: 205, height: 251))
}

@Test("다른 화면과 확인하지 않은 OS에는 미디어 보정을 적용하지 않는다")
func watchMediaKeepsNativeSize() {
    let version = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 1)
    let small = CGSize(width: 187, height: 223)
    #expect(WatchMediaLayout.playerSize(in: small, version: version) == small)
    let ultra = CGSize(width: 211, height: 257)
    let next = OperatingSystemVersion(majorVersion: 27, minorVersion: 4, patchVersion: 0)
    #expect(WatchMediaLayout.playerSize(in: ultra, version: next) == ultra)
}
