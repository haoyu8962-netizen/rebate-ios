import Combine
import CouliNetwork
import Foundation

/// 详情报价和每日记录是两份数据。更新主卡时只换「当前」，不覆盖图的最后一个点。
public struct TrendQuote: Equatable, Sendable {
    public let currentFen: Int64?
    private let suffix: String

    public init(product: [String: Any], platform: String) {
        let pdd = platform == "pdd" ? ".pdd" : ""
        let coupon = (ProductPriceTrend.fen(product["coupon_fen"]) ?? 0) > 0
        suffix = pdd + (coupon ? "" : ".general")
        currentFen = ProductDetailState.priceUnavailable(product)
            ? nil : ProductPriceTrend.fen(product["final_price_fen"])
    }

    public var titleKey: String {
        "price_trend.title" + suffix
    }
}

public struct ProductPriceTrend: Equatable, Sendable {
    public struct Point: Equatable, Sendable, Identifiable {
        public let id: String
        public let offsetDays: Int
        public let fen: Int64

        public var dayLabel: String {
            String(id.suffix(5)).replacingOccurrences(of: "-", with: "/")
        }
    }

    public let points: [Point]
    public let modeFen: Int64?
    public let sourceKey: String
    public var noteKey: String {
        sourceKey.replacingOccurrences(of: "price_trend.source", with: "price_trend.mode.note")
    }

    private enum Field {
        static let mode = "mode_price_fen"
        static let start = "start_date"
        static let source = "source_key"
    }

    // NSNumber 会把布尔值和浮点数桥接成整数。金额只接受未溢出的 JSON 整数。
    fileprivate static func fen(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              !["d", "f"].contains(String(cString: number.objCType)),
              let amount = Int64(number.stringValue), amount >= 0 else { return nil }
        return amount
    }

    private static func day(_ raw: String, calendar: Calendar) -> Date? {
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.utf8.count) == [4, 2, 2],
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let year = Int(parts[0]), year > 0, let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        let components = DateComponents(year: year, month: month, day: day)
        return components.isValidDate(in: calendar) ? calendar.date(from: components) : nil
    }

    private static func points(_ rows: [[String: Any]], start: String) -> [Point]? {
        var calendar = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(secondsFromGMT: 8 * 3600) else { return nil }
        calendar.timeZone = zone
        guard let first = day(start, calendar: calendar), rows.first?["date"] as? String == start else { return nil }
        var result: [Point] = []
        for row in rows {
            guard let date = row["date"] as? String, let time = day(date, calendar: calendar),
                  let offset = calendar.dateComponents([.day], from: first, to: time).day,
                  offset > (result.last?.offsetDays ?? -1), offset < 30,
                  let price = fen(row["final_price_fen"]) else { return nil }
            result.append(Point(id: date, offsetDays: offset, fen: price))
        }
        return result
    }

    static func parse(_ data: Data?, platform: String) -> PriceTrendPhase? {
        guard let body = JSON.parse(data), fen(body["window_days"]) == 30,
              let rows = body["points"] as? [[String: Any]], rows.count <= 30,
              let key = body[Field.source] as? String else { return nil }
        let prefix = platform == "pdd" ? "price_trend.source.pdd" : "price_trend.source"
        guard key == prefix || key == prefix + ".general" else { return nil }
        let mode = fen(body[Field.mode])
        if let raw = body[Field.mode], !(raw is NSNull), mode == nil {
            return nil
        }
        switch body["status"] as? String {
        case "no_data":
            guard rows.isEmpty, body[Field.start] is NSNull, mode == nil else { return nil }
            return .noData
        case "ok":
            guard let start = body[Field.start] as? String, let points = points(rows, start: start) else { return nil }
            guard points.count >= 2 else { return .noData }
            return .ready(Self(points: points, modeFen: mode, sourceKey: key))
        default:
            return nil
        }
    }
}

public enum PriceTrendPhase: Equatable, Sendable {
    case folded
    case loading
    case ready(ProductPriceTrend)
    case noData
    case failed(SearchResultView)
}

/// 一次展开只发一个独立请求。收起或离页即作废，过期回包不覆盖另一次展开。
@MainActor
public final class PriceTrendController: ObservableObject {
    @Published public private(set) var phase = PriceTrendPhase.folded
    @Published public private(set) var retryBlocked = false
    private let api: SearchApi
    public let platform: String
    private let productKey: String
    private let currentOwner: @MainActor () -> RequestOwnership?
    private let requests = InFlightRequests()
    private let block: RetryBlock
    private var seq: Int64 = 0
    private var left = false

    public init(
        api: SearchApi, platform: String, productKey: String,
        clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        currentOwner: @escaping @MainActor () -> RequestOwnership?
    ) {
        self.api = api
        self.platform = platform
        self.productKey = productKey
        self.currentOwner = currentOwner
        block = RetryBlock(clock: clock)
    }

    public func matches(_ product: [String: Any]) -> Bool {
        !left && currentOwner() != nil && !productKey.isEmpty && SearchTabs.candidates.contains(platform)
            && product["platform"] as? String == platform && product["product_key"] as? String == productKey
            && product["availability"] as? String != "off_shelf"
    }

    public func expand() {
        guard phase == .folded else { return }
        fetch()
    }

    public func retry() {
        guard case .failed = phase else { return }
        fetch()
    }

    public func fold() {
        seq += 1
        requests.cancelAll()
        phase = .folded
    }

    public func leave() {
        left = true
        fold()
        block.cancelTimer()
    }

    private func fetch() {
        guard !left, !block.active, !productKey.isEmpty, SearchTabs.candidates.contains(platform),
              let owner = currentOwner() else { return }
        seq += 1
        let ticket = seq
        phase = .loading
        let call = ApiCall(
            operationId: "getProductPriceTrend", pathParams: ["product_key": productKey],
            query: "platform=" + SearchQuery.encode(platform)
        )
        requests.send(api, call, seq: ticket, expected: owner) { [weak self] result in
            guard let self, !left, seq == ticket else { return }
            guard currentOwner() == owner else {
                fold()
                return
            }
            settle(result)
        }
    }

    private func settle(_ result: ApiResult) {
        if case let .success(data, _, _) = result, let parsed = ProductPriceTrend.parse(data, platform: platform) {
            phase = parsed
            return
        }
        let error = SearchResults.envelope(result).map(SearchResultState.map) ?? SearchResults.transportError(result)
        phase = .failed(error)
        let delay = SearchResults.disableMillis(result)
        guard delay > 0 else { return }
        retryBlocked = true
        block.start(delay) { [weak self] in self?.retryBlocked = false }
    }
}
