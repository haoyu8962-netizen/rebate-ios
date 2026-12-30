import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// 【进店】失败：30146 / 50303 只提示、30153 只联系客服、42901 限流、断网不重发；都没有降级与购买。
@MainActor
final class ProductShopFailureTests: XCTestCase {
    /// 30146 两种原因与 50303：同一句轻提示，留在本页，没有任何降级。
    func testCannotEnterShowsNoticeWithoutFallback() async {
        let failures: [(String, ApiResult)] = [
            ("30146 disabled", TradeFixtures.fail(30146, ["platform": "taobao", "reason": "shop_entry_disabled"])),
            ("30146 unavailable", TradeFixtures.fail(30146, ["platform": "taobao", "reason": "shop_unavailable"])),
            ("50303", TradeFixtures.fail(50303)),
        ]
        for (why, result) in failures {
            let rig = ProductShopRig()
            await rig.tapAndReply(result)
            XCTAssertEqual(rig.shop.state.toast?.key, "error.30146", why)
            XCTAssertNil(rig.shop.state.dialog, "\(why)：不弹窗，没有无返利按钮")
            XCTAssertFalse(rig.shop.state.busy, why)
            XCTAssertEqual(rig.requests.count, 1, "\(why)：不自动重发")
            XCTAssertTrue(rig.base.env.opened.isEmpty, "\(why)：不改去别的页面")
            rig.assertStayed(why)
            rig.assertNoPurchaseTrace(why)
        }
    }

    /// 转链失败后再点【进店】即重试。
    func testTapAgainAfterConversionFailureRetries() async {
        let rig = ProductShopRig()
        await rig.tapAndReply(TradeFixtures.fail(50303))
        XCTAssertTrue(rig.shop.canTap)
        await rig.tap(expecting: 2)
        rig.reply(1, ProductShopFixtures.jump())
        await settle()
        XCTAssertEqual(rig.exits, 1)
    }

    func testBlockedRebatePromptsWithoutBuying() async {
        let rig = ProductShopRig()
        await rig.tapAndReply(TradeFixtures.fail(30153))
        XCTAssertEqual(rig.shop.state.dialog, .contact, "给【联系客服】的弹窗")
        XCTAssertFalse(rig.shop.canTap, "弹窗在时不能再点")
        rig.assertStayed("30153")
        rig.assertNoPurchaseTrace("30153")
    }

    /// 30151 / 30153 的弹窗只有【联系客服】：是 `.contact` 而不是可重试、可授权的弹窗，拿当前票据调另外两个入口也不执行。
    func testBlockedRebateDialogOffersContactOnly() async {
        for code in [30151, 30153] {
            let rig = ProductShopRig()
            let world = rig.world
            rig.shop.onBlocked = { world.blockedPlatforms.append($0) }
            await rig.tapAndReply(TradeFixtures.fail(code))
            let state = rig.shop.state
            XCTAssertEqual(state.dialog, .contact, "\(code)")
            XCTAssertEqual(state.messageKey, "error.\(code)")
            XCTAssertEqual(state.platform, "taobao")
            XCTAssertNotNil(state.ticket)
            XCTAssertNil(state.toast, "\(code)：不另加提示")
            XCTAssertFalse(state.busy)
            XCTAssertFalse(state.rechecking)
            XCTAssertEqual(world.blockedPlatforms, code == 30153 ? ["taobao"] : [], "只有 30153 是平台停用")
            await rig.assertIgnored("\(code) 调重试") { rig.shop.retry(state.ticket) }
            await rig.assertIgnored("\(code) 调授权") { rig.shop.authorize(state.ticket) }
            XCTAssertEqual(rig.requests.count, 1, "\(code)：不重发")
            rig.assertStayed("\(code)")
            rig.assertNoPurchaseTrace("\(code)")
        }
    }

    /// 【联系客服】的票据只用一次；空票据、别的票据不算。
    func testContactTicketWorksOnce() async {
        let rig = ProductShopRig()
        let world = rig.world
        rig.shop.onContact = { world.contacts += 1 }
        await rig.tapAndReply(TradeFixtures.fail(30153))
        let ticket = rig.shop.state.ticket
        await rig.assertIgnored("空票据") { rig.shop.contactService(nil) }
        await rig.assertIgnored("别的票据") { rig.shop.contactService(UUID()) }
        XCTAssertEqual(world.contacts, 0)
        rig.shop.contactService(ticket)
        rig.shop.contactService(ticket)
        XCTAssertEqual(world.contacts, 1, "连点只进一次客服")
        XCTAssertNil(rig.shop.state.dialog)
        XCTAssertTrue(rig.base.env.opened.isEmpty, "已接统一客服就不再开帮助页")
        XCTAssertTrue(rig.shop.canTap)
        rig.assertNoPurchaseTrace("联系客服")
    }

