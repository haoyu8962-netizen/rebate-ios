#if DEBUG && !STAGING && targetEnvironment(simulator)
import Foundation

/// 只允许在专用模拟器测试入口为已有本机 URL 增加一致性测试参数。不能改主机、端口或路径。
struct DebugConformanceSelection {
    let cases: Set<String>
    let overlay: Bool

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
        overlay = value("-CouliConformanceHost") == "overlay"
    }

    func target(_ base: URL) -> URL {
        guard !cases.isEmpty, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base }
        parts.queryItems = [
            URLQueryItem(name: "cases", value: cases.sorted().joined(separator: ",")),
            URLQueryItem(name: "host", value: overlay ? "overlay" : "standalone"),
        ]
        return parts.url ?? base
    }

    func named(_ name: String) -> Bool {
        cases.contains(name)
    }
}
#endif
