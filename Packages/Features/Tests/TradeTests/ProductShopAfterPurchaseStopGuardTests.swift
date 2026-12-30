import CouliNetwork
import Foundation
import ProductSearch
@testable import Trade
import TradeJump
import XCTest

/// 购买被取消或超时关闭后，旧 open 还没回来时点【进店】（UI-r4 上轮 P3）：旧请求只许更新卡片，不许让可见的入口点了没反应。
/// 商品来自真实的 `ProductDetailController`，取商品与遮挡条件照 `ProductPageConfig.connectShop`；接口由测试逐个回答。
@MainActor
final class ProductShopAfterPurchaseStopGuardTests: XCTestCase {
    // MARK: 不再外跳的购买不挡进店

    /// 取消、超时关闭之后主动进店：只开店一次；旧购买最后才成功也不外跳，不重新买。
    func testStoppedPurchaseLetsUserEnterShop() async {
        for stop in PurchaseStop.allCases {
            let page = ShopDetailRig()
            await page.stopPurchase(stop)
            XCTAssertEqual(page.shops.count, 0, "\(stop)：不自动进店")

            await page.enterShop("\(stop)后点【进店】")
            page.reply(ProductShopRig.operation, ProductShopFixtures.jump())
            await eventually("\(stop)：没有打开店铺") { page.exits == [ProductShopFixtures.link] }

            page.reply(TradeOperations.openLink, ShopDetailRig.repriced)
            await settle()
            XCTAssertEqual(page.price, 5178, "\(stop)：旧响应仍更新卡片")
            page.assertOnlyShopOpened("\(stop)")
        }
    }

    /// 旧购买在进店途中回来（成功改价，或要求授权）：不外跳、不弹购买弹层，也不打断这次进店。
    func testLatePurchaseResultDoesNotDisturbShop() async {
        let results: [(String, ApiResult)] = [
            ("改价成功", ShopDetailRig.repriced),
            ("要求授权", TradeFixtures.fail(30101, ProductShopFixtures.taobaoAuth())),
        ]
        for (why, result) in results {
            let page = ShopDetailRig()
            await page.stopPurchase(.cancelled)
            await page.enterShop(why)
            let entering = page.shop.state

            page.reply(TradeOperations.openLink, result)
            await settle()
            XCTAssertEqual(page.shop.state, entering, "\(why)：进店照旧进行")
            XCTAssertEqual(page.exits, [], "\(why)：旧购买不外跳")

            page.reply(ProductShopRig.operation, ProductShopFixtures.jump())
            await eventually("\(why)：没有打开店铺") { !page.exits.isEmpty }
            await settle()
            page.assertOnlyShopOpened(why)
        }
    }

    // MARK: 仍有效的购买照旧互斥

    /// 正在买、取消后又买、等改价确认、等授权：点【进店】不发请求，也不排队；这次购买结束后用户再点才进店。
    func testActivePurchaseStillBlocksShop() async {
        for active in ActivePurchase.allCases {
            let page = ShopDetailRig()
            await page.reach(active)
            let opens = page.opens.count
            let dialog = page.purchase.state.dialog
            let phase = page.purchase.state.phase

            page.shop.open()
            await settle()
            XCTAssertEqual(page.shops.count, 0, "\(active)：不进店")
            XCTAssertEqual(page.purchase.state.dialog, dialog, "\(active)：购买弹层不变")
            XCTAssertEqual(page.purchase.state.phase, phase, "\(active)：购买进度不变")

            await page.finish(active)
            XCTAssertEqual(page.shops.count, 0, "\(active)：结束后不补进店")
            XCTAssertEqual(page.opens.count, opens, "\(active)：不重新买")
            XCTAssertEqual(page.exits, active.jumps ? [ShopDetailRig.purchaseLink] : [], "\(active)")

            await page.enterShop("\(active)：结束后再点")
        }
    }

    // MARK: 旧购买确认这件商品不能再推广

    /// 进店途中旧购买确认已下架（响应字段或 30141）：即使店铺链接随后到达也不外跳，页面换成下架提示。
    func testLateOffShelfStopsShopWithFeedback() async {
        let results: [(String, ApiResult)] = [
            ("availability", TradeFixtures.ok(TradeFixtures.open(extra: ["availability": "off_shelf"]))),
            ("30141", TradeFixtures.fail(30141)),
        ]
        for (why, result) in results {
            let page = await stoppedDuringShop(why, by: result)
            XCTAssertEqual(page.detail.snapshot.notice?.reason, .offShelf, "\(why)：页面写明已下架")
            page.shop.open()
            await settle()
            XCTAssertEqual(page.shops.count, 1, "\(why)：下架后不能再进店")
        }
    }

