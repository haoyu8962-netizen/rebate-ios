import Combine
import CouliNetwork
import Foundation
@testable import Trade
import TradeJump
import XCTest

/// 【进店】授权途中 App 进了后台，同一件商品在后台失去返利（UI-r4 P3 复核补测）。
/// 后台不发提示；回前台复核后在原页提示一次不可用，不续授权、不进店、不变成购买。换号、离页、被盖住、换商品一律静默。
/// 前台失去返利、以及正常授权跨后台接续，见 `ProductShopAuthQuoteChangeGuardTests`。
@MainActor
final class ProductShopBackgroundQuoteGuardTests: XCTestCase {
    // MARK: 同一件商品：回前台提示一次

    /// 淘宝：后台先失去返利，授权结果后到。
    func testTaobaoResultAfterBackgroundLossPromptsOnReturn() async {
        for (why, ending) in ShopBackgroundRig.endings {
            let page = ShopBackgroundRig(platform: "taobao")
            await page.startAuth(why)
            page.background()
            page.loseRebate()
            page.web.finish(0, ending)
            await settle()
            await page.assertPromptsOnceOnReturn("淘宝\(why)")
            XCTAssertEqual(page.api.calls(TradeOperations.bindUnion).count, 0, "\(why)：不提交绑定")
        }
    }

    /// 淘宝：绑定在途时进后台并失去返利，随后绑定成功。
    func testTaobaoBindingFinishedAfterBackgroundLossPromptsOnReturn() async {
        let page = ShopBackgroundRig(platform: "taobao")
        await page.startAuth("绑定中")
        page.background()
        page.web.finish(0, LaunchPermitFixtures.credential)
        await eventually("前提：绑定已提交") { page.api.calls(TradeOperations.bindUnion).count == 1 }
        page.loseRebate()
        page.reply(TradeOperations.bindUnion, LaunchPermitFixtures.bound())
        await settle()
        await page.assertPromptsOnceOnReturn("淘宝绑定成功")
        XCTAssertEqual(page.api.calls(TradeOperations.bindUnion).count, 1, "不重复绑定")
    }

    /// 拼多多：唤起回调返回时已在后台且没有返利。
    func testPddLaunchReturningAfterBackgroundLossPromptsOnReturn() async {
        let page = ShopBackgroundRig(platform: "pdd")
        await page.startAuth("唤起") {
            $0.background()
            $0.loseRebate()
        }
        await page.assertPromptsOnceOnReturn("拼多多")
    }

    /// 对照：结果先到、之后才在后台失去返利，提示相同。
    func testLossAfterResultStillPromptsOnReturn() async {
        for platform in ShopBackgroundRig.platforms {
            let page = ShopBackgroundRig(platform: platform)
            await page.finishAuthInBackground("结果先到", losingRebate: false)
            page.loseRebate()
            await page.assertPromptsOnceOnReturn("\(platform) 结果先到")
        }
    }

    /// 对照：先回前台、结果后到，迟到的结果不再提示第二次。
    func testResultAfterReturnDoesNotPromptAgain() async {
        let taobao = ShopBackgroundRig(platform: "taobao")
        await taobao.startAuth("先回前台")
        taobao.background()
        taobao.loseRebate()
        await taobao.assertPromptsOnceOnReturn("淘宝先回前台") { $0.web.finish(0, .cancelled) }

        let pdd = ShopBackgroundRig(platform: "pdd")
        await pdd.startAuth("先回前台") {
            $0.background()
            $0.loseRebate()
            $0.foreground()
        }
        XCTAssertEqual(pdd.prompts, [true], "拼多多先回前台：只提示一次")
        pdd.assertStopped("拼多多先回前台")
    }

    /// 对照：结果到达时没有返利，回前台前又恢复。不误报不可用，也不能一直停在加载。
    func testRebateRestoredBeforeReturnNeitherPromptsNorHangs() async {
        let page = ShopBackgroundRig(platform: "taobao")
        await page.finishAuthInBackground("返利恢复", losingRebate: true)
        page.world.product = ProductShopFixtures.product(key: "taobao:1", platform: "taobao")
        page.foreground()
        await settle()
        XCTAssertEqual(page.prompts, [], "返利已恢复，不提示不可用")
        XCTAssertFalse(page.shop.state.busy, "不停在加载")
        XCTAssertEqual(page.shops.count, 1, "取消授权后不自动进店")
    }

    // MARK: 不再是原账号、原页面、原商品：静默

    /// 变化发生在授权结果之前。
    func testContextChangedBeforeResultStaysSilent() async {
        for platform in ShopBackgroundRig.platforms {
            for change in BackgroundChange.allCases {
                let page = ShopBackgroundRig(platform: platform)
                await page.finishAuthInBackground("\(change)", losingRebate: true) { change.apply(to: $0) }
                await page.assertSilentOnReturn("\(platform)，结果前 \(change)")
            }
        }
    }

