import CouliNetwork
import Foundation
@testable import Trade
import TradeJump
import XCTest

/// 【进店】授权途中商品失去返利（UI-r4 P3 复核）：授权页开着、App 一直在前台时，旧购买把同一件商品更新成无返利。
/// 授权不论完成还是取消，都不进店，并在原页给出不可用提示；换号、离页、换商品仍静默；授权期间进过后台的正常流程照旧接续。
@MainActor
final class ProductShopAuthQuoteChangeGuardTests: XCTestCase {
    private static let bind = TradeOperations.bindUnion
    private static let list = TradeOperations.listUnionBindings

    // MARK: 同一件商品变成无返利：停下并提示

    /// 淘宝：授权页还开着时失去返利，随后完成、取消或失败。
    func testTaobaoZeroRebateWhileAuthPageOpenShowsUnavailable() async {
        let endings: [(String, AuthStepResult)] = [
            ("完成授权", LaunchPermitFixtures.credential), ("取消授权", .cancelled), ("授权失败", .failed),
        ]
        for (why, ending) in endings {
            let page = ShopAuthRig(platform: "taobao")
            await page.openTaobaoAuth(why)
            page.loseRebate()
            page.web.finish(0, ending)
            await settle()
            await page.assertUnavailable("淘宝\(why)")
            XCTAssertEqual(page.api.calls(Self.bind).count, 0, "淘宝\(why)：不再提交绑定")
        }
    }

    /// 淘宝：凭证已交、绑定还没回来时失去返利，随后绑定成功。
    func testTaobaoZeroRebateWhileBindingShowsUnavailable() async {
        let page = ShopAuthRig(platform: "taobao")
        await page.openTaobaoAuth("绑定中")
        page.web.finish(0, LaunchPermitFixtures.credential)
        await eventually("前提：绑定已提交") { page.api.calls(Self.bind).count == 1 }
        page.loseRebate()
        page.reply(Self.bind, LaunchPermitFixtures.bound())
        await settle()
        await page.assertUnavailable("淘宝绑定成功")
    }

    /// 拼多多：正在拉起授权时失去返利，App 没进后台；拉起成功或失败都一样。
    func testPddZeroRebateWhileLaunchingShowsUnavailable() async {
        for launched in [true, false] {
            let why = "拼多多拉起\(launched ? "成功" : "失败")"
            let page = ShopAuthRig(platform: "pdd")
            page.ports.launchResults = [launched]
            await page.launchPddAuth(why) { $0.loseRebate() }
            await page.assertUnavailable(why, exits: [ProductShopFixtures.pddAuthLink])
            XCTAssertEqual(page.api.calls(Self.list).count, 0, "\(why)：不查绑定")
        }
    }

    // MARK: 不再属于这一页、这个账号或这件商品：静默

    func testTaobaoAuthResultStaysSilentAfterContextChange() async {
        for change in ContextChange.allCases {
            for (why, ending) in [("完成", LaunchPermitFixtures.credential), ("取消", AuthStepResult.cancelled)] {
                let page = ShopAuthRig(platform: "taobao")
                await page.openTaobaoAuth("\(change)")
                change.apply(to: page)
                page.web.finish(0, ending)
                await settle()
                page.assertSilent("淘宝\(why)授权，\(change)")
                XCTAssertEqual(page.api.calls(Self.bind).count, 0, "\(change)：不提交绑定")
            }
        }
    }

    func testPddAuthResultStaysSilentAfterContextChange() async {
        for change in ContextChange.allCases {
            let page = ShopAuthRig(platform: "pdd")
            await page.launchPddAuth("\(change)") { change.apply(to: $0) }
            page.assertSilent("拼多多，\(change)", exits: [ProductShopFixtures.pddAuthLink])
            XCTAssertEqual(page.api.calls(Self.list).count, 0, "\(change)：不查绑定")
        }
    }

    // MARK: 正常授权可以跨过后台

    /// 淘宝：在后台完成授权并绑定成功，回前台后才进店，且只进一次。
    func testTaobaoAuthFinishedInBackgroundResumesOnReturn() async {
        let page = ShopAuthRig(platform: "taobao")
        await page.openTaobaoAuth("后台完成")
        page.background()
        page.web.finish(0, LaunchPermitFixtures.credential)
        await eventually("后台没有提交绑定") { page.api.calls(Self.bind).count == 1 }
        page.reply(Self.bind, LaunchPermitFixtures.bound())
        await settle()
        XCTAssertEqual(page.shops.count, 1, "后台不进店")
        page.foreground()
        await page.assertEntersShop("淘宝后台完成")
    }

