import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// 页面此刻的情况（测试拨动）：当前商品、是否可见、来源与请求归属。
@MainActor
final class ProductShopWorld {
    var product: TradeObject?
    var visible = true
    var origin = "origin-A"
    var owner = RequestOwnership(account: "user-a", generation: 1, epoch: 0)
    /// 待跟单卡的触发（购买外跳才有；进店不得触发）。
    var purchaseJumpOuts = 0
    /// 页面注入的统一客服、平台停用回调收到的次数与平台。
    var contacts = 0
    var blockedPlatforms: [String] = []

    init(product: TradeObject?) {
        self.product = product
    }
}

/// 进店控制器 + 现有购买替身（假网络、假系统能力、真实的 TradeJumpExecutor）。
@MainActor
final class ProductShopRig {
    static let operation = "openProductShop"
    /// 授权过程允许出现的接口（`assertNoPurchaseTrace` 用）。
    static let authOperations: Set<String> = [
        TradeOperations.bindUnion, TradeOperations.listUnionBindings, TradeOperations.getUnionAuthUrl,
    ]

    let base: PurchaseHarness
    let world: ProductShopWorld
    let shop: ProductShopController

    init(product: TradeObject? = ProductShopFixtures.product()) {
        let base = PurchaseHarness(card: product ?? TradeFixtures.card())
        let world = ProductShopWorld(product: product)
        base.controller.jumpOrigin = { world.origin }
        base.controller.jumpSource = { JumpSource(origin: world.origin, request: world.owner) }
        base.controller.requestCurrent = { $0 == world.owner }
        base.controller.onJumpedOut = { _, _ in world.purchaseJumpOuts += 1 }
        base.ports.installedValue = TradeConstants.installedTrue
        base.ports.launchResults = [true, true, true]
        // 不预置任何自动回答：进店若误发 getTips 会留在调用记录里
        base.api.auto = nil
        self.base = base
        self.world = world
        shop = ProductShopController(
            purchase: base.controller, currentProduct: { world.product }, visible: { world.visible }
        )
    }

    var requests: [ApiCall] {
        base.api.calls(Self.operation)
    }

    /// 实际离开 App 的次数（拉起 App + 系统浏览器）。
    var exits: Int {
        base.ports.launched.count + base.ports.browsed.count
    }

    /// 有给用户看的提示（弹窗或轻提示）。
    var prompted: Bool {
        shop.state.dialog != nil || shop.state.toast != nil
    }

    /// 点【进店】并等第 `count` 个请求发出。
    func tap(expecting count: Int = 1, file: StaticString = #filePath, line: UInt = #line) async {
        shop.open()
        await eventually("进店请求没有发出", file: file, line: line) { requests.count == count }
    }

    func reply(_ nth: Int = 0, _ result: ApiResult, file: StaticString = #filePath, line: UInt = #line) {
        reply(to: Self.operation, nth, result, file: file, line: line)
    }

    func reply(to operation: String, _ result: ApiResult, file: StaticString = #filePath, line: UInt = #line) {
        reply(to: operation, 0, result, file: file, line: line)
    }

    /// 回答某一类请求的第 `nth` 个（授权绑定、绑定状态查询也用它）。
    func reply(
        to operation: String, _ nth: Int, _ result: ApiResult, file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let index = base.api.index(of: operation, nth: nth) else {
            XCTFail("没有第 \(nth) 个 \(operation) 请求", file: file, line: line)
            return
        }
        base.api.reply(index, result)
    }

    /// App 进后台 / 回前台：与 AppTrade 相同，两个控制器都收到，回来时先购买后进店。
    func background() {
        shop.setForeground(false)
        base.controller.onBackground()
    }

    func foreground() {
        base.controller.onForeground()
        shop.setForeground(true)
    }

    /// 执行一个不该生效的按钮回调：界面状态、请求、授权拉起、外跳与页面跳转都不变。
    func assertIgnored(
        _ why: String, file: StaticString = #filePath, line: UInt = #line, _ action: @MainActor () -> Void
    ) async {
        let state = shop.state
        let effects = [base.api.calls.count, base.webCode.calls, exits, base.env.opened.count]
        action()
        await settle()
        XCTAssertEqual(shop.state, state, "\(why)：界面不变", file: file, line: line)
        XCTAssertEqual(
            [base.api.calls.count, base.webCode.calls, exits, base.env.opened.count], effects,
            "\(why)：不发请求、不拉起授权、不外跳、不开页面", file: file, line: line
        )
    }

    /// 点一次、回答一次、等结算完。
    func tapAndReply(_ result: ApiResult, file: StaticString = #filePath, line: UInt = #line) async {
        await tap(file: file, line: line)
        reply(0, result, file: file, line: line)
        await settle()
    }

