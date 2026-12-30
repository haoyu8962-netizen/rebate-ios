import Combine
import CouliNetwork
import Foundation
import HomeCore
import MeCore
import Router

private struct HomeUnreadCount: Decodable {
    let unreadCount: Int32

    enum CodingKeys: String, CodingKey {
        case unreadCount = "unread_count"
    }
}

/// 仅为首页消息铃读取未读状态，不存本地。一次连续可见只读一次，退出再进入（包括回前台）重新读取。
@MainActor
final class HomeInboxUnread: ObservableObject {
    @Published private(set) var unreadOwner: RequestOwnership?
    var hasUnread: Bool {
        unreadOwner != nil
    }

    private var activeOwner: RequestOwnership?
    private var task: Task<Void, Never>?
    private let requests = NavigationTickets()
    private let gate: RetryAfterGate
    private var rateSession: RequestOwnership?

    init(clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        gate = RetryAfterGate(clock: clock)
    }

    deinit {
        requests.advance()
        task?.cancel()
    }

    /// current 返回 nil 表示首页不可见、身份未确认或本次不能读。每次离开先同步作废票据，再取消传输。
    func update(api: HomeArticlesApi, current: @escaping @MainActor () -> RequestOwnership?) {
        let owner = current()
        guard owner != activeOwner else { return }
        requests.advance()
        task?.cancel()
        task = nil
        activeOwner = owner
        if hasUnread {
            unreadOwner = nil
        }
        guard let owner, owner.pinsAccount, owner.account?.isEmpty == false else { return }
        if rateSession != owner.sessionOnly {
            gate.reset()
            rateSession = owner.sessionOnly
        }
        guard !gate.active else { return }
        let ticket = requests.value
        let valid: @Sendable () -> Bool = { [requests] in requests.value == ticket }
        let probe = gate.probe(extra: valid)
        task = Task { @MainActor [weak self] in
            guard valid() else { return }
            guard current() == owner else {
                self?.activeOwner = nil
                return
            }
            let result = await api.send(
                ApiCall(operationId: "getUnreadMessageCount"),
                isValid: valid, sendAllowed: probe.allowed, expected: owner
            )
            guard let self, valid() else { return }
            task = nil
            guard current() == owner else {
                activeOwner = nil
                return
            }
            receive(result, owner: owner)
        }
    }

    private func receive(_ result: ApiResult, owner: RequestOwnership) {
        if case let .failure(42901, _, _, _, effect, _) = result {
            gate.start(effect.disableMillis ?? ErrorActionMapper.defaultRetryAfterMillis)
        } else if case let .success(data?, _, _) = result,
                  let count = try? JSONDecoder().decode(HomeUnreadCount.self, from: data), count.unreadCount > 0 {
            unreadOwner = owner
        }
    }
}

extension AppHome {
    func updateInbox() {
        inbox.update(api: api) { [weak self] in self?.inboxOwner() }
    }

    private func inboxOwner() -> RequestOwnership? {
        guard appeared, sceneActive, path.isEmpty, root.route == RoutePolicy.home,
              !privacyPrompt, !updatePrompt, !forced, !clipboardPrompt, lesson == nil,
              privacy.routerPrivacy == .consented,
              controller.identity.level == .member, controller.identity.known,
              controller.identity.env == environment.current.id, let inboxHost else { return nil }
        let now = identity.snapshot()
        guard now.known, now.member, now.request == controller.identity.request,
              network.client.isolatedSessionScope == "full",
              inboxHost.availableRoutes().contains(MeView.messages) else { return nil }
        return now.request
    }
}