    /// 淘宝：在后台取消授权，回前台后给【重试】，不当成商品不可用。
    func testTaobaoAuthCancelledInBackgroundOffersRetryOnReturn() async {
        let page = ShopAuthRig(platform: "taobao")
        await page.openTaobaoAuth("后台取消")
        page.background()
        page.web.finish(0, .cancelled)
        await settle()
        page.foreground()
        await eventually("回前台没有【重试】") { page.shop.state.dialog == .retry }
        XCTAssertNil(page.shop.state.toast)
        XCTAssertEqual(page.shops.count, 1, "不自动进店")
        XCTAssertEqual(page.exits, [])
    }

    /// 拼多多：拉起时进后台，回来确认已授权后进店。
    func testPddAuthThroughBackgroundResumesOnReturn() async {
        let page = ShopAuthRig(platform: "pdd")
        await page.launchPddAuth("跨后台") { $0.background() }
        XCTAssertEqual(page.api.calls(Self.list).count, 0, "没回来不查绑定")
        page.foreground()
        await eventually("回来没有查绑定") { page.api.calls(Self.list).count == 1 }
        page.reply(Self.list, TradeFixtures.ok(["items": [["platform": "pdd", "status": "active"]]]))
        await page.assertEntersShop("拼多多跨后台", after: [ProductShopFixtures.pddAuthLink])
    }
}

/// 授权途中的变化。除「换成别的商品」外都同时让原商品失去返利：即使符合提示条件，也不能提示给别的账号或别的页面。
@MainActor
private enum ContextChange: CaseIterable {
    case switchedAccount, switchedAccountNotified, loggedOut, left, cancelled, covered
    case otherProduct, otherProductWithoutRebate

    func apply(to page: ShopAuthRig) {
        switch self {
        case .otherProduct:
            page.world.product = ProductShopFixtures.product(key: "other:2", platform: page.platform)
            return
        case .otherProductWithoutRebate:
            page.loseRebate(key: "other:2")
            return
        default:
            page.loseRebate()
        }
        switch self {
        case .switchedAccount, .switchedAccountNotified:
            page.world.origin = "origin-B"
            page.world.owner = RequestOwnership(account: "user-b", generation: 2, epoch: 0)
            if self == .switchedAccountNotified {
                page.shop.sessionChanged()
            }
        case .loggedOut:
            page.env.isLoggedIn = false
        case .left:
            page.shop.leave()
        case .cancelled:
            page.shop.cancel()
        case .covered:
            page.world.visible = false
        case .otherProduct, .otherProductWithoutRebate:
            break
        }
    }
}

/// 进店页，授权页可以一直开着等测试结束（`ProductShopRig` 的授权器会立即返回，做不到，所以另组一份）。
@MainActor
private final class ShopAuthRig {
    let platform: String
    let key: String
    let api = FakeTradeApi()
    let ports = FakePorts()
    let web = LaunchPermitWebCode()
    let pending = MemoryPurchasePending()
    let env: FakeEnv
    let world: ProductShopWorld
    let purchase: OpenPurchaseController
    let shop: ProductShopController

    init(platform: String) {
        let key = platform + ":1"
        let card = ProductShopFixtures.product(key: key, platform: platform)
        let world = ProductShopWorld(product: card)
        let env = FakeEnv(card: card)
        let baichuan = UnavailableBaichuan()
        let purchase = OpenPurchaseController(
            api: api, executor: TradeJumpExecutor(ports: ports, baichuan: baichuan, sink: FakeSink()), ports: ports,
            env: env, pending: pending, counter: AuthSheetCounter(),
            tips: JumpTipService(api: api, sessionKey: { "user-a" }), webCode: web, baichuan: baichuan
        )
        purchase.jumpOrigin = { world.origin }
        purchase.jumpSource = { JumpSource(origin: world.origin, request: world.owner) }
        purchase.requestCurrent = { $0 == world.owner }
        ports.installedValue = TradeConstants.installedTrue
        ports.launchResults = [true, true]
        shop = ProductShopController(
            purchase: purchase, currentProduct: { world.product }, visible: { world.visible }
        )
        self.platform = platform
        self.key = key
        self.world = world
        self.env = env
        self.purchase = purchase
    }

    var shops: [ApiCall] {
        api.calls(ProductShopRig.operation)
    }

    /// 离开 App 的去向，按先后。
    var exits: [String] {
        ports.launched.map(\.1) + ports.browsed
    }

    /// 旧购买的结果把卡片改成无返利；其余字段不变。
    func loseRebate(key other: String? = nil) {
        world.product = ProductShopFixtures.product(key: other ?? key, platform: platform, changes: [
            "rebate_basis": "no_rebate", "rebate_min_fen": 0, "rebate_max_fen": 0,
        ])
    }

    /// 前后台通知的先后与 `ProductShopRig` 相同。
    func background() {
        shop.setForeground(false)
        purchase.onBackground()
    }

