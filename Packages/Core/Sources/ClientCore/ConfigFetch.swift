import CouliNetwork
import Foundation

/// 一次 `/v1/config` 拉取的结果（fetcher 回调给 ConfigStore）。
public struct ConfigReply: Sendable, Equatable {
    public static let ok = "ok"
    public static let notModified = "not_modified"
    public static let failure = "failure"

    /// ok / not_modified / failure。
    public let kindRaw: String
    /// ok 时的 data（JSON 对象文本）。
    public let bodyJson: String?
    /// 响应头 ETag（原样，不拆引号或 W/ 前缀）。
    public let etag: String?
    /// 仍是 failure。仅无 HTTP 响应的断连或超时可以在设备首次注册成功后补拉一次。
    fileprivate(set) var networkInterrupted = false

    public init(kindRaw: String, bodyJson: String?, etag: String?) {
        self.kindRaw = kindRaw
        self.bodyJson = bodyJson
        self.etag = etag
    }
}

public extension ConfigReply {
    /// `/v1/config` 的 operationId（openapi getConfig；基本模式与隐私未决时也在白名单内）。
    static let operationId = "getConfig"

    /// ApiClient 的结果 → ConfigStore 的回复：code=0 → ok（data 与响应头 ETag）；HTTP 304 → not_modified；其余 → failure。
    static func from(_ result: ApiResult, meta: ApiResponseMeta) -> ConfigReply {
        switch result {
        case let .success(data, _, _):
            let body = data.flatMap { String(data: $0, encoding: .utf8) }
            return ConfigReply(kindRaw: ok, bodyJson: body, etag: meta.header(HeaderNames.etag))
        case let .transportFailure(_, status, _, _) where status == 304:
            return ConfigReply(kindRaw: notModified, bodyJson: nil, etag: meta.header(HeaderNames.etag))
        case let .transportFailure(kind, nil, _, _) where meta.httpStatus == nil
            && (kind == "disconnect" || kind == "timeout"):
            var reply = ConfigReply(kindRaw: failure, bodyJson: nil, etag: nil)
            reply.networkInterrupted = true
            return reply
        default:
            return ConfigReply(kindRaw: failure, bodyJson: nil, etag: nil)
        }
    }
}

/// 生产 fetcher：经 ApiClient 拉 `/v1/config`（带 If-None-Match），结果回到主线程交给 ConfigStore。
public enum ConfigFetcher {
    public static func make(client: ApiClient) -> (String?, @escaping (ConfigReply) -> Void) -> Void {
        { etag, completion in
            let callback = MainThreadCallback(completion)
            Task { @MainActor in
                // 声明「身份未知也可发」（D10-1709 ③）：会话读不出时配置拉取照常不带令牌发出，不停摆
                let (result, meta) = await client.sendWithResponseHeaders(
                    ApiCall(operationId: ConfigReply.operationId, ifNoneMatch: etag, sendsWhenIdentityUnknown: true)
                )
                callback.call(ConfigReply.from(result, meta: meta))
            }
        }
    }
}

/// 只在主线程调用的回调包装（跨 Task 的 Sendable 边界；ConfigStore 只在主线程使用）。
final class MainThreadCallback<Value>: @unchecked Sendable {
    private let action: (Value) -> Void

    init(_ action: @escaping (Value) -> Void) {
        self.action = action
    }

    @MainActor
    func call(_ value: Value) {
        action(value)
    }
}

/// 首次启动时配置和设备注册各自发送。设备注册确认已经能连上服务时，处理两种返回顺序。
/// 重复注册通知不加次数，补拉再失败也不会循环。被限流、明确关闭平台或取消的请求都不在此补拉。
struct RegistrationConfigRefresh {
    private var interrupted = false
    private var consumed = false
    private var pending: (() -> Bool)?

    mutating func registered(inFlight: Bool, isCurrent: @escaping () -> Bool) -> Bool {
        guard !consumed, isCurrent() else { return false }
        consumed = true
        if inFlight {
            pending = isCurrent
            return false
        }
        return interrupted
    }

    mutating func settled(_ reply: ConfigReply) -> Bool {
        defer { pending = nil }
        interrupted = reply.networkInterrupted
        return interrupted && pending?() == true
    }
}
