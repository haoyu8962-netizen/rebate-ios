import Foundation
import Generated

/// 可信页面一次点击对应一个临时授权控制器。回到前台后只查询一次服务端，不重放购买。
public enum PageAuthorizationResult: Equatable, Sendable {
    case binding(UnionBindingStatus)
    case cancelled
    case failed
}

@MainActor
final class PageAuthorization {
    let platform: String
    private var requested = false
    private var completion: CheckedContinuation<PageAuthorizationResult, Never>?

    init(platform: String, completion: CheckedContinuation<PageAuthorizationResult, Never>) {
        self.platform = platform
        self.completion = completion
    }

    func loaded(_ items: [TradeObject], mayLaunch: Bool, launch: (String) -> Void) {
        guard completion != nil else { return }
        let rows = items.filter { TJSON.string($0["platform"]) == platform }
        guard rows.count == 1, let raw = TJSON.string(rows[0]["status"]),
              let status = UnionBindingStatus(rawValue: raw), status != .unknown else {
            finish(.failed)
            return
        }
        guard !requested, status != .active, status != .blocked else {
            finish(.binding(status))
            return
        }
        guard mayLaunch else {
            finish(.cancelled)
            return
        }
        requested = true
        launch(platform)
    }

    func finish(_ result: PageAuthorizationResult) {
        let next = completion
        completion = nil
        next?.resume(returning: result)
    }
}

public extension AuthManageController {
    /// 仅适用于尚未使用过的专属控制器。调用方保持强引用，网页销毁或换文档时取消任务。
    func authorizeFromPage(_ platform: String) async -> PageAuthorizationResult {
        guard Self.platforms.contains(platform), canBeginPageAuthorization else { return .failed }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: .cancelled)
                    return
                }
                pageAuthorization = PageAuthorization(platform: platform, completion: continuation)
                load()
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.leave() }
        }
    }
}
