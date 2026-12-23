#if os(macOS)
import Foundation
import Testing

@Test("워치 Debug·Release 모두 운동 백그라운드 모드를 Info.plist 배열로 제공한다")
func watchWorkoutBackgroundMode() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    func plist(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(name))
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    let project = try plist("Woofit.xcodeproj/project.pbxproj")
    let objects = try #require(project["objects"] as? [String: [String: Any]])
    var configurations = Set<String>()
    for object in objects.values {
        guard let settings = object["buildSettings"] as? [String: Any],
              settings["PRODUCT_BUNDLE_IDENTIFIER"] as? String == "io.jwp.woofit.watchkitapp" else { continue }
        configurations.insert(try #require(object["name"] as? String))
        // 임의의 INFOPLIST_KEY 설정은 최종 워치 번들에서 누락될 수 있다(F-17).
        let path = try #require(settings["INFOPLIST_FILE"] as? String)
        let modes = try #require(try plist(path)["WKBackgroundModes"] as? [String])
        #expect(modes.contains("workout-processing"))
    }
    #expect(configurations == ["Debug", "Release"])
}
#endif
