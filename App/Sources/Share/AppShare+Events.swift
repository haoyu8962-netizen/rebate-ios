import Generated
import Trade

extension AppShare {
    /// RA-06。系统面板只反馈已交接、取消或失败，不能据此判断好友是否收到。
    static func event(_ action: ShareInteraction) -> TrackEvent {
        switch action {
        case let .generated(success):
            return TrackerEvents.shareGenerate(page: route, result: success ? "success" : "failed")
        case let .copied(type):
            let kind: TrackerEvents.ShareCopy.KindValue = switch type {
            case .fullText: .fullText
            case .tpwdOnly: .tpwdOnly
            case .linkOnly: .linkOnly
            }
            return TrackerEvents.shareCopy(page: route, kind: kind)
        case let .handoff(status):
            let result: TrackerEvents.ShareHandoff.ResultValue = switch status {
            case .completed: .handedOff
            case .failed: .failed
            case .cancelled: .cancelled
            }
            return TrackerEvents.shareHandoff(page: route, handoffChannel: .system, result: result)
        case let .cancelled(stage):
            return TrackerEvents.shareCancel(page: route, stage: stage.rawValue)
        }
    }
}
