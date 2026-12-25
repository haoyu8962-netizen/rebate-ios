import CouliNetwork
import Foundation
import MeCore

/// 改昵称的真实实现（契约 updateMe：PATCH /v1/me，只带 nickname；F-ACC-13）。归属固定为表单打开时的那一个（expected，不一致零发送），`allowed`
/// 是每次写出前的闸门（42901 禁用期）；写接口不自动重发。错误原样交回，由 NicknameController 映射成表单文案。已写出的请求不因离开页面取消。
final class ContractNicknameBackend: NicknameBackend, Sendable {
    private let api: MeApi

    init(api: MeApi) {
        self.api = api
    }

    func save(nickname: String, owner: RequestOwnership?,
              allowed: @escaping @Sendable () -> Bool) async -> ApiResult {
        await api.send(operation: "updateMe", body: ["nickname": nickname], owner: owner, allowed: allowed)
    }
}

/// 契约的三个开关（缺一项、类型不对都算读不出）。
private struct NotifySwitches: Codable {
    var service: Bool
    let subscription: Bool
    let marketing: Bool

    enum CodingKeys: String, CodingKey {
        case service = "service_push"
        case subscription = "subscription_push"
        case marketing = "marketing_push"
    }
}

/// 通知设置的真实实现（契约 getNotificationSettings / updateNotificationSettings；F-MSG-04、BR-WATCH-19 ③）。
/// - 契约三个开关整体替换，页面只显示「服务类」：另两个按本账号最近一次读到的原样送回；没读到过就不写（少带、猜值都不行）。
/// - 三项都读得出才算读到；坏数据交回空结果，页面按加载失败显示。
/// - 读写逐个进行：已写出的请求不因离开页面取消，切换后马上离开再进来，新页面的读取等这次写入结束再发，不显示保存之前的旧值。
final class ContractNotifyBackend: NotifyBackend, @unchecked Sendable {
    private struct Saved {
        let owner: RequestOwnership
        let switches: NotifySwitches
    }

    private let api: MeApi
    private let lock = NSLock()
    private var last: Saved?
    private var tail: Task<ApiResult, Never>?

    init(api: MeApi) {
        self.api = api
    }

    func get(owner: RequestOwnership?, allowed: @escaping @Sendable () -> Bool) async -> ApiResult {
        await inTurn { [self] in
            let result = await api.send(
                operation: "getNotificationSettings", body: Data?.none, owner: owner, allowed: allowed
            )
            return settle(result, owner: owner)
        }
    }

    func put(service: Bool, owner: RequestOwnership?,
             allowed: @escaping @Sendable () -> Bool) async -> ApiResult {
        await inTurn { [self] in
            guard let saved = lock.withLock({ last }), saved.owner == owner else {
                return .localReject(reason: LocalRejectReason.invalidCall)
            }
            var switches = saved.switches
            switches.service = service
            let result = await api.send(
                operation: "updateNotificationSettings", body: switches, owner: owner, allowed: allowed
            )
            return settle(result, owner: owner)
        }
    }

    /// 读到、存下的三个开关记下来，并换成页面认的形状；其余结果原样交回。
    private func settle(_ result: ApiResult, owner: RequestOwnership?) -> ApiResult {
        guard case let .success(data, traceId, key) = result else { return result }
        guard let owner, let data,
              let switches = try? JSONDecoder().decode(NotifySwitches.self, from: data)
        else {
            return .success(data: Data("{}".utf8), traceId: traceId, idempotencyKey: key)
        }
        lock.withLock { last = Saved(owner: owner, switches: switches) }
        let page = Data("{\"service\":\(switches.service)}".utf8)
        return .success(data: page, traceId: traceId, idempotencyKey: key)
    }

    private func inTurn(_ work: @escaping @Sendable () async -> ApiResult) async -> ApiResult {
        let task = lock.withLock {
            let before = tail
            let next = Task {
                _ = await before?.value
                return await work()
            }
            tail = next
            return next
        }
        return await task.value
    }
}

private extension MeApi {
    /// 只在有固定归属时发送（两处都是会员操作，页面不会没有归属）。
    func send(operation: String, body: (some Encodable)?, owner: RequestOwnership?,
              allowed: @escaping @Sendable () -> Bool) async -> ApiResult {
        guard let owner else { return .localReject(reason: LocalRejectReason.accountMismatch) }
        var json: String?
        if let body {
            guard let data = try? JSONEncoder().encode(body) else {
                return .localReject(reason: LocalRejectReason.invalidCall)
            }
            json = String(bytes: data, encoding: .utf8)
        }
        return await send(
            ApiCall(operationId: operation, body: json), isValid: { true }, sendAllowed: allowed, expected: owner
        )
    }
}
