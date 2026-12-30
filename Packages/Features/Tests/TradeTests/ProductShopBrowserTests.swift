import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// 京东未安装时【进店】走系统浏览器（BR-ATTR-27 细则「进店在未安装与降级时」）：先出「将通过浏览器打开」的提示，可取消；
/// 提示期间离开、换号、换商品都不再打开。
@MainActor
final class ProductShopBrowserTests: XCTestCase {
    private func jdRig() -> ProductShopRig {
        let rig = ProductShopRig(product: ProductShopFixtures.product(key: "jd:1", platform: "jd"))
        rig.base.ports.installedValue = TradeConstants.installedFalse
        return rig
    }

    /// 点一次并停在浏览器提示上，返回这次提示的票据。
    private func reachNotice(_ rig: ProductShopRig, nth: Int = 0) async -> UUID? {
        await rig.tap(expecting: nth + 1)
        rig.reply(nth, ProductShopFixtures.jump(steps: [["type": "h5", "value": ProductShopFixtures.web]]))
        await eventually("没有停在浏览器提示") {
            rig.shop.state.dialog == .browser && rig.base.sleeper.waitingCount == 1
        }
        return rig.shop.state.ticket
    }

    private func endNotice(_ rig: ProductShopRig) async {
        rig.base.sleeper.fire(OpenPurchaseController.browserNoticeMillis)
        await settle()
    }

    /// 京东未安装：和购买一样走系统浏览器，提示停留到点才打开，只开一次。
    func testJdNotInstalledOpensBrowser() async {
        let rig = jdRig()
        _ = await reachNotice(rig)
        XCTAssertTrue(rig.shop.state.busy)
        XCTAssertEqual(rig.shop.state.platform, "jd")
        XCTAssertFalse(rig.shop.canTap)
        XCTAssertEqual(rig.base.sleeper.requested, [OpenPurchaseController.browserNoticeMillis])
        await settle()
        rig.assertStayed("提示还没到点")
        await rig.assertIgnored("提示期间再点") { rig.shop.open() }

        rig.base.sleeper.fire(OpenPurchaseController.browserNoticeMillis)
        await eventually("没有打开浏览器") { !rig.base.ports.browsed.isEmpty }
        await settle()
        XCTAssertEqual(rig.base.ports.browsed, [ProductShopFixtures.web])
        XCTAssertEqual(rig.base.ports.launched.map(\.1), [])
        XCTAssertEqual(rig.base.ports.copied, [])
        XCTAssertFalse(rig.shop.state.busy)
        XCTAssertFalse(rig.prompted, "打开后收起提示")
        XCTAssertEqual(rig.requests.count, 1)
        rig.assertNoPurchaseTrace("京东未安装")
    }

    /// 取消就停：到点也不打开、不当成失败提示；旧【取消】碰不到下一次提示。
    func testCancelledNoticeNeverOpensBrowser() async {
        let rig = jdRig()
        let ticket = await reachNotice(rig)
        await rig.assertIgnored("提示上没有重试") { rig.shop.retry(ticket) }
        await rig.assertIgnored("提示上没有授权") { rig.shop.authorize(ticket) }
        await rig.assertIgnored("提示上没有客服") { rig.shop.contactService(ticket) }
        rig.shop.dismiss(ticket)
        XCTAssertFalse(rig.shop.state.busy)
        await endNotice(rig)
        rig.assertStayed("取消后")
        XCTAssertFalse(rig.prompted, "取消不是失败")
        XCTAssertTrue(rig.shop.canTap)

        let next = await reachNotice(rig, nth: 1)
        XCTAssertNotEqual(next, ticket)
        await rig.assertIgnored("旧【取消】") { rig.shop.dismiss(ticket) }
        await endNotice(rig)
        XCTAssertEqual(rig.base.ports.browsed, [ProductShopFixtures.web], "新的一次照常打开")
        rig.assertNoPurchaseTrace("取消后再点")
    }

    /// 提示期间进后台、被盖住、离开、换号、换商品：到点不打开，恢复原状后也不补开。
    func testInterruptedNoticeNeverOpensBrowser() async {
        let cases: [(String, @MainActor (ProductShopRig) -> Void)] = [
            ("进后台", { $0.background() }),
            ("后台来回", { $0.background()
                $0.foreground()
            }),
            ("被盖住", { $0.world.visible = false }),
            ("页面作废", { $0.shop.cancel() }),
            ("离开", { $0.shop.leave() }),
            ("换号", { $0.switchIdentity() }),
            ("换商品", { $0.world.product = ProductShopFixtures.product(key: "jd:2", platform: "jd") }),
        ]
        for (why, interrupt) in cases {
            let rig = jdRig()
            _ = await reachNotice(rig)
            interrupt(rig)
            await endNotice(rig)
            rig.assertStayed(why)
            XCTAssertFalse(rig.shop.state.busy, why)
            XCTAssertNil(rig.shop.state.dialog, why)
            rig.world.visible = true
            rig.foreground()
            await endNotice(rig)
            rig.assertStayed("\(why)，恢复后")
            XCTAssertEqual(rig.requests.count, 1, "\(why)：不自动重发")
            rig.assertNoPurchaseTrace(why)
        }
    }

    /// 浏览器没打开：只提示，不重试、不改走别处。
    func testBrowserFailureOnlyPrompts() async {
        let rig = jdRig()
        rig.base.ports.browserResult = false
        _ = await reachNotice(rig)
        await endNotice(rig)
        XCTAssertEqual(rig.base.ports.browsed, [ProductShopFixtures.web], "只试一次")
        XCTAssertEqual(rig.base.ports.launched.map(\.1), [])
        XCTAssertEqual(rig.shop.state.toast?.key, "error.30146")
        XCTAssertNil(rig.shop.state.dialog)
        XCTAssertFalse(rig.shop.state.busy)
        XCTAssertEqual(rig.requests.count, 1)
        rig.assertNoPurchaseTrace("浏览器失败")
    }
}
