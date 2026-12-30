import Combine
import CouliNetwork
import Foundation

/// 详情页的阶段。
public enum ProductPhase: String, Sendable {
    case loading
    case content
    case error
}

/// 首次进页已确定无法推广的商品仅用于换词查找。购买复核后下架另保留次要标题及问 AI 入口。
public struct ProductEntryNotice: Equatable, Sendable {
    public enum Reason: Sendable {
        case offShelf, noRebate
    }

    public let reason: Reason
    public let title: String?
    public let afterPurchase: Bool
}

/// 详情页的状态。
public struct ProductSnapshot {
    public var phase: ProductPhase = .loading
    /// getProduct 的 data（ProductCard）。
    public var product: [String: Any]?
    public var view: ProductDetailView?
    public var notice: ProductEntryNotice?
    /// 错误态：30141 下架、30143 信息失效等的码与文案键（没有外壳 code 为 -1）。
    public var error: SearchResultView?
    public var shownSeq: Int64?
    /// 42901 限时禁用中：【重试】置灰，到期恢复（共性 4）。
    public var retryBlocked = false
    /// 本平台的购买状态（features.platform_status，R2-01）：随配置变化更新；不是 on 时购买按钮置灰、不发购买意图。
    public var purchase: PlatformPurchase = .on

    public init() {}
}

/// 商品详情执行器（APP-06a）：getProduct（product_key 路径参数、item_ref 原样透传，BR-PROD-11）→ ProductDetailState。
/// 与搜索同一套归属规则：重新加载、离开页面都让旧请求失效并取消，迟到响应只丢弃。
/// 购买只到「发出购买意图」为止（TODO(APP-06b)：open 流程）。
@MainActor
public final class ProductDetailController: ObservableObject {
    @Published public private(set) var snapshot = ProductSnapshot()

    private let api: SearchApi
    private let productUpdates: ProductSessionUpdates?
    private var productObservation: AnyCancellable?
    private let context: @MainActor () -> [String: Any]
    private let purchaseSource: PurchaseStatusSource?
    private var purchaseObservation: SearchObservation?
    private var session = SearchSession()
    private let block: RetryBlock
    private let requests = InFlightRequests()
    /// 购买结果写回后的权威卡重取（APP-06b：补齐价格字段、30144 重新加载）：与页面加载分开作废，离开页面时一并取消。
    private let patchRequests = InFlightRequests()
    private var patchSeq: Int64 = 0
    private var left = false
    private var started = false
    public let platform: String
    public let productKey: String
    public let itemRef: String?

    /// context：{loggedIn, privacy}（ProductDetailState.map 的第二个参数），每次结算时现取。
    /// purchase：平台购买状态的配置源（R2-01，03 §7.4、BR-PROD-10）；订阅它的变化，出栈时注销。
    public init(
        api: SearchApi,
        platform: String,
        productKey: String,
        itemRef: String?,
        purchase: PurchaseStatusSource? = nil,
        productUpdates: ProductSessionUpdates? = nil,
        context: @escaping @MainActor () -> [String: Any],
        clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.api = api
        self.productUpdates = productUpdates
        self.platform = platform
        self.productKey = productKey
        self.itemRef = itemRef
        self.context = context
        purchaseSource = purchase
        block = RetryBlock(clock: clock)
        snapshot.purchase = purchase?.purchase(platform: platform) ?? .on
        purchaseObservation = purchase?.observePurchaseStatus { [weak self] in
            self?.purchaseChanged()
        }
        productObservation = productUpdates?.changed.sink { [weak self] key in
            self?.applySessionChange(key)
        }
    }

    public var inFlightCount: Int {
        requests.count
    }

    /// 页面打开：只在第一次生效（被别的页面盖住再回来不重新加载）。
    public func start() {
        guard !started, !left else { return }
        started = true
        fetch()
    }

