#if DEBUG
import Config
import Foundation
import Router

/// 验收 §0.3。只供本地待办和授权提示计数使用，不能改变网络、凭据、版本检查或资金相关的时钟。
@MainActor
enum DebugClientClock {
    private static let key = "-CLIENT_CLOCK_OFFSET_SEC"

    static func make(
        environment: EnvironmentStore,
        arguments: [String] = ProcessInfo.processInfo.arguments,
        now: @escaping () -> Int64 = PendingActionStore.wallClockMillis
    ) -> () -> Int64 {
        guard let offset = milliseconds(arguments), offset != 0 else { return now }
        return { [weak environment] in
            let base = now()
            // 切换环境后仍在使用同一个 Router，每次取时都要复核。
            guard let environment, environment.gate == .settled, !environment.switching,
                  environment.debugCapabilities.isAvailable(.clockOffset),
                  [.local, .test, .staging].contains(environment.current) else { return base }
            let (adjusted, overflow) = base.addingReportingOverflow(offset)
            return overflow || adjusted < 0 ? base : adjusted
        }
    }

    private static func milliseconds(_ arguments: [String]) -> Int64? {
        guard let index = arguments.firstIndex(of: key), index == arguments.lastIndex(of: key),
              arguments.indices.contains(index + 1), let seconds = Int64(arguments[index + 1]) else { return nil }
        let (offset, overflow) = seconds.multipliedReportingOverflow(by: 1000)
        return overflow ? nil : offset
    }
}
#endif
