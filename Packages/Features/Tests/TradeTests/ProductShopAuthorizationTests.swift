import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// 【进店】的淘宝授权（BR-ID-18 进店例外、BR-ID-10 / 17 / 22）：票据只用一次；没授权成只给【重试】；成功后用新键重发一次进店；
/// 中途换号、换商品、离开都作废，不变成购买。
@MainActor
final class ProductShopAuthorizationTests: XCTestCase {
    private static let bind = TradeOperations.bindUnion

    /// 淘宝：点【去授权】，停在绑定请求在途。
    private func reachBinding() async -> ProductShopRig {
        let rig = ProductShopRig()
        await rig.shop.authorize(rig.reachSheet())
        await eventually("没有提交绑定") { rig.base.api.calls(Self.bind).count == 1 }
        return rig
    }

    /// 授权票据只用一次；绑定成功后自动重发一次进店，三次写请求三个键，都带发起时的归属。
    func testAuthorizeTicketWorksOnceAndResendsWithNewKey() async {
        let rig = ProductShopRig()
        let ticket = await rig.reachSheet()
        await rig.assertIgnored("空票据") { rig.shop.authorize(nil) }
        await rig.assertIgnored("别的票据") { rig.shop.authorize(UUID()) }
        await rig.assertIgnored("授权说明上没有重试") { rig.shop.retry(ticket) }
        await rig.assertIgnored("授权说明上没有客服") { rig.shop.contactService(ticket) }
        rig.shop.authorize(ticket)
        rig.shop.authorize(ticket)
        await eventually { rig.base.api.calls(Self.bind).count == 1 }
        await settle()
        XCTAssertEqual(rig.base.webCode.calls, 1, "连点只拉起一次授权")
        XCTAssertEqual(rig.base.api.calls(Self.bind).count, 1)
        XCTAssertEqual(rig.requests.count, 1, "绑定确认前不进店")

        rig.reply(to: Self.bind, TradeFixtures.ok(["status": "active"]))
        await eventually("授权后没有重发") { rig.requests.count == 2 }
        await rig.assertIgnored("用过的票据") { rig.shop.authorize(ticket) }
        let keys = (rig.requests + rig.base.api.calls(Self.bind)).compactMap(\.idempotencyKey)
        XCTAssertEqual(Set(keys).count, 3, "\(keys)")
        XCTAssertEqual(rig.requests[0].body, rig.requests[1].body)
        XCTAssertEqual(rig.requests[0].pathParams, rig.requests[1].pathParams)
        XCTAssertEqual(rig.base.api.expected(ProductShopRig.operation), [rig.world.owner, rig.world.owner])
        XCTAssertEqual(rig.base.api.expected(Self.bind), [rig.world.owner])

        rig.reply(1, ProductShopFixtures.jump())
        await settle()
        XCTAssertEqual(rig.base.ports.launched.map(\.1), [ProductShopFixtures.link])
        XCTAssertFalse(rig.prompted)
        rig.assertNoPurchaseTrace("授权后进店", allowing: ProductShopRig.authOperations)
    }

    /// 关掉授权说明：只给【重试】，重试的票据也只用一次。
    func testDismissedSheetOffersRetryOnce() async {
        let rig = ProductShopRig()
        let sheet = await rig.reachSheet()
        rig.shop.dismiss(sheet)
        await rig.assertRetryOnly("关闭授权说明")
        XCTAssertEqual(rig.base.webCode.calls, 0)
        rig.assertStayed("关闭授权说明")
        await rig.assertIgnored("旧【关闭】") { rig.shop.dismiss(sheet) }

        let retry = rig.shop.state.ticket
        rig.shop.retry(retry)
        rig.shop.retry(retry)
        await eventually { rig.requests.count == 2 }
        await settle()
        XCTAssertEqual(rig.requests.count, 2, "连点只重发一次")
        XCTAssertEqual(Set(rig.requests.compactMap(\.idempotencyKey)).count, 2)
    }

    /// 自动弹出次数用完后，用户主动【重试】仍能打开授权说明，且不再计数。
    func testUserRetryOpensSheetAfterAutoPopsUsedUp() async {
        let rig = ProductShopRig()
        for _ in 0..<AuthSheetCounter.maxAutoPops {
            XCTAssertTrue(rig.base.counter.tryAutoPop("taobao"))
        }
        await rig.tapAndReply(TradeFixtures.fail(30101, ProductShopFixtures.taobaoAuth()))
        await rig.assertRetryOnly("次数用完")
        rig.shop.retry(rig.shop.state.ticket)
        await eventually { rig.requests.count == 2 }
        rig.reply(1, TradeFixtures.fail(30101, ProductShopFixtures.taobaoAuth()))
        await eventually("重试后没有打开授权说明") { rig.shop.state.dialog == .authorize(30101) }
        XCTAssertEqual(rig.base.counter.count("taobao"), AuthSheetCounter.maxAutoPops)
        rig.assertStayed("重试")
    }

