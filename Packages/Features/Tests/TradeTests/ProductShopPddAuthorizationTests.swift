import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// 【进店】的拼多多授权（BR-ID-18 进店例外、BR-ID-22）：从拼多多回来由服务端确认已授权才重发进店；查询失败先重查；
/// 期间换号、换商品、离开都作废。
@MainActor
final class ProductShopPddAuthorizationTests: XCTestCase {
    private static let list = TradeOperations.listUnionBindings

    /// 拼多多：点【去授权】、拉起拼多多并进了后台。
    private func reachPddAway() async -> ProductShopRig {
        let rig = ProductShopRig(product: ProductShopFixtures.product(key: "pdd:1", platform: "pdd"))
        let ticket = await rig.reachSheet(code: 30111)
        rig.base.ports.onLaunch = { [weak rig] in rig?.background() }
        rig.shop.authorize(ticket)
        await eventually("没有拉起授权") { rig.base.ports.launched.count == 1 }
        rig.base.ports.onLaunch = nil
        await settle()
        return rig
    }

    private func bindings(_ status: String, platform: String = "pdd") -> ApiResult {
        TradeFixtures.ok(["items": [["platform": platform, "status": status]]])
    }

    /// 从拼多多回来才查绑定；确认已授权后重发一次进店。
    func testPddChecksBindingOnlyAfterReturn() async {
        let rig = await reachPddAway()
        XCTAssertEqual(rig.base.ports.launched.map(\.1), [ProductShopFixtures.pddAuthLink])
        XCTAssertEqual(rig.base.api.calls(Self.list).count, 0, "没回来不查")
        rig.foreground()
        await eventually("回来没有查绑定") { rig.base.api.calls(Self.list).count == 1 }
        XCTAssertEqual(rig.requests.count, 1, "确认前不进店")
        XCTAssertEqual(rig.base.api.expected(Self.list), [rig.world.owner])
        rig.reply(to: Self.list, bindings("active"))
        await eventually { rig.requests.count == 2 }
        XCTAssertEqual(Set(rig.requests.compactMap(\.idempotencyKey)).count, 2)
        rig.reply(1, ProductShopFixtures.jump())
        await settle()
        XCTAssertEqual(
            rig.base.ports.launched.map(\.1), [ProductShopFixtures.pddAuthLink, ProductShopFixtures.link]
        )
        XCTAssertEqual(rig.base.api.calls(Self.list).count, 1)
        rig.assertNoPurchaseTrace("拼多多授权后进店", allowing: ProductShopRig.authOperations)
    }

    /// 回来后没有本平台的有效绑定：只给【重试】；已停用只给【联系客服】。
    func testPddUnconfirmedBindingDoesNotEnterShop() async {
        let results: [(String, ApiResult)] = [
            ("还没生效", bindings("pending_auth")), ("没有记录", TradeFixtures.ok(["items": [TradeObject]()])),
            ("只有别的平台", bindings("active", platform: "taobao")),
        ]
        for (why, result) in results {
            let rig = await reachPddAway()
            rig.foreground()
            await eventually { rig.base.api.calls(Self.list).count == 1 }
            rig.reply(to: Self.list, result)
            await eventually(why) { rig.shop.state.dialog == .retry }
            await rig.assertRetryOnly(why)
            XCTAssertEqual(rig.exits, 1, "\(why)：只有授权那次外跳")
        }
        let rig = await reachPddAway()
        rig.foreground()
        await eventually { rig.base.api.calls(Self.list).count == 1 }
        rig.reply(to: Self.list, bindings("blocked"))
        await eventually { rig.shop.state.dialog == .contact }
        XCTAssertEqual(rig.shop.state.messageKey, "error.30153")
        XCTAssertEqual(rig.requests.count, 1)
        XCTAssertEqual(rig.exits, 1)
    }

    /// 查询没成功不等于没授权：【重试】先重查，确认后才进店。
    func testPddCheckFailureRetriesTheCheck() async {
        let rig = await reachPddAway()
        rig.foreground()
        await eventually { rig.base.api.calls(Self.list).count == 1 }
        rig.reply(
            to: Self.list,
            .transportFailure(kind: "timeout", httpStatus: nil, idempotencyKey: nil, pendingKeyUnknown: false)
        )
        await eventually { rig.shop.state.dialog == .retry }
        XCTAssertTrue(rig.shop.state.rechecking)
        await rig.assertRetryOnly("查询失败")
        let ticket = rig.shop.state.ticket
        rig.shop.retry(ticket)
        rig.shop.retry(ticket)
        await eventually { rig.base.api.calls(Self.list).count == 2 }
        await settle()
        XCTAssertEqual(rig.base.api.calls(Self.list).count, 2, "连点只重查一次")
        XCTAssertEqual(rig.requests.count, 1, "重查确认前不进店")
        rig.reply(to: Self.list, 1, bindings("active"))
        await eventually { rig.requests.count == 2 }
        XCTAssertEqual(rig.exits, 1, "没有再次拉起授权")
    }

    /// 授权没拉起来、或方案不是授权步骤：给【重试】，不查绑定、不复制口令。
    func testPddLaunchFailureOffersRetryOnly() async {
        let copy: TradeObject = ["type": "copy_tpwd", "value": "token"]
        let plans: [(String, TradeObject)] = [
            ("拉起失败", ProductShopFixtures.pddAuth()),
            ("不是授权步骤", ProductShopFixtures.pddAuth(steps: [copy])),
            ("缺授权方案", [:]),
        ]
        for (why, data) in plans {
            let rig = ProductShopRig(product: ProductShopFixtures.product(key: "pdd:1", platform: "pdd"))
            rig.base.ports.launchResults = [false]
            await rig.tapAndReply(TradeFixtures.fail(30111, data))
            XCTAssertEqual(rig.shop.state.dialog, .authorize(30111), why)
            rig.shop.authorize(rig.shop.state.ticket)
            await eventually(why) { rig.shop.state.dialog == .retry }
            await rig.assertRetryOnly(why)
            XCTAssertEqual(rig.base.ports.launched.count, why == "拉起失败" ? 1 : 0, why)
            XCTAssertEqual(rig.base.ports.copied, [], why)
            XCTAssertEqual(rig.base.api.calls(Self.list).count, 0, why)
        }
    }

    /// 在拼多多期间换号、换商品、离开：回来不查绑定、不进店。
    func testPddReturnAfterChangeIsDropped() async {
        let cases: [(String, @MainActor (ProductShopRig) -> Void)] = [
            ("换号", { $0.switchIdentity() }),
            ("换商品", { $0.world.product = ProductShopFixtures.product(key: "pdd:2", platform: "pdd") }),
            ("被别的页面盖住", { $0.shop.cancel() }),
            ("离开", { $0.shop.leave() }),
        ]
        for (why, change) in cases {
            let rig = await reachPddAway()
            change(rig)
            rig.foreground()
            await settle()
            XCTAssertEqual(rig.base.api.calls(Self.list).count, 0, why)
            XCTAssertEqual(rig.requests.count, 1, why)
            XCTAssertEqual(rig.exits, 1, "\(why)：只有授权那次外跳")
            XCTAssertFalse(rig.shop.state.blocksPurchase, why)
            rig.assertNoPurchaseTrace(why, allowing: ProductShopRig.authOperations)
        }
    }
}
