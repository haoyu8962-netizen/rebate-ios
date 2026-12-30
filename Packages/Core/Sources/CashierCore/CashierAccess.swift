import CouliNetwork
import Foundation
import Generated

/// 原生业务页提供服务端报价，只用于核对和显示。POST 请求不带金额、标题、过期时间。
public struct CashierQuote: Sendable {
    public let type: String
    public let reference: String
    public let title: String
    public let amountFen: Int64
    public let expires: Date

    public init?(type: String, reference: String, title: String, amountFen: Int64, expires: Date) {
        guard (1...64).contains(type.utf8.count),
              type.range(of: #"\A[a-z][a-z0-9_]*\z"#, options: .regularExpression) != nil,
              (1...64).contains(reference.unicodeScalars.count),
              !reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              amountFen > 0, expires.timeIntervalSince1970.isFinite else { return nil }
        self.type = type
        self.reference = reference
        self.title = title
        self.amountFen = amountFen
        self.expires = expires
    }

    func orderCall(_ channel: PayChannel, key: String) -> ApiCall? {
        let params = ["biz_type": type, "biz_ref": reference, "pay_channel": channel.rawValue]
        guard channel != .unknown,
              let data = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]),
              let body = String(data: data, encoding: .utf8) else { return nil }
        return ApiCall(operationId: "createPayOrder", body: body,
                       idempotencyKey: key, requiresSession: true)
    }
}

/// BR-PAY-01。登记未开、业务不可在 iOS 出售、渠道开关缺失或没有可用的官方 SDK，均不展示。
public struct CashierAvailability: Sendable {
    public let enabled: Bool
    public let registered: Set<String>
    public let offeredOnIOS: Set<String>
    public let channels: Set<PayChannel>

    public init(enabled: Bool = false, registered: Set<String> = [], offeredOnIOS: Set<String> = [],
                channels: Set<PayChannel> = []) {
        self.enabled = enabled
        self.registered = registered
        self.offeredOnIOS = offeredOnIOS
        self.channels = channels
    }

    @MainActor
    public func offeredChannels(for quote: CashierQuote, sdk: CashierSDK) -> [PayChannel] {
        guard enabled, registered.contains(quote.type), offeredOnIOS.contains(quote.type) else { return [] }
        return PayChannel.allCases.filter { channels.contains($0) && sdk.available($0) }
    }
}

/// 真实接入方只可从同意后的原生业务入口提供。owner 对未登录、受限、需更新、撤回同意及非本页返回 nil。
@MainActor
public protocol CashierHost: AnyObject {
    var owner: RequestOwnership? { get }
    var availability: CashierAvailability { get }
    var now: Date { get }
    func copyPaymentID(_ id: String)
    func contactSupport()
}

public protocol CashierAPI: Sendable {
    func send(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, sendAllowed: @escaping @Sendable () -> Bool,
        expected: RequestOwnership?
    ) async -> ApiResult
}

extension ApiClient: CashierAPI {}

/// 回调没有“成功”标志。用户取消或渠道明确报错也只影响结果页是否提供重新支付。
public enum CashierReturn: Sendable {
    case needsConfirmation, cancelled, failed
}

/// 只允许官方 SDK。不能通过 URL、桥、Agent 或拼接第三方链接调起。
@MainActor
public protocol CashierSDK: AnyObject {
    func available(_ channel: PayChannel) -> Bool
    func start(_ input: CashierLaunch, returned: @escaping @MainActor (CashierReturn) -> Void) -> Bool
}