    /// 点一次、被授权码拦下，返回授权说明的票据。
    func reachSheet(code: Int = 30101, file: StaticString = #filePath, line: UInt = #line) async -> UUID? {
        let data = code == 30111 ? ProductShopFixtures.pddAuth() : ProductShopFixtures.taobaoAuth()
        await tapAndReply(TradeFixtures.fail(code, data), file: file, line: line)
        XCTAssertEqual(shop.state.dialog, .authorize(code), file: file, line: line)
        return shop.state.ticket
    }

    /// 换成另一个账号的会话（来源与请求归属都变）。
    func switchIdentity() {
        world.origin = "origin-B"
        world.owner = RequestOwnership(account: "user-b", generation: 2, epoch: 0)
    }

    /// 授权没成：只有【重试】，没有授权与客服入口，也没有第二个进店请求。
    func assertRetryOnly(_ why: String, file: StaticString = #filePath, line: UInt = #line) async {
        XCTAssertEqual(shop.state.dialog, .retry, why, file: file, line: line)
        XCTAssertFalse(shop.state.busy, why, file: file, line: line)
        XCTAssertEqual(requests.count, 1, "\(why)：不自动重发", file: file, line: line)
        let ticket = shop.state.ticket
        await assertIgnored("\(why)：没有授权入口", file: file, line: line) { shop.authorize(ticket) }
        await assertIgnored("\(why)：没有客服入口", file: file, line: line) { shop.contactService(ticket) }
        assertNoPurchaseTrace(why, allowing: Self.authOperations, file: file, line: line)
    }

    /// 没有离开 App，也没有复制任何内容。
    func assertStayed(_ why: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(base.ports.launched.map(\.1), [], "\(why)：不拉起 App", file: file, line: line)
        XCTAssertEqual(base.ports.browsed, [], "\(why)：不开浏览器", file: file, line: line)
        XCTAssertEqual(base.ports.copied, [], "\(why)：不复制", file: file, line: line)
    }

    /// 没有任何购买链路的痕迹：openLink、须知、link_jump、待办、购买尝试、待跟单卡、改卡。
    /// 走过授权的用例用 `allowing` 列出授权接口，其余接口仍一律不许出现。
    func assertNoPurchaseTrace(
        _ why: String, allowing: Set<String> = [], file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(
            base.api.calls.map(\.operationId).filter { $0 != Self.operation && !allowing.contains($0) }, [],
            "\(why)：只发进店接口", file: file, line: line
        )
        XCTAssertTrue(base.sink.events.isEmpty, "\(why)：不上报 link_jump", file: file, line: line)
        XCTAssertNil(base.pending.peek(), "\(why)：不登记购买待办", file: file, line: line)
        XCTAssertNil(base.controller.current, "\(why)：不建购买尝试", file: file, line: line)
        XCTAssertEqual(base.controller.state.phase, .idle, "\(why)：购买状态不动", file: file, line: line)
        XCTAssertNil(base.controller.state.dialog, "\(why)：不弹购买弹窗", file: file, line: line)
        XCTAssertEqual(world.purchaseJumpOuts, 0, "\(why)：不触发待跟单卡", file: file, line: line)
        XCTAssertTrue(base.env.refetches.isEmpty, "\(why)：不重取商品卡", file: file, line: line)
    }
}

enum ProductShopFixtures {
    static let link = "https://shop.example.test/s/1001?promo=placeholder"
    static let web = "https://shop.example.test/s/1001?promo=placeholder&web=1"
    static let pddAuthLink = "https://auth.test/pdd"

    /// 30101 / 30102 的 data。
    static func taobaoAuth() -> TradeObject {
        ["auth_url": "https://oauth.test/a?state=st", "state": "st", "auth_methods": ["web_code"]]
    }

    /// 30111 的 data。
    static func pddAuth(
        steps: [TradeObject] = [["type": "universal_link", "value": pddAuthLink]]
    ) -> TradeObject {
        ["auth_jump": [
            "primary": steps[0], "fallbacks": Array(steps.dropFirst()), "expire_at": TradeFixtures.future(),
        ] as TradeObject]
    }

    /// 可进店的详情商品。
    static func product(
        key: String = "tb:milk", platform: String = "taobao", changes: TradeObject = [:]
    ) -> TradeObject {
        var card = TradeFixtures.card(key: key, platform: platform)
        card["shop_entry"] = true
        card["shop_name"] = "sample shop"
        card.merge(changes) { $1 }
        return card
    }

    /// ShopOpenResponse.data：契约只有 `jump`。
    static func jump(
        steps: [TradeObject] = [["type": "universal_link", "value": link]], expireAt: String? = nil
    ) -> ApiResult {
        TradeFixtures.ok(["jump": [
            "primary": steps[0], "fallbacks": Array(steps.dropFirst()),
            "expire_at": expireAt ?? TradeFixtures.future(),
        ] as TradeObject])
    }
}
