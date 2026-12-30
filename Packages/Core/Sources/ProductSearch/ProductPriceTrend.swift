import Combine
import CouliNetwork
import Foundation

/// F-PROD-14：详情报价可能在购买复核时更新，不能用它改写历史记录。
public struct ProductTrendQuote: Equatable, Sendable {
    public let priceFen: Int64
    fileprivate let suffix: String

    public var titleKey: String {
        "price_trend.title" + suffix
    }

    public var sourceKey: String {
        "price_trend.source" + suffix
    }

    public var noteKey: String {
        "price_trend.mode.note" + suffix
    }
}

public struct ProductPriceTrend: Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        public let date: String
        /// 相对第一条记录的实际自然日差。未采样的天不补点。
        public let day: Int
        public let priceFen: Int64
    }

    public let points: [Point]
    public let modeFen: Int64?

    /// 使用协议的自然日字符串，不经本地时区转换。拒绝不合法、乱序或超出窗口的时间轴。
    fileprivate static func read(_ data: Data?, traceId: String?) -> ProductPriceTrendController.State {
        let malformed = ProductPriceTrendController.State.failed(SearchResultView(
            stateRaw: SearchStateRaw.error, textKey: "state.load_failed.title", code: -1, traceId: traceId ?? ""
        ))
        guard let body = JSON.parse(data), let status = JSON.string(body["status"]),
              let rows = body["points"] as? [[String: Any]], JSON.int64(body["window_days"]) == 30 else {
            return malformed
        }
        if status == "no_data" {
            return .empty
        }
        guard status == "ok", rows.count <= 30 else { return malformed }
        guard !rows.isEmpty else { return .empty }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let start = JSON.string(body["start_date"]), start == JSON.string(rows.first?["date"]),
              let first = formatter.date(from: start) else { return malformed }
        var points: [Point] = []
        for row in rows {
            guard let date = JSON.string(row["date"]), let value = formatter.date(from: date),
                  date == formatter.string(from: value),
                  let day = calendar.dateComponents([.day], from: first, to: value).day,
                  (0..<30).contains(day), day > (points.last?.day ?? -1),
                  let price = JSON.int64(row["final_price_fen"]), price >= 0 else {
                return malformed
            }
            points.append(Point(date: date, day: day, priceFen: price))
        }
        // 只有一天时不画走势。最常见价仅使用服务端数据，旧版响应缺该字段也照常画图。
        guard points.count > 1 else { return .empty }
        let modeFen = JSON.int64(body["mode_price_fen"]).flatMap { $0 >= 0 ? $0 : nil }
        return .ready(Self(points: points, modeFen: modeFen))
    }
}

/// 每个商品详情页持有一份。只在主动展开时请求，复用页面的请求归属、取消与限流机制。
@MainActor
public final class ProductPriceTrendController: ObservableObject {
    public enum State: Equatable, Sendable {
        case idle
        case loading
        case empty
        case failed(SearchResultView)
        case ready(ProductPriceTrend)
    }

    @Published public private(set) var state: State = .idle
    @Published public private(set) var retryBlocked = false
    private let api: SearchApi
    public let platform: String
    private let productKey: String
    private let expected: RequestOwnership
    private let canRead: @MainActor () -> Bool
    private let requests = InFlightRequests()
    private let block: RetryBlock
    private var sequence: Int64 = 0
    private var left = false

    public init(
        api: SearchApi, platform: String, productKey: String, expected: RequestOwnership,
        clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        canRead: @escaping @MainActor () -> Bool
    ) {
        self.api = api
        self.platform = platform
        self.productKey = productKey
        self.expected = expected
        self.canRead = canRead
        block = RetryBlock(clock: clock)
    }

    private var available: Bool {
        !left && !platform.isEmpty && !productKey.isEmpty && canRead()
    }

    /// 标题、来源和统计说明使用同一个当前报价口径。卡片尚未补齐时不猜券额。
    public func quote(for product: [String: Any]) -> ProductTrendQuote? {
        guard available, JSON.string(product["availability"]) != "off_shelf",
              JSON.string(product["availability"]) != "price_unavailable",
              let price = JSON.int64(product["final_price_fen"]), price >= 0 else { return nil }
        // 购买复核只确认了新到手价时，CardPatch 会暂时清空券额。此时保持面板挂载，用中性口径，
        // 等权威卡补齐再更新标题与来源。普通缺字段、负值或损坏的券额不能借此当作无券。
        let hasCoupon: Bool
        if let coupon = JSON.int64(product["coupon_fen"]), coupon >= 0 {
            hasCoupon = coupon > 0
        } else {
            guard JSON.bool(product["client_price_pending"]) == true,
                  product["coupon_fen"] == nil || product["coupon_fen"] is NSNull else { return nil }
            hasCoupon = false
        }
        let suffix = (platform == "pdd" ? ".pdd" : "") + (hasCoupon ? "" : ".general")
        return ProductTrendQuote(priceFen: price, suffix: suffix)
    }

    public func load() {
        guard checkAccess(), state == .idle else { return }
        fetch()
    }

    public func retry() {
        guard checkAccess(), case .failed = state, !block.active else { return }
        fetch()
    }

    public func leave() {
        left = true
        reset()
    }

    /// 路由仍在栈中时，会话也可能已切换。先检查读取许可，再判断是否有历史缓存或可重试的错误。
    @discardableResult
    public func checkAccess() -> Bool {
        guard available else {
            if state != .idle || retryBlocked {
                reset()
            }
            return false
        }
        return true
    }

    private func reset() {
        sequence += 1
        requests.cancelAll()
        block.cancelTimer()
        retryBlocked = false
        state = .idle
    }

    private func fetch() {
        retryBlocked = false
        state = .loading
        sequence += 1
        let call = ApiCall(
            operationId: "getProductPriceTrend", pathParams: ["product_key": productKey],
            query: "platform=" + SearchQuery.encode(platform)
        )
        let request = sequence
        requests.send(api, call, seq: request, expected: expected) { [weak self] result in
            guard let self, sequence == request, checkAccess() else { return }
            settle(result)
        }
    }

    private func settle(_ result: ApiResult) {
        switch result {
        case let .success(data, traceId, _):
            state = ProductPriceTrend.read(data, traceId: traceId)
        case let .transportFailure(kind, _, _, _) where kind == "disconnect" || kind == "timeout":
            let key = kind == "disconnect" ? "net.unavailable" : "state.timeout"
            state = .failed(SearchResultView(stateRaw: SearchStateRaw.error, textKey: key, code: -1))
        default:
            let millis = SearchResults.disableMillis(result)
            if millis > 0 {
                retryBlocked = true
                block.start(millis) { [weak self] in self?.retryBlocked = false }
            }
            // 沿用详情页错误码、平台和追踪编号，且仅在走势面板内呈现。
            let error = SearchResults.envelope(result).map(SearchResultState.map) ?? SearchResults
                .transportError(result)
            state = .failed(error)
        }
    }
}
