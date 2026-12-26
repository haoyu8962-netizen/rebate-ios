import Foundation

/// 一次版本检查的结果。
public enum UpdateCheckOutcome: Sendable, Equatable {
    case success(UpdateCheckResult)
    /// 请求失败、超时、响应解析不了：不拦用户自己的操作（Gate 保持上次已知结论或 unknown）。
    case failure
}

/// 版本检查器（`GET /v1/app-versions/check`）。App 注入网络检查器，调试构建可替换为本机场景。
/// 完成回调在主线程调用，可以同步调用（测试替身）。
@MainActor
public protocol UpdateChecker: AnyObject {
    func check(completion: @escaping @MainActor (UpdateCheckOutcome) -> Void)
}

/// 用于模拟断网的测试替身。
@MainActor
public final class FailingUpdateChecker: UpdateChecker {
    public init() {}

    public func check(completion: @escaping @MainActor (UpdateCheckOutcome) -> Void) {
        completion(.failure)
    }
}
