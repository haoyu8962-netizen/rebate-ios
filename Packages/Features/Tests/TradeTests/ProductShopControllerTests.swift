import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// 商品详情【进店】（BR-PRICE-21 细则「进店」、BR-ID-18 / BR-ATTR-21 / BR-ATTR-27 的进店例外、契约 openProductShop）：
/// 只看对外效果——发了什么请求、有没有离开 App、留下什么提示。
@MainActor
final class ProductShopControllerTests: XCTestCase {
    // MARK: 能不能点

    func testOnlyShopEntryTrueWithNameIsAvailable() async {
        let ready = ProductShopRig()
        XCTAssertTrue(ready.shop.available)
        XCTAssertTrue(ready.shop.canTap)

        let blocked: [(String, TradeObject?)] = [
            ("没有商品", nil),
            ("列表卡没有进店字段", TradeFixtures.card()),
            ("shop_entry=false", ProductShopFixtures.product(changes: ["shop_entry": false])),
            ("shop_entry=null", ProductShopFixtures.product(changes: ["shop_entry": NSNull()])),
            ("shop_entry 不是布尔", ProductShopFixtures.product(changes: ["shop_entry": "true"])),
            ("店名为 null", ProductShopFixtures.product(changes: ["shop_name": NSNull()])),
            ("店名为空", ProductShopFixtures.product(changes: ["shop_name": ""])),
        ]
        for (why, product) in blocked {
            let rig = ProductShopRig(product: product)
            XCTAssertFalse(rig.shop.available, why)
            XCTAssertFalse(rig.shop.canTap, why)
            rig.shop.open()
            await settle()
            XCTAssertEqual(rig.requests.count, 0, "\(why)：零请求")
            rig.assertStayed(why)
        }
    }

    /// 已下架不显示店铺入口（app-product-detail §2 底栏）；转链暂停转不了就不进店（BR-PRICE-21，X-44）。
    func testOffShelfOrSuspendedPlatformSendsNothing() async {
        let offShelf = ProductShopRig(product: ProductShopFixtures.product(changes: ["availability": "off_shelf"]))
        offShelf.shop.open()
        await settle()
        XCTAssertEqual(offShelf.requests.count, 0, "已下架")

        for status in [TradeConstants.notLaunched, TradeConstants.maintenance] {
            let rig = ProductShopRig()
            rig.base.env.statuses["taobao"] = status
            rig.shop.open()
            await settle()
            XCTAssertEqual(rig.requests.count, 0, status)
            rig.assertStayed(status)
        }
    }

    /// 被别的页面盖住、在后台、已离开时点不动。
    func testTapNeedsVisibleForegroundPage() async {
        let covered = ProductShopRig()
        covered.world.visible = false
        let background = ProductShopRig()
        background.shop.setForeground(false)
        let left = ProductShopRig()
        left.shop.leave()
        for (why, rig) in [("被盖住", covered), ("后台", background), ("已离开", left)] {
            rig.shop.open()
            await settle()
            XCTAssertEqual(rig.requests.count, 0, why)
            rig.assertStayed(why)
        }
    }

    // MARK: 请求与成功外跳

    func testSuccessPostsOnlyShopOpenAndJumpsOnce() async {
        let rig = ProductShopRig()
        await rig.tap()
        XCTAssertTrue(rig.shop.state.busy)
        XCTAssertFalse(rig.shop.canTap)
        rig.assertStayed("响应到达前")

        let call = rig.requests[0]
        XCTAssertEqual(call.pathParams, ["product_key": "tb:milk"])
        XCTAssertNil(call.query)
        XCTAssertFalse((call.idempotencyKey ?? "").isEmpty, "带幂等键")
        XCTAssertEqual(
            TradeFixtures.body(call) as NSDictionary,
            ["platform": "taobao", "item_ref": "ref-tb:milk", "installed": "true"] as NSDictionary
        )
        XCTAssertEqual(rig.base.api.expected(ProductShopRig.operation), [rig.world.owner], "带发起时固定的请求归属")

        rig.reply(0, ProductShopFixtures.jump())
        await eventually { rig.exits == 1 }
        await settle()
        XCTAssertEqual(rig.base.ports.launched.map(\.0), ["universal_link"])
        XCTAssertEqual(rig.base.ports.launched.map(\.1), [ProductShopFixtures.link], "原样执行服务端的链接")
        XCTAssertEqual(rig.base.ports.browsed, [])
        XCTAssertEqual(rig.requests.count, 1)
        XCTAssertFalse(rig.shop.state.busy)
        XCTAssertFalse(rig.prompted, "进店不加提示")
        rig.assertNoPurchaseTrace("进店成功")
    }