    /// 单卡识别与多卡选择均直接进内容态（APP-07 G09）。详情补取不进入购买写回流程，
    /// 也不替换识别链接（entry_source=parse，AC-S1-02-TB）。只有首次进入且身份可确认时才请求。
    public func startSeeded(
        _ product: [String: Any], owner: (@MainActor () -> RequestOwnership?)? = nil
    ) {
        guard !started, !left else { return }
        started = true
        presentInitial(product)
        guard snapshot.notice == nil, let owner, let expected = owner(),
              JSON.string(product["product_key"]) == productKey,
              JSON.string(product["platform"]) == platform, !platform.isEmpty else { return }
        fetchSupplement(expected: expected) { [weak self] fresh in
            guard let self, owner() == expected, snapshot.notice == nil, let current = snapshot.product,
                  let enriched = ProductSeedSupplement.merge(current, fresh, original: product) else { return }
            var updated = snapshot
            updated.product = enriched
            updated.view = ProductDetailState.map(enriched, context: context())
            snapshot = updated
        }
    }

    /// 【重试】：只在错误态、限流期外生效。
    @discardableResult
    public func retry() -> Bool {
        guard snapshot.phase == .error, snapshot.notice == nil, !block.active, !left else { return false }
        fetch()
        return true
    }

    /// 页面真正出栈：作废并取消在途请求，之后的迟到响应只丢弃。
    public func leave() {
        left = true
        productObservation = nil
        session.leave()
        requests.cancelAll()
        patchRequests.cancelAll()
        block.cancelTimer()
        purchaseObservation?.cancel()
        purchaseObservation = nil
    }

    /// 此刻能否购买：详情映射允许（有按钮文案键、不是下架或价格不可用），且平台购买状态为 on。
    public var canBuy: Bool {
        !left && snapshot.phase == .content && snapshot.notice == nil
            && snapshot.view?.buyEnabled == true && snapshot.purchase.allowsBuy
    }

    /// 发出购买意图（APP-06a 只到这里）。TODO(APP-06b)：open 购买（8 秒超时、同键重试、可取消加载层）。
    /// 发出前再按此刻的配置核对一次平台购买状态（R2-01：配置刚变、界面还没刷新时也不放行）。
    public func buyIntent() -> Bool {
        guard !left else { return false }
        purchaseChanged()
        return canBuy
    }

    /// 用购买结果更新这张卡（APP-06b，BR-PRICE-12：open 响应的新价格、new_link_id、无返利状态，30141 下架）：重新映射详情模型
    /// （下架、价格未知时购买按钮立即置灰，APP-06b 共性第 28 条）。不是内容态、已离开时不改。
    public func updateProduct(_ transform: ([String: Any]) -> [String: Any]) {
        guard !left, snapshot.phase == .content, let product = snapshot.product else { return }
        let incoming = transform(product)
        let next = productUpdates?.resolvePurchase(incoming, current: product) ?? incoming
        // 此处仅处理复核下架，返利从正数变成零及比价结果仍由原购买流程处理。
        var updated = snapshot
        updated.product = next
        updated.view = ProductDetailState.map(next, context: context())
        if JSON.string(next["availability"]) == "off_shelf" {
            updated.notice = notice(.offShelf, data: next, afterPurchase: true)
        }
        snapshot = updated
        productUpdates?.rememberPurchase(productKey, before: product, after: next)
    }

    /// 按这张卡的 product_key + item_ref 重取权威商品卡（APP-06b 共性第 7、9、17、26 条），到达时用 `merge`（此刻的卡, 重取到的卡）
    /// 决定落到页面上的卡（补齐只填未知字段且核对卡片版本；30144 整卡替换但不覆盖之后写入的购买结果）。不进加载态、不打断弹层；
    /// 失败、离开页面时什么都不做（卡片保持原样，价格未知就按未知展示）。
    /// `expected`：发起补齐的购买尝试固定的请求归属（`PurchaseAttempt.source.request`，r3f NEW-03），交网络层只比较；换号后零发送。
    public func refetch(
        expected: RequestOwnership? = nil, merge: @escaping ([String: Any], [String: Any]) -> [String: Any]
    ) {
        fetchSupplement(expected: expected) { [weak self] fresh in
            self?.updateProduct { merge($0, fresh) }
        }
    }

