import Combine
import CouliNetwork
import Foundation

/// 共享已提交的绑定进度，以及外跳返回并读取列表后的刷新通知。记录不含授权地址、凭证、请求体或登录令牌，不落盘。
@MainActor
public final class AuthManageConfirmations {
    struct Attempt: Sendable {
        let id = UUID()
        let owner: RequestOwnership?
        let platform: String
        let source: UUID
    }

    /// 来源还在时，其他页面只得到需重新读列表、停用或解除等待三种结果。凭证和 30104 恢复许可不传递。
    enum Completion: Sendable {
        case refresh
        case blocked
        case unchanged
        case invalid
        case rejected(ApiResult)
        case transport

        init(_ result: ApiResult, originHandles: Bool) {
            switch result {
            case let .success(body, _, _):
                if TJSON.string(TJSON.parse(body)?["status"]) == TradeConstants.active {
                    self = .refresh
                } else {
                    self = originHandles ? .unchanged : .invalid
                }
            case .failure(30153, _, _, _, _, _):
                self = .blocked
            case .failure:
                self = originHandles ? .unchanged : .rejected(result)
            default:
                self = originHandles ? .unchanged : .transport
            }
        }
    }

    enum Update: Sendable {
        case submitted
        case finished(Completion)
        case externalListRead
    }

    private struct Event: Sendable {
        let attempt: Attempt
        let update: Update
        let originHandles: Bool
    }

    private var pending: [Attempt] = []
    private let changes = PassthroughSubject<Event, Never>()

    public init() {}

    func observe(owner: RequestOwnership?, page: UUID,
                 receive: @escaping @MainActor (String, Update) -> Void) -> AnyCancellable {
        let watch = changes.sink { event in
            MainActor.assumeIsolated {
                guard event.attempt.owner == owner else { return }
                if event.originHandles, event.attempt.source == page {
                    return
                }
                receive(event.attempt.platform, event.update)
            }
        }
        if let attempt = pending.first(where: { $0.owner == owner }) {
            receive(attempt.platform, .submitted)
        }
        return watch
    }

    /// 仅通知相同归属的其他页面重读，不转交列表或授权结论，也不登记为绑定中。
    func externalListRead(_ attempt: Attempt) {
        changes.send(Event(attempt: attempt, update: .externalListRead, originHandles: true))
    }

    func isConfirming(owner: RequestOwnership?, platform: String) -> Bool {
        pending.contains { $0.owner == owner && $0.platform == platform }
    }

    /// URL 请求与系统授权会话仍归原页面。只有这一笔已提交请求不随页面正常出栈取消。
    func submit(_ call: ApiCall, calls: TradeCalls, attempt: Attempt,
                resumeOrigin: @MainActor () -> Bool) async -> ApiResult? {
        guard !isConfirming(owner: attempt.owner, platform: attempt.platform) else { return nil }
        pending.append(attempt)
        changes.send(Event(attempt: attempt, update: .submitted, originHandles: false))
        let result = await calls.send(call, group: "manage.binding", expected: attempt.owner)
        pending.removeAll { $0.id == attempt.id }
        let resumes = resumeOrigin()
        let completion = Completion(result, originHandles: resumes)
        changes.send(Event(attempt: attempt, update: .finished(completion), originHandles: resumes))
        return resumes ? result : nil
    }
}
