#if DEBUG && !STAGING && targetEnvironment(simulator)
import Foundation

/// 只允许在专用模拟器测试入口为已有本机 URL 增加一致性测试参数。不能改主机、端口或路径。
struct DebugConformanceSelection {
    let cases: Set<String>
    let overlay: Bool
    private(set) var photo: Photo?

    enum Photo: String {
        case granted, partial, failed, denied, cancelled, closing
    }

    static let current = DebugConformanceSelection(arguments: ProcessInfo.processInfo.arguments)

    init(arguments: [String]) {
        func value(_ key: String) -> String? {
            guard let index = arguments.firstIndex(of: key), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        guard value("-CouliConformanceProbe") == "local", arguments.contains("-CouliBridgeConformance"),
              let selection = value("-CouliConformanceCases"), !selection.isEmpty,
              selection.utf8.count <= 2048,
              selection.range(of: "^[A-Za-z0-9._/,]+$", options: .regularExpression) != nil
        else {
            cases = []
            overlay = false
            return
        }
        cases = Set(selection.split(separator: ",").map(String.init))
        let host = value("-CouliConformanceHost")
        overlay = host == "overlay"
        // 独立的相册交互批次必须逐项显式开启，不从系统偏好、重复参数、批量选择或默认宿主推断。
        guard Self.uniquePhotoOptions(arguments), host == "standalone" || overlay,
              selection == "media.saveImage/normal", value("-CouliBridgeConformance") == "logged_in",
              let name = value("-CouliConformancePhoto") else { return }
        photo = Photo(rawValue: name)
    }

    private static func uniquePhotoOptions(_ arguments: [String]) -> Bool {
        let keys = [
            "-CouliBridgeConformance", "-CouliConformanceProbe", "-CouliConformanceHost",
            "-CouliConformanceOffline", "-CouliConformanceCases", "-CouliConformanceInteractive",
            "-CouliConformancePhoto", "-CouliFakeLoginServer",
        ]
        return keys.allSatisfy { key in arguments.filter { $0 == key }.count == 1 }
    }

    func target(_ base: URL) -> URL {
        guard !cases.isEmpty, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base }
        parts.queryItems = [
            URLQueryItem(name: "cases", value: cases.sorted().joined(separator: ",")),
            URLQueryItem(name: "host", value: overlay ? "overlay" : "standalone"),
        ]
        if let photo, base.absoluteString == DebugBridgeConformance.pageURL?.absoluteString {
            parts.queryItems?.append(URLQueryItem(name: "interaction", value: "ios"))
            parts.queryItems?.append(URLQueryItem(name: "photo", value: photo.rawValue))
        }
        return parts.url ?? base
    }

    func named(_ name: String) -> Bool {
        cases.contains(name)
    }
}
#endif