    /// 结果已到、原商品已失去返利，回前台之前才变化：留着的提示也要作废。
    func testContextChangedBetweenResultAndReturnStaysSilent() async {
        for platform in ShopBackgroundRig.platforms {
            for change in BackgroundChange.allCases {
                let page = ShopBackgroundRig(platform: platform)
                await page.finishAuthInBackground("\(change)", losingRebate: true)
                change.apply(to: page)
                await page.assertSilentOnReturn("\(platform)，结果后 \(change)")
            }
        }
    }

    /// 后台换成有返利的另一件：不带旧提示，用户再点才为新商品发一次请求。
    func testOtherProductIsUsableAfterSilentReturn() async {
        for platform in ShopBackgroundRig.platforms {
            let page = ShopBackgroundRig(platform: platform)
            await page.finishAuthInBackground("换商品", losingRebate: true)
            BackgroundChange.otherProduct.apply(to: page)
            await page.assertSilentOnReturn("\(platform) 换商品")
            XCTAssertTrue(page.shop.canTap, "\(platform)：新商品可以进店")
            page.shop.open()
            await eventually("\(platform)：新商品没有发出请求") { page.shops.count == 2 }
            XCTAssertEqual(page.shops.last?.pathParams["product_key"], BackgroundChange.otherKey)
            XCTAssertEqual(page.prompts, [], "\(platform)：旧提示不落到新商品")
            page.shop.leave()
        }
    }
}

@MainActor
private enum BackgroundChange: CaseIterable {
    static let otherKey = "other:2"

    /// `coveredThenBack` 按 AppTrade 的做法：后台被盖住时先 cancel，盖着的页面关掉后才回前台。
    case switchedAccount, switchedAccountNotified, loggedOut, left, coveredThenBack, stillCovered
    case otherProduct, otherProductWithoutRebate

    func apply(to page: ShopBackgroundRig) {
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
        case .coveredThenBack:
            page.shop.cancel()
        case .stillCovered:
            page.world.visible = false
        case .otherProduct:
            page.world.product = ProductShopFixtures.product(key: Self.otherKey, platform: page.platform)
        case .otherProductWithoutRebate:
            page.loseRebate(key: Self.otherKey)
        }
    }
}

/// 进店页，授权页可以一直开着，并记下每次提示发出时 App 是否在前台。
@MainActor
private final class ShopBackgroundRig {
    static let platforms = ["taobao", "pdd"]
    static let endings: [(String, AuthStepResult)] = [
        ("取消授权", .cancelled), ("完成授权", LaunchPermitFixtures.credential), ("授权失败", .failed),
    ]

    let platform: String
    let api = FakeTradeApi()
    let ports = FakePorts()
    let web = LaunchPermitWebCode()
    let pending = MemoryPurchasePending()
    let sink = FakeSink()
    let env: FakeEnv
    let world: ProductShopWorld
    let purchase: OpenPurchaseController
    let shop: ProductShopController
    /// 每条不同的提示一项；值为发出时是否在前台。
    private(set) var prompts: [Bool] = []
    private var active = true
    private var observation: AnyCancellable?