    func foreground() {
        purchase.onForeground()
        shop.setForeground(true)
    }

    /// 回答某类接口最近一次请求。
    func reply(_ operation: String, _ result: ApiResult, file: StaticString = #filePath, line: UInt = #line) {
        guard let index = api.calls.lastIndex(where: { $0.operationId == operation }) else {
            XCTFail("没有 \(operation) 请求", file: file, line: line)
            return
        }
        api.reply(index, result)
    }

    /// 点【进店】→ 30101 → 点【去授权】→ 授权页开着。
    func openTaobaoAuth(_ why: String, file: StaticString = #filePath, line: UInt = #line) async {
        await reachSheet(30101, ProductShopFixtures.taobaoAuth(), why, file: file, line: line)
        shop.authorize(shop.state.ticket)
        await eventually("前提：\(why)，授权页已打开", file: file, line: line) { web.hanging == 1 }
    }

    /// 点【进店】→ 30111 → 点【去授权】；`during` 在系统拉起拼多多的那一刻执行。
    func launchPddAuth(
        _ why: String, file: StaticString = #filePath, line: UInt = #line, during: @escaping (ShopAuthRig) -> Void
    ) async {
        await reachSheet(30111, ProductShopFixtures.pddAuth(), why, file: file, line: line)
        ports.onLaunch = { [weak self] in
            guard let self else { return }
            ports.onLaunch = nil
            during(self)
        }
        shop.authorize(shop.state.ticket)
        await eventually("前提：\(why)，已拉起授权", file: file, line: line) { ports.launched.count == 1 }
        await settle()
    }

    private func reachSheet(
        _ code: Int, _ data: TradeObject, _ why: String, file: StaticString, line: UInt
    ) async {
        shop.open()
        await eventually("前提：\(why)，进店请求已发出", file: file, line: line) { shops.count == 1 }
        reply(ProductShopRig.operation, TradeFixtures.fail(code, data), file: file, line: line)
        await eventually("前提：\(why)，授权说明已弹出", file: file, line: line) {
            shop.state.dialog == .authorize(code)
        }
    }

    /// 没进店、不停在加载，原页有不可用提示；提示看过后不再出现，入口也不能再点。
    func assertUnavailable(
        _ why: String, exits expected: [String] = [], file: StaticString = #filePath, line: UInt = #line
    ) async {
        assertStopped(why, exits: expected, file: file, line: line)
        XCTAssertEqual(
            shop.state.toast?.key, ProductShopController.unavailable, "\(why)：原页要提示不可用", file: file, line: line
        )
        shop.consumeToast()
        shop.open()
        await settle()
        XCTAssertNil(shop.state.toast, "\(why)：只提示一次", file: file, line: line)
        assertStopped("\(why)后再点", exits: expected, file: file, line: line)
    }

    func assertSilent(
        _ why: String, exits expected: [String] = [], file: StaticString = #filePath, line: UInt = #line
    ) {
        assertStopped(why, exits: expected, file: file, line: line)
        XCTAssertNil(shop.state.toast, "\(why)：不提示", file: file, line: line)
    }

    /// 授权后只重发一次进店，并打开店铺。
    func assertEntersShop(
        _ why: String, after earlier: [String] = [], file: StaticString = #filePath, line: UInt = #line
    ) async {
        await eventually("\(why)：授权后没有接续进店", file: file, line: line) { shops.count == 2 }
        reply(ProductShopRig.operation, ProductShopFixtures.jump(), file: file, line: line)
        await settle()
        XCTAssertEqual(exits, earlier + [ProductShopFixtures.link], "\(why)：打开店铺一次", file: file, line: line)
        XCTAssertEqual(shops.count, 2, "\(why)：只接续一次", file: file, line: line)
        XCTAssertNil(shop.state.toast, "\(why)：没有不可用提示", file: file, line: line)
        XCTAssertFalse(shop.state.blocksPurchase, "\(why)：已收起", file: file, line: line)
    }

    private func assertStopped(_ why: String, exits expected: [String], file: StaticString, line: UInt) {
        XCTAssertEqual(shops.count, 1, "\(why)：不再请求进店", file: file, line: line)
        XCTAssertEqual(exits, expected, "\(why)：不打开店铺", file: file, line: line)
        XCTAssertFalse(shop.state.busy, "\(why)：不停在加载", file: file, line: line)
        XCTAssertNil(shop.state.dialog, "\(why)：不留弹层", file: file, line: line)
        XCTAssertEqual(api.calls(TradeOperations.openLink).count, 0, "\(why)：不变成购买", file: file, line: line)
        XCTAssertNil(pending.peek(), "\(why)：不登记购买待办", file: file, line: line)
        XCTAssertEqual(env.opened.count, 0, "\(why)：不跳别的页", file: file, line: line)
    }
}
