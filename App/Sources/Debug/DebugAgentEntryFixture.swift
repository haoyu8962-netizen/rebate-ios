#if DEBUG
import Foundation

/// 仅修改本机假服务给出的两个运营开关。显示、鉴权和实际点击都经过现有入口。
enum DebugAgentEntryFixture: String, CaseIterable {
    case enabled
    case hidden
    case offline
    case disabled

    static func apply(to config: inout [String: Any], features: inout [String: Any],
                      selection: String? = ProcessInfo.processInfo.environment["COULI_TEST_AGENT_ENTRY"]) {
        guard let selection, let mode = Self(rawValue: selection) else { return }
        var flags = features["flags"] as? [String: Any] ?? [:]
        var service = config["agent"] as? [String: Any] ?? [:]
        flags["agent.entry.visible"] = mode == .enabled || mode == .offline
        service["enabled"] = mode == .enabled || mode == .hidden
        features["flags"] = flags
        config["agent"] = service
    }
}
#endif