    init(platform: String) {
        let card = ProductShopFixtures.product(key: platform + ":1", platform: platform)
        let world = ProductShopWorld(product: card)
        let env = FakeEnv(card: card)
        let baichuan = UnavailableBaichuan()
        let purchase = OpenPurchaseController(
            api: api, executor: TradeJumpExecutor(ports: ports, baichuan: baichuan, sink: sink), ports: ports,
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
        self.world = world
        self.env = env
        self.purchase = purchase
        observation = shop.$state.compactMap { $0.toast?.id }.removeDuplicates().sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.prompts.append(self.active)
            }
        }
    }

    var shops: [ApiCall] {
        api.calls(ProductShopRig.operation)
    }

    func loseRebate(key: String? = nil) {
        world.product = ProductShopFixtures.product(key: key ?? platform + ":1", platform: platform, changes: [
            "rebate_basis": "no_rebate", "rebate_min_fen": 0, "rebate_max_fen": 0,
        ])
    }

    /// 前后台通知的先后与 AppTrade 相同。
    func background() {
        active = false
        shop.setForeground(false)
        purchase.onBackground()
    }

    func foreground() {
        active = true
        purchase.onForeground()
        shop.setForeground(true)
    }

    func reply(_ operation: String, _ result: ApiResult, file: StaticString = #filePath, line: UInt = #line) {
        guard let index = api.calls.lastIndex(where: { $0.operationId == operation }) else {
            XCTFail("没有 \(operation) 请求", file: file, line: line)
            return
        }
        api.reply(index, result)
    }

    /// 点【进店】→ 授权说明 → 【去授权】。淘宝停在授权页；拼多多在系统唤起那一刻执行 `onLaunch`，随后唤起返回成功。
    func startAuth(
        _ why: String, file: StaticString = #filePath, line: UInt = #line,
        onLaunch: @escaping (ShopBackgroundRig) -> Void = { _ in }
    ) async {
        let taobao = platform == "taobao"
        let code = taobao ? 30101 : 30111
        shop.open()
        await eventually("前提：\(why)，进店请求已发出", file: file, line: line) { shops.count == 1 }
        let data = taobao ? ProductShopFixtures.taobaoAuth() : ProductShopFixtures.pddAuth()
        reply(ProductShopRig.operation, TradeFixtures.fail(code, data), file: file, line: line)
        await eventually("前提：\(why)，授权说明已弹出", file: file, line: line) {
            shop.state.dialog == .authorize(code)
        }
        ports.onLaunch = { [weak self] in
            guard let self else { return }
            ports.onLaunch = nil
            onLaunch(self)
        }
        shop.authorize(shop.state.ticket)
        await eventually("前提：\(why)，已拉起授权", file: file, line: line) {
            taobao ? web.hanging == 1 : ports.launched.count == 1
        }
        await settle()
    }

    /// 进后台后授权结果才到（淘宝为取消，拼多多为唤起成功）。`beforeResult` 在进后台、失去返利之后执行。
    func finishAuthInBackground(
        _ why: String, losingRebate: Bool, file: StaticString = #filePath, line: UInt = #line,
        beforeResult: @escaping (ShopBackgroundRig) -> Void = { _ in }
    ) async {
        let interrupt: (ShopBackgroundRig) -> Void = { page in
            page.background()
            if losingRebate {
                page.loseRebate()
            }
            beforeResult(page)
        }
        if platform == "taobao" {
            await startAuth(why, file: file, line: line)
            interrupt(self)
            web.finish(0, .cancelled)
            await settle()
        } else {
            await startAuth(why, file: file, line: line, onLaunch: interrupt)
        }
    }

    /// 后台没有提示；回前台恰好提示一次。`late` 在回前台之后执行。看过提示后再次前后台、再点都不重复。
    func assertPromptsOnceOnReturn(
        _ why: String, file: StaticString = #filePath, line: UInt = #line,
        late: (ShopBackgroundRig) -> Void = { _ in }
    ) async {
        XCTAssertEqual(prompts, [], "\(why)：后台不提示", file: file, line: line)
        foreground()
        await settle()
        XCTAssertEqual(prompts, [true], "\(why)：回前台提示一次", file: file, line: line)
        XCTAssertEqual(
            shop.state.toast?.key, ProductShopController.unavailable, "\(why)：提示不可用", file: file, line: line
        )
        assertStopped(why, file: file, line: line)
        shop.consumeToast()
        late(self)
        background()
        foreground()
        shop.open()
        await settle()
        XCTAssertEqual(prompts, [true], "\(why)：之后不重复提示", file: file, line: line)
        assertStopped("\(why)，再次回来", file: file, line: line)
        XCTAssertTrue(shop.canPurchase, "\(why)：不挡购买按钮", file: file, line: line)
    }

    /// 回前台，以及盖着的页面关掉后再回来一次，都没有提示。
    func assertSilentOnReturn(_ why: String, file: StaticString = #filePath, line: UInt = #line) async {
        foreground()
        await settle()
        world.visible = true
        background()
        foreground()
        await settle()
        XCTAssertEqual(prompts, [], "\(why)：始终不提示", file: file, line: line)
        assertStopped(why, file: file, line: line)
    }

    /// 没有续授权、进店或任何购买痕迹，界面已收起。
    func assertStopped(_ why: String, file: StaticString = #filePath, line: UInt = #line) {
        let auth = platform == "pdd" ? [ProductShopFixtures.pddAuthLink] : []
        XCTAssertEqual(shops.count, 1, "\(why)：不再请求进店", file: file, line: line)
        XCTAssertEqual(ports.launched.map(\.1) + ports.browsed, auth, "\(why)：不外跳", file: file, line: line)
        XCTAssertEqual(web.states.count, platform == "pdd" ? 0 : 1, "\(why)：不再拉起授权", file: file, line: line)
        XCTAssertEqual(
            api.calls(TradeOperations.listUnionBindings).count, 0, "\(why)：不查绑定", file: file, line: line
        )
        XCTAssertFalse(shop.state.blocksPurchase, "\(why)：不留加载或弹层", file: file, line: line)
        XCTAssertEqual(api.calls(TradeOperations.openLink).count, 0, "\(why)：不变成购买", file: file, line: line)
        XCTAssertNil(purchase.current, "\(why)：不建购买尝试", file: file, line: line)
        XCTAssertEqual(purchase.state.phase, .idle, "\(why)：购买状态不动", file: file, line: line)
        XCTAssertNil(pending.peek(), "\(why)：不登记购买待办", file: file, line: line)
        XCTAssertTrue(sink.events.isEmpty, "\(why)：不上报购买外跳", file: file, line: line)
        XCTAssertEqual(env.opened.count, 0, "\(why)：不跳别的页", file: file, line: line)
    }
}