    /// item_ref 可选：没有就不带这个字段（契约最短 1 字符，不能发 null 或空串）；installed 照实传。
    func testBodyOmitsMissingItemRefAndPassesInstalled() async {
        for installed in ["true", "false", "unknown"] {
            var product = ProductShopFixtures.product(key: "jd:1", platform: "jd")
            product["item_ref"] = nil
            let rig = ProductShopRig(product: product)
            rig.base.ports.installedValue = installed
            await rig.tap()
            XCTAssertEqual(
                TradeFixtures.body(rig.requests[0]) as NSDictionary,
                ["platform": "jd", "installed": installed] as NSDictionary
            )
            XCTAssertEqual(rig.requests[0].pathParams, ["product_key": "jd:1"])
        }
    }

    func testRapidTapsSendOneRequestAndJumpOnce() async {
        let rig = ProductShopRig()
        rig.shop.open()
        rig.shop.open()
        await rig.tap()
        rig.shop.open()
        await settle()
        XCTAssertEqual(rig.requests.count, 1)
        rig.reply(0, ProductShopFixtures.jump())
        await settle()
        XCTAssertEqual(rig.exits, 1)
        XCTAssertEqual(rig.requests.count, 1)
    }

    /// 上一次完成后再点是新请求、新键。
    func testNextTapUsesNewKey() async {
        let rig = ProductShopRig()
        await rig.tapAndReply(ProductShopFixtures.jump())
        await rig.tap(expecting: 2)
        let keys = rig.requests.compactMap(\.idempotencyKey)
        XCTAssertEqual(Set(keys).count, 2, "两次点击两个键：\(keys)")
    }

    /// 过期或缺 jump 的方案不执行，也不改跳别处。
    func testUnusablePlanDoesNotJump() async {
        let plans: [(String, ApiResult)] = [
            ("已过期", ProductShopFixtures.jump(expireAt: "2020-01-01T00:00:00+08:00")),
            ("缺 jump", TradeFixtures.ok([:])),
        ]
        for (why, result) in plans {
            let rig = ProductShopRig()
            await rig.tapAndReply(result)
            rig.assertStayed(why)
            XCTAssertFalse(rig.shop.state.busy, why)
            XCTAssertEqual(rig.requests.count, 1, "\(why)：不自动重发")
            rig.assertNoPurchaseTrace(why)
        }
    }

    // MARK: 安装状态（BR-ATTR-27 细则「进店在未安装与降级时」）

    /// 淘宝未安装：留在本页只提示；即使方案里有 H5 兜底也不打开。
    func testTaobaoNotInstalledStaysWithPrompt() async {
        let rig = ProductShopRig()
        rig.base.ports.installedValue = TradeConstants.installedFalse
        rig.base.ports.launchResults = []
        rig.base.api.auto = { call in
            call.operationId == ProductShopRig.operation ? ProductShopFixtures.jump(steps: [
                ["type": "universal_link", "value": ProductShopFixtures.link],
                ["type": "h5", "value": ProductShopFixtures.web],
            ]) : nil
        }
        rig.shop.open()
        await eventually("没有安装提示") {
            rig.base.sleeper.fire(OpenPurchaseController.browserNoticeMillis)
            return rig.prompted
        }
        await settle()
        XCTAssertEqual(rig.shop.state.toast?.key, "trade.not_installed", "与购买底栏同一句安装提示")
        XCTAssertNil(rig.shop.state.dialog)
        rig.assertStayed("淘宝未安装")
        rig.assertNoPurchaseTrace("淘宝未安装")
    }
}
