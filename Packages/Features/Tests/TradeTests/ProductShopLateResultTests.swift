import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// 【进店】响应迟到：离栈、后台、被覆盖、身份换代、换商品之后到达的成功都不外跳，也不补跳。
@MainActor
final class ProductShopLateResultTests: XCTestCase {
    func testLateSuccessAfterLeaveDoesNotJump() async {
        let rig = ProductShopRig()
        await rig.tap()
        rig.shop.leave()
        rig.reply(0, ProductShopFixtures.jump())
        await settle()
        rig.assertStayed("离栈")
        XCTAssertFalse(rig.prompted)
        XCTAssertFalse(rig.shop.canTap)
        rig.assertNoPurchaseTrace("离栈")
    }

    func testLateSuccessInBackgroundDoesNotJumpNowOrOnReturn() async {
        let rig = ProductShopRig()
        await rig.tap()
        rig.shop.setForeground(false)
        rig.reply(0, ProductShopFixtures.jump())
        await settle()
        rig.assertStayed("后台")
        rig.shop.setForeground(true)
        await settle()
        rig.assertStayed("回前台后不补跳")
        rig.assertNoPurchaseTrace("后台")
    }

    /// 进过后台就作废这次点击：先回前台、响应后到也不跳；用户再点照常。
    func testSuccessAfterRoundTripToBackgroundNeedsNewTap() async {
        let rig = ProductShopRig()
        await rig.tap()
        rig.shop.setForeground(false)
        rig.shop.setForeground(true)
        rig.reply(0, ProductShopFixtures.jump())
        await settle()
        rig.assertStayed("旧点击")
        XCTAssertTrue(rig.shop.canTap)
        await rig.tap(expecting: 2)
        rig.reply(1, ProductShopFixtures.jump())
        await settle()
        XCTAssertEqual(rig.exits, 1, "新点击照常外跳")
    }

    func testLateSuccessWhileCoveredDoesNotJump() async {
        let rig = ProductShopRig()
        await rig.tap()
        rig.world.visible = false
        rig.reply(0, ProductShopFixtures.jump())
        await settle()
        rig.assertStayed("被覆盖")
        rig.world.visible = true
        await settle()
        rig.assertStayed("露出后不补跳")
        rig.assertNoPurchaseTrace("被覆盖")
    }

    /// 身份换代：有没有收到会话通知都不跳，迟到的失败也不给新账号弹提示。
    func testLateResultAfterIdentityChangeIsDropped() async {
        for notified in [true, false] {
            for (why, result) in [("成功", ProductShopFixtures.jump()), ("30153", TradeFixtures.fail(30153))] {
                let rig = ProductShopRig()
                await rig.tap()
                rig.switchIdentity()
                if notified {
                    rig.shop.sessionChanged()
                }
                rig.reply(0, result)
                await settle()
                let name = "换号后迟到的\(why)，通知=\(notified)"
                rig.assertStayed(name)
                XCTAssertNil(rig.shop.state.dialog, name)
                XCTAssertNil(rig.shop.state.toast, name)
                XCTAssertFalse(rig.shop.state.busy, name)
                rig.assertNoPurchaseTrace(name)
            }
        }
    }

    /// 归属没变的会话通知（例如令牌刷新）不打断进店。
    func testSessionNoticeWithSameIdentityKeepsTheTap() async {
        let rig = ProductShopRig()
        await rig.tap()
        rig.shop.sessionChanged()
        rig.reply(0, ProductShopFixtures.jump())
        await settle()
        XCTAssertEqual(rig.exits, 1)
    }

    func testLateSuccessForAnotherProductDoesNotJump() async {
        let rig = ProductShopRig()
        await rig.tap()
        rig.world.product = ProductShopFixtures.product(key: "tb:other")
        rig.reply(0, ProductShopFixtures.jump())
        await settle()
        rig.assertStayed("页面已换商品")
    }

    /// 第一步失败时已进后台：后面的兜底步骤不再执行。
    func testBackgroundDuringJumpStopsFallbacks() async {
        let rig = ProductShopRig()
        rig.base.ports.launchResults = [false]
        rig.base.ports.onLaunch = { rig.shop.setForeground(false) }
        await rig.tap()
        rig.reply(0, ProductShopFixtures.jump(steps: [
            ["type": "universal_link", "value": ProductShopFixtures.link],
            ["type": "h5", "value": ProductShopFixtures.web],
        ]))
        await eventually { rig.base.ports.launched.count == 1 }
        await settle()
        rig.base.sleeper.fire(OpenPurchaseController.browserNoticeMillis)
        await settle()
        XCTAssertEqual(rig.base.ports.browsed, [])
        rig.base.ports.onLaunch = nil
    }
}
