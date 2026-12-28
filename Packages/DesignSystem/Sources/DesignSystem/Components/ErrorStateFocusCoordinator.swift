/// ErrorState 的播报与移焦顺序（纯逻辑，单测覆盖）：
/// 1. 出现（或换成新的错误内容）：播报一次「标题，说明」；读屏没开时同时移焦（无需等待）。
/// 2. 读屏开着：等本条播报的「播报结束」通知再移焦到【重试】（不认别的播报的结束通知）；
///    通知丢失时兜底时长到了也移焦。移焦只做一次，之后的通知 / 兜底都不再动焦点。
/// 3. 同一内容重绘不重复播报、不重复移焦。
struct ErrorStateFocusCoordinator: Equatable {
    enum Effect: Equatable {
        case announce(String)
        case focusRetry
    }

    enum Phase: Equatable {
        case idle
        case waitingForAnnouncement(String)
        case focused(String)
        case interrupted(String)
    }

    /// 兜底：播报结束通知迟迟不来时（被系统丢弃等），过这么久也把焦点移到【重试】。
    static let fallbackDelayNanos: UInt64 = 8_000_000_000

    private(set) var phase: Phase = .idle

    static func announcement(title: String, message: String?) -> String {
        [title, message].compactMap(\.self).joined(separator: PriceTerms.spokenPause)
    }

    var isWaitingForAnnouncement: Bool {
        if case .waitingForAnnouncement = phase {
            return true
        }
        return false
    }

    /// 用户切到输入框或半屏后，已播出的错误不再抢回焦点。遮挡期间新到的错误仍待首次可见时播报。
    mutating func cover() {
        if case let .waitingForAnnouncement(current) = phase {
            phase = .interrupted(current)
        }
    }

    mutating func appear(announcement: String, voiceOverRunning: Bool) -> [Effect] {
        switch phase {
        case let .waitingForAnnouncement(current) where current == announcement:
            return []
        case let .focused(current) where current == announcement,
             let .interrupted(current) where current == announcement:
            return []
        default:
            break
        }
        if voiceOverRunning {
            phase = .waitingForAnnouncement(announcement)
            return [.announce(announcement)]
        }
        phase = .focused(announcement)
        return [.announce(announcement), .focusRetry]
    }

    mutating func announcementFinished(_ finished: String?, completed: Bool = true) -> [Effect] {
        guard case let .waitingForAnnouncement(current) = phase, finished == current else {
            return []
        }
        guard completed else {
            phase = .interrupted(current)
            return []
        }
        phase = .focused(current)
        return [.focusRetry]
    }

    mutating func fallbackElapsed() -> [Effect] {
        guard case let .waitingForAnnouncement(current) = phase else {
            return []
        }
        phase = .focused(current)
        return [.focusRetry]
    }
}