    /// 没接统一客服时打开帮助页，也只开一次。
    func testContactFallsBackToHelpOnce() async {
        let rig = ProductShopRig()
        await rig.tapAndReply(TradeFixtures.fail(30153))
        let ticket = rig.shop.state.ticket
        rig.shop.contactService(ticket)
        rig.shop.contactService(ticket)
        XCTAssertEqual(rig.base.env.opened.map(\.0), [PurchaseRoutes.help])
        rig.assertStayed("帮助页")
    }

    /// 上一次弹窗的按钮碰不到下一次弹窗。
    func testOldTicketCannotTouchNextDialog() async {
        let rig = ProductShopRig()
        await rig.tapAndReply(TradeFixtures.fail(30153))
        let old = rig.shop.state.ticket
        rig.shop.dismiss(old)
        XCTAssertNil(rig.shop.state.dialog)
        await rig.tap(expecting: 2)
        rig.reply(1, TradeFixtures.fail(30153))
        await eventually { rig.shop.state.dialog == .contact }
        XCTAssertNotEqual(rig.shop.state.ticket, old)
        await rig.assertIgnored("旧【关闭】") { rig.shop.dismiss(old) }
        await rig.assertIgnored("旧【联系客服】") { rig.shop.contactService(old) }
        rig.shop.dismiss(rig.shop.state.ticket)
        XCTAssertNil(rig.shop.state.dialog, "新票据照常关闭")
    }

    /// 本机已知该平台停用时，不发请求就给同一个弹窗。
    func testKnownBlockedPlatformSendsNothing() async {
        let rig = ProductShopRig()
        rig.shop.isBlocked = { $0 == "taobao" }
        rig.shop.open()
        await settle()
        XCTAssertEqual(rig.shop.state.dialog, .contact)
        XCTAssertEqual(rig.shop.state.messageKey, "error.30153")
        XCTAssertEqual(rig.requests.count, 0)
        rig.assertStayed("已知停用")
        rig.assertNoPurchaseTrace("已知停用")
    }

    /// 42901：按 Retry-After 禁用；没给时长也要禁用（缺省 5 秒）。
    func testRateLimitDisablesEntry() async {
        for millis: Int64? in [60000, nil] {
            let rig = ProductShopRig()
            await rig.tapAndReply(TradeFixtures.fail(42901, disableMillis: millis))
            XCTAssertTrue(rig.shop.state.rateLimited)
            XCTAssertFalse(rig.shop.canTap)
            XCTAssertFalse(rig.shop.state.busy)
            rig.shop.open()
            await settle()
            XCTAssertEqual(rig.requests.count, 1, "限流期间零请求")
            rig.assertStayed("42901")
            rig.assertNoPurchaseTrace("42901")
        }
    }

    func testRateLimitExpires() async {
        let rig = ProductShopRig()
        await rig.tap()
        rig.reply(0, TradeFixtures.fail(42901, disableMillis: 300))
        await eventually("没有进入限流") { rig.shop.state.rateLimited }
        await eventually("限流没有到期") { !rig.shop.state.rateLimited && rig.shop.canTap }
        XCTAssertEqual(rig.requests.count, 1, "到期不自动重发")
        rig.assertStayed("限流到期")
    }

    func testTransportFailureDoesNotRetryOrJump() async {
        let rig = ProductShopRig()
        await rig.tapAndReply(
            .transportFailure(kind: "timeout", httpStatus: nil, idempotencyKey: nil, pendingKeyUnknown: false)
        )
        XCTAssertFalse(rig.shop.state.busy)
        XCTAssertNil(rig.shop.state.dialog)
        XCTAssertEqual(rig.shop.state.toast?.key, PurchaseTextKeys.network)
        XCTAssertEqual(rig.requests.count, 1)
        rig.assertStayed("断网")
        rig.assertNoPurchaseTrace("断网")
    }
}