    /// 进店途中旧购买确认返利为 0：不外跳，并给出提示。提示的形式不限。
    /// 依据是 UI-r4 的验收要求；BR-PRICE-13（D-30）写的是返利为 0 不换卡，两者以负责人裁定为准，改判时只动这一条。
    func testLateZeroRebateStopsShopWithFeedback() async {
        let gone: TradeObject = ["new_rebate_min_fen": 0, "new_rebate_max_fen": 0]
        let page = await stoppedDuringShop("返利为 0", by: TradeFixtures.ok(TradeFixtures.open(extra: gone)))
        XCTAssertTrue(
            page.detail.snapshot.notice != nil || page.shop.state.toast != nil || page.shop.state.dialog != nil
                || page.purchase.state.toast != nil,
            "返利为 0：不能只收起加载层而没有任何提示"
        )
    }

    /// 取消购买 → 进店 → 旧购买先回答 → 店铺链接后到。核对没有离开 App、加载层已收起。
    private func stoppedDuringShop(
        _ why: String, by result: ApiResult, file: StaticString = #filePath, line: UInt = #line
    ) async -> ShopDetailRig {
        let page = ShopDetailRig()
        await page.stopPurchase(.cancelled)
        await page.enterShop(why, file: file, line: line)
        page.reply(TradeOperations.openLink, result, file: file, line: line)
        await settle()
        page.reply(ProductShopRig.operation, ProductShopFixtures.jump(), file: file, line: line)
        await settle()
        XCTAssertEqual(page.exits, [], "\(why)：不打开店铺", file: file, line: line)
        XCTAssertFalse(page.shop.state.busy, "\(why)：不停在加载", file: file, line: line)
        XCTAssertEqual(page.opens.count, 1, "\(why)：不重新买", file: file, line: line)
        return page
    }
}

private enum PurchaseStop: CaseIterable {
    case cancelled, timedOut
}

private enum ActivePurchase: CaseIterable {
    case loading, boughtAgain, confirmingPrice, needsAuthorization

    /// 结束方式是购买成功外跳；其余由用户关掉弹层。
    var jumps: Bool {
        self == .loading || self == .boughtAgain
    }
}

/// 一页商品详情：真实的详情、购买、进店执行器，假网络与假系统能力。
@MainActor
private final class ShopDetailRig {
    static let purchaseLink = "app://x"
    /// 改价成功：同一件商品换新价格与新 link_id。
    static var repriced: ApiResult {
        TradeFixtures.ok(TradeFixtures.open(extra: [
            "price_changed": true, "new_final_price_fen": 5178, "new_link_id": "L2",
        ]))
    }

    let api = FakeTradeApi()
    let ports = FakePorts()
    let sleeper = ManualSleeper()
    let pending = MemoryPurchasePending()
    let detail: ProductDetailController
    let purchase: OpenPurchaseController
    let shop: ProductShopController

    init() {
        let detail = ProductDetailController(
            api: NoSupplementApi(), platform: "taobao", productKey: "tb:milk", itemRef: nil,
            productUpdates: ProductSessionUpdates(), context: { ["loggedIn": true, "privacy": "consented"] }
        )
        detail.startSeeded(ProductShopFixtures.product())
        let sleeper = sleeper
        let baichuan = UnavailableBaichuan()
        let purchase = OpenPurchaseController(
            api: api, executor: TradeJumpExecutor(ports: ports, baichuan: baichuan, sink: FakeSink()), ports: ports,
            env: DetailEnv(detail), pending: pending, counter: AuthSheetCounter(),
            tips: JumpTipService(api: api, sessionKey: { "user-a" }), webCode: FakeWebCode(), baichuan: baichuan,
            sleep: { await sleeper.sleep($0) }
        )
        let owner = RequestOwnership(account: "user-a", generation: 1, epoch: 0)
        purchase.jumpOrigin = { "origin-A" }
        purchase.jumpSource = { JumpSource(origin: "origin-A", request: owner) }
        purchase.requestCurrent = { $0 == owner }
        shop = ProductShopController(purchase: purchase, currentProduct: {
            let snapshot = detail.snapshot
            guard snapshot.phase == .content, snapshot.notice == nil, snapshot.purchase.allowsBuy else { return nil }
            return snapshot.product
        }, visible: {
            purchase.state.phase != .loading && purchase.state.dialog == nil && !purchase.state.browserNotice
        })
        self.detail = detail
        self.purchase = purchase
        ports.installedValue = TradeConstants.installedTrue
        ports.launchResults = [true, true, true]
        // 下单须知已读，其余接口由测试回答。
        api.auto = { call in
            call.operationId == TradeOperations.getTips
                ? TradeFixtures.ok(["jump_tip": ["taobao": "2026-10-01T00:00:00+08:00"]]) : nil
        }
    }

    var opens: [ApiCall] {
        api.calls(TradeOperations.openLink)
    }

    var shops: [ApiCall] {
        api.calls(ProductShopRig.operation)
    }

    /// 离开 App 的去向，按先后。
    var exits: [String] {
        ports.launched.map(\.1) + ports.browsed
    }