    func testCancelledOrFailedTaobaoAuthorizationOffersRetryOnly() async {
        for (why, result) in [("取消", AuthStepResult.cancelled), ("失败", .failed)] {
            let rig = ProductShopRig()
            rig.base.webCode.result = result
            await rig.shop.authorize(rig.reachSheet())
            await eventually(why) { rig.shop.state.dialog == .retry }
            await rig.assertRetryOnly(why)
            XCTAssertEqual(rig.base.webCode.calls, 1)
            XCTAssertEqual(rig.base.api.calls(Self.bind).count, 0, "\(why)：没有凭证不提交绑定")
            rig.assertStayed(why)
        }
    }

    /// 绑定时才发现冲突或停用：转为只有【联系客服】。
    func testBindingRefusedOffersContactOnly() async {
        for code in [30151, 30153] {
            let rig = await reachBinding()
            rig.reply(to: Self.bind, TradeFixtures.fail(code))
            await eventually("\(code)") { rig.shop.state.dialog == .contact }
            XCTAssertEqual(rig.shop.state.messageKey, "error.\(code)")
            let ticket = rig.shop.state.ticket
            await rig.assertIgnored("\(code) 调重试") { rig.shop.retry(ticket) }
            await rig.assertIgnored("\(code) 调授权") { rig.shop.authorize(ticket) }
            XCTAssertEqual(rig.requests.count, 1)
            rig.assertStayed("\(code)")
            rig.assertNoPurchaseTrace("\(code)", allowing: ProductShopRig.authOperations)
        }
    }

    /// 绑定被限流：【重试】在限流期内也不发请求。
    func testRateLimitedBindingBlocksRetry() async {
        let rig = await reachBinding()
        rig.reply(to: Self.bind, TradeFixtures.fail(42901, disableMillis: 60000))
        await eventually { rig.shop.state.dialog == .retry }
        XCTAssertTrue(rig.shop.state.rateLimited)
        XCTAssertEqual(rig.shop.state.messageKey, "error.42901")
        let ticket = rig.shop.state.ticket
        await rig.assertIgnored("限流期内重试") { rig.shop.retry(ticket) }
        await rig.assertRetryOnly("绑定限流")
        rig.assertStayed("绑定限流")
    }

    /// 绑定时登录失效：去登录，不留弹窗，登录后不补跳。
    func testLoginExpiredDuringBindingGoesToLogin() async {
        let rig = await reachBinding()
        rig.reply(to: Self.bind, TradeFixtures.fail(10001))
        await eventually { rig.base.env.opened.map(\.0) == [PurchaseRoutes.login] }
        XCTAssertFalse(rig.shop.state.blocksPurchase)
        rig.switchIdentity()
        rig.shop.sessionChanged()
        rig.base.controller.resumeAfterLogin()
        await settle()
        XCTAssertEqual(rig.requests.count, 1)
        rig.assertStayed("登录后")
        rig.assertNoPurchaseTrace("登录后", allowing: ProductShopRig.authOperations)
    }

    /// 在后台得到绑定成功：不在后台重发，回前台后只接续一次。
    func testBoundInBackgroundResumesOnceOnReturn() async {
        let rig = await reachBinding()
        rig.background()
        rig.reply(to: Self.bind, TradeFixtures.ok(["status": "active"]))
        await settle()
        XCTAssertEqual(rig.requests.count, 1, "后台不进店")
        rig.foreground()
        await eventually("回前台没有接续") { rig.requests.count == 2 }
        rig.background()
        rig.foreground()
        await settle()
        XCTAssertEqual(rig.requests.count, 2, "同一份授权结果只用一次")
        rig.assertStayed("进店响应前")
    }

    /// 进过后台后要换授权地址（30104）：不自动再拉起授权，回来给【重试】。
    func testStateExpiredInBackgroundDoesNotRelaunch() async {
        let rig = await reachBinding()
        rig.background()
        rig.reply(to: Self.bind, TradeFixtures.fail(TaobaoAuthFlow.stateOrCredential))
        await eventually { rig.base.api.calls(TradeOperations.getUnionAuthUrl).count == 1 }
        rig.reply(to: TradeOperations.getUnionAuthUrl, TradeFixtures.ok(ProductShopFixtures.taobaoAuth()))
        await settle()
        rig.foreground()
        await eventually { rig.shop.state.dialog == .retry }
        XCTAssertEqual(rig.base.webCode.calls, 1)
        await rig.assertRetryOnly("30104")
        rig.assertStayed("30104")
    }

    /// 绑定在途时作废：迟到的成功不进店。
    func testInterruptedBindingDoesNotEnterShop() async {
        let cases: [(String, @MainActor (ProductShopRig) -> Void)] = [
            ("页面作废", { $0.shop.cancel() }),
            ("离开", { $0.shop.leave() }),
            ("换号", { $0.switchIdentity() }),
            ("退出登录", { $0.base.env.isLoggedIn = false }),
            ("换商品", { $0.world.product = ProductShopFixtures.product(key: "tb:other") }),
        ]
        for (why, interrupt) in cases {
            let rig = await reachBinding()
            interrupt(rig)
            rig.reply(to: Self.bind, TradeFixtures.ok(["status": "active"]))
            await settle()
            XCTAssertEqual(rig.requests.count, 1, why)
            XCTAssertFalse(rig.shop.state.blocksPurchase, why)
            rig.assertStayed(why)
            rig.assertNoPurchaseTrace(why, allowing: ProductShopRig.authOperations)
        }
    }
}