    private func fetchSupplement(
        expected: RequestOwnership?, complete: @escaping @MainActor ([String: Any]) -> Void
    ) {
        guard !left, !productKey.isEmpty else { return }
        patchSeq += 1
        let seq = patchSeq
        let query = itemRef.map { "item_ref=" + SearchQuery.encode($0) }
        let call = ApiCall(operationId: "getProduct", pathParams: ["product_key": productKey], query: query)
        patchRequests.send(api, call, seq: seq, expected: expected) { [weak self] result in
            guard let self, !left, case let .success(data, _, _) = result, let fresh = JSON.parse(data) else { return }
            complete(fresh)
        }
    }

    /// 配置变化（或发购买意图前）：按此刻的配置更新购买状态；离开页面后不再更新。
    public func purchaseChanged() {
        guard !left, let source = purchaseSource else { return }
        let current = source.purchase(platform: platform)
        if snapshot.purchase != current {
            snapshot.purchase = current
        }
    }

    /// 一次发布进页结果，避免先露出价格、返利或可点击的购买区。
    private func presentInitial(_ response: [String: Any]) {
        let product = productUpdates?.applyingQuote(to: response) ?? response
        var updated = snapshot
        updated.phase = .content
        updated.error = nil
        if JSON.string(product["availability"]) == "off_shelf" {
            updated.notice = notice(.offShelf, data: product)
        } else if JSON.string(product["rebate_basis"]) == "no_rebate" {
            updated.notice = notice(.noRebate, data: product)
        } else if let problem = productUpdates?.problem(for: productKey) {
            updated.notice = notice(problem, data: product)
        } else {
            updated.product = product
            updated.view = ProductDetailState.map(product, context: context())
        }
        snapshot = updated
        if let issue = updated.notice,
           response["product_key"] == nil || JSON.string(response["product_key"]) == productKey,
           response["platform"] == nil || JSON.string(response["platform"]) == platform {
            productUpdates?.mark(productKey, issue.reason)
        }
    }

    private func applySessionChange(_ key: String) {
        guard !left, key == productKey, let productUpdates, snapshot.notice == nil,
              snapshot.phase == .content, let product = snapshot.product else { return }
        var next = snapshot
        if let reason = productUpdates.problem(for: key) {
            next.notice = notice(reason, data: product)
        } else {
            let updated = productUpdates.applyingQuote(to: product)
            next.product = updated
            next.view = ProductDetailState.map(updated, context: context())
        }
        snapshot = next
    }

    private func notice(
        _ reason: ProductEntryNotice.Reason, data: [String: Any], afterPurchase: Bool = false
    ) -> ProductEntryNotice {
        // 只取本商品的明确名称。原始链接、商品标识、item_ref、错误描述均不能当搜索词。
        let samePlatform = data["platform"] == nil || JSON.string(data["platform"]) == platform
        let sameKey = data["product_key"] == nil || JSON.string(data["product_key"]) == productKey
        let title = samePlatform && sameKey ? JSON.string(data["title"]) : nil
        return ProductEntryNotice(reason: reason, title: title, afterPurchase: afterPurchase)
    }

    private func fetch() {
        guard !productKey.isEmpty else { return }
        let seq = session.begin(kind: "detail")
        requests.cancelAll()
        snapshot.phase = .loading
        snapshot.error = nil
        let query = itemRef.map { "item_ref=" + SearchQuery.encode($0) }
        let call = ApiCall(operationId: "getProduct", pathParams: ["product_key": productKey], query: query)
        requests.send(api, call, seq: seq) { [weak self] result in
            self?.settled(result, seq: seq)
        }
    }

    private func settled(_ result: ApiResult, seq: Int64) {
        guard !left, session.accept(seq) else { return }
        snapshot.shownSeq = seq
        if case let .success(data, _, _) = result, let product = JSON.parse(data) {
            presentInitial(product)
        } else {
            let envelope = SearchResults.envelope(result)
            snapshot.error = envelope.map(SearchResultState.map) ?? SearchResults.transportError(result)
            if snapshot.error?.code == 30141 {
                productUpdates?.mark(productKey, .offShelf)
                snapshot.notice = notice(.offShelf, data: JSON.object(envelope?["data"]) ?? [:])
            }
            snapshot.phase = .error
            let millis = SearchResults.disableMillis(result)
            if millis > 0 {
                snapshot.retryBlocked = true
                block.start(millis) { [weak self] in
                    guard let self, !left else { return }
                    snapshot.retryBlocked = false
                }
            }
        }
    }
}