    var price: Int? {
        (detail.snapshot.product?["final_price_fen"] as? NSNumber)?.intValue
    }

    /// 回答某类接口最近一次请求。
    func reply(
        _ operation: String, _ result: ApiResult, file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let index = api.calls.lastIndex(where: { $0.operationId == operation }) else {
            XCTFail("没有 \(operation) 请求", file: file, line: line)
            return
        }
        api.reply(index, result)
    }

    func buy() async {
        let sent = opens.count
        purchase.buy(detail.snapshot.product ?? [:], spm: nil)
        await eventually("前提：购买请求已发出") { opens.count == sent + 1 }
        XCTAssertEqual(purchase.state.phase, .loading, "前提：购买加载中")
    }

    /// 点购买后由用户停下，旧请求留在路上。
    func stopPurchase(_ stop: PurchaseStop) async {
        await buy()
        switch stop {
        case .cancelled:
            purchase.cancelLoading(purchase.state.loadingTicket)
        case .timedOut:
            await eventually("前提：购买已超时") {
                sleeper.fire(OpenPurchaseController.timeoutMillis)
                return purchase.state.phase == .timeout
            }
            purchase.dismissTimeout()
        }
        await settle()
        XCTAssertEqual(purchase.state.phase, .idle, "前提：购买已停下")
        XCTAssertEqual(exits, [], "前提：没有外跳")
    }

    func reach(_ active: ActivePurchase) async {
        if active == .boughtAgain {
            await stopPurchase(.cancelled)
        }
        await buy()
        switch active {
        case .loading, .boughtAgain:
            return
        case .confirmingPrice:
            reply(TradeOperations.openLink, Self.repriced)
        case .needsAuthorization:
            reply(TradeOperations.openLink, TradeFixtures.fail(30101, ProductShopFixtures.taobaoAuth()))
        }
        await eventually("前提：购买弹层已出现") { purchase.state.dialog != nil }
    }

    func finish(_ active: ActivePurchase) async {
        if active.jumps {
            reply(TradeOperations.openLink, TradeFixtures.ok(TradeFixtures.open()))
            await eventually("前提：购买已外跳") { exits == [Self.purchaseLink] }
        } else {
            // 关掉授权说明后还有一层二选一；没有弹层时票据为空，不起作用。
            for _ in 0..<2 {
                purchase.dismissDialog(purchase.state.dialogTicket)
            }
            XCTAssertNil(purchase.state.dialog, "前提：购买弹层已关")
        }
        await settle()
    }

    /// 用户点一次【进店】，必须发出一个新的进店请求。
    func enterShop(_ why: String, file: StaticString = #filePath, line: UInt = #line) async {
        let sent = shops.count
        shop.open()
        await eventually("\(why)：【进店】点了没有反应", file: file, line: line) { shops.count == sent + 1 }
    }

    /// 只打开过一次店铺，没有购买外跳、弹层、待办，也没有第二次购买或进店请求。
    func assertOnlyShopOpened(_ why: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(exits, [ProductShopFixtures.link], "\(why)：只打开店铺一次", file: file, line: line)
        XCTAssertEqual(opens.count, 1, "\(why)：不重新买", file: file, line: line)
        XCTAssertEqual(shops.count, 1, "\(why)：不重复进店", file: file, line: line)
        XCTAssertNil(purchase.state.dialog, "\(why)：不弹购买弹层", file: file, line: line)
        XCTAssertNil(pending.peek(), "\(why)：不登记购买待办", file: file, line: line)
    }
}

/// 购买结果写回真实详情（与 `AppSearch.productPage` 的接线相同）。
@MainActor
private final class DetailEnv: PurchaseEnv {
    private let detail: ProductDetailController

    init(_ detail: ProductDetailController) {
        self.detail = detail
    }

    func loggedIn() -> Bool {
        true
    }

    func basicMode() -> Bool {
        false
    }

    func requestConsent() {}

    func platformStatus(_: String) -> String? {
        nil
    }

    func markPlatformStatus(_: String, status _: String) {}

    func updateCard(_: TradeObject, transform: @escaping (TradeObject) -> TradeObject) {
        detail.updateProduct(transform)
    }

    func open(route _: String, params _: [String: String]) {}

    func refetchCard(
        _: TradeObject, request: RequestOwnership?, merge: @escaping (TradeObject, TradeObject) -> TradeObject
    ) {
        detail.refetch(expected: request, merge: merge)
    }

    func helpLink(_: String) -> (route: String, params: [String: String])? {
        nil
    }
}

/// 改价后的补取一律失败，卡片保持购买结果写入的样子。
private final class NoSupplementApi: SearchApi {
    func send(_: ApiCall, isValid _: @escaping @Sendable () -> Bool) async -> ApiResult {
        .localReject(reason: LocalRejectReason.callCancelled)
    }

    func send(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, expected _: RequestOwnership?
    ) async -> ApiResult {
        await send(call, isValid: isValid)
    }
}
