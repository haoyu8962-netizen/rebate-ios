@testable import Couli
import Foundation
@testable import Product
import Router
import Trade
import XCTest

/// 客服与进店经真实 `AppSearch.productPage`、AppTrade 前后台信号与 Router 栈的接线。
/// 请求内容、授权分支与跳转步骤见 TradeTests/ProductShop*，这里只看哪个页面、什么时候有效。
@MainActor
final class ProductShopRouteGuardTests: ProductDetailRouteCase {
    private static let authorization = "{\"auth_url\":\"https://oauth.taobao.com/authorize?view=wap\","
        + "\"state\":\"S1\",\"auth_methods\":[\"web_code\"]}"

    /// 打开详情并点一次【进店】，请求挂在路上。
    private func shopInFlight(_ scene: DetailRouteScene) async throws -> (ProductPageConfig, ProductShopController) {
        let (_, page) = try scene.openDetail()
        let shop = try XCTUnwrap(page.shop, "接了购买的详情必有进店执行器")
        XCTAssertTrue(shop.canTap, "前提：可进店")
        shop.open()
        XCTAssertTrue(shop.state.busy)
        await authResetWait { scene.shopRequests.count == 1 }
        XCTAssertEqual(scene.shopRequests.count, 1, "前提：进店请求已发出")
        return (page, shop)
    }

    /// 这次进店已作废：界面复位、在途请求取消，之后没有新请求。
    private func assertCancelled(
        _ scene: DetailRouteScene, _ page: ProductPageConfig, _ why: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        XCTAssertEqual(page.shop?.state.blocksPurchase, false, "\(why)：立即复位", file: file, line: line)
        await authResetWait { AppStubProtocol.wasCancelled }
        XCTAssertTrue(AppStubProtocol.wasCancelled, "\(why)：在途请求取消", file: file, line: line)
        await authResetDrain()
        XCTAssertEqual(page.shop?.state.blocksPurchase, false, "\(why)：迟到结果不弹层", file: file, line: line)
        XCTAssertNil(page.shop?.state.toast, "\(why)：不补提示", file: file, line: line)
        XCTAssertEqual(scene.shopRequests.count, 1, "\(why)：不自动重发", file: file, line: line)
        assertNoPurchaseOrShare(scene, page, why, file: file, line: line)
    }

    /// 回到详情后不会自己继续，用户再点一次才发新请求、用新键。
    private func assertNeedsNewTap(
        _ scene: DetailRouteScene, _ page: ProductPageConfig, _ why: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        await authResetDrain()
        XCTAssertEqual(scene.shopRequests.count, 1, "\(why)：回来不自动继续", file: file, line: line)
        XCTAssertEqual(page.shop?.canTap, true, "\(why)：可以重新点", file: file, line: line)
        page.shop?.open()
        await authResetWait { scene.shopRequests.count == 2 }
        let keys = scene.shopRequests.map { $0.header("Idempotency-Key") }
        XCTAssertEqual(keys.count, 2, "\(why)：再点才有第二次", file: file, line: line)
        XCTAssertFalse(keys.contains(nil), "\(why)：都带幂等键", file: file, line: line)
        XCTAssertEqual(Set(keys).count, 2, "\(why)：新点击用新键", file: file, line: line)
        assertNoPurchaseOrShare(scene, page, why, file: file, line: line)
    }

    // MARK: - 客服

    func testContactOnlyWorksForTheDetailOnTop() throws {
        let scene = makeScene()
        let (first, page) = try scene.openDetail()
        let contact = try XCTUnwrap(page.onContact)
        contact()
        XCTAssertEqual(scene.contacts, ["ProductDetail"])
        _ = try scene.cover()
        contact()
        XCTAssertEqual(scene.contacts.count, 1, "被别的页面盖住")
        scene.router.path.removeLast()
        XCTAssertEqual(scene.router.path.last?.id, first.id)
        contact()
        XCTAssertEqual(scene.contacts.count, 2, "回到栈顶恢复")

        // 同一件商品再开一页：路由名和参数都相同，只有栈顶那一个目的地有效。
        let (second, top) = try scene.openDetail()
        XCTAssertNotEqual(second.id, first.id)
        contact()
        XCTAssertEqual(scene.contacts.count, 2, "下层同款详情不触发")
        try XCTUnwrap(top.onContact)()
        XCTAssertEqual(scene.contacts.count, 3)
        scene.router.path.removeAll()
        contact()
        top.onContact?()
        XCTAssertEqual(scene.contacts.count, 3, "离开后的旧按钮不触发")
        assertNoPurchaseOrShare(scene, page, "联系客服")
    }

    func testDetailWithoutCustomerServiceHasNoContactAction() throws {
        let scene = makeScene(contact: false)
        let (_, page) = try scene.openDetail()
        XCTAssertNil(page.onContact, "没接统一客服就没有入口")
        XCTAssertNotNil(page.shop, "进店不依赖客服")
    }

    func testBlockedShopOffersContactOnceAndNotAfterBeingCovered() async throws {
        let scene = makeScene()
        scene.script.setShop(.reply(code: 30153, data: "{}"))
        let (_, page) = try scene.openDetail()
        let shop = try XCTUnwrap(page.shop)
        shop.open()
        await authResetWait { shop.state.dialog == .contact }
        XCTAssertEqual(shop.state.dialog, .contact)
        let stale = shop.state.ticket
        _ = try scene.cover()
        XCTAssertNil(shop.state.dialog, "被盖住即收起")
        shop.contactService(stale)
        XCTAssertEqual(scene.contacts, [])
        scene.router.path.removeLast()
        shop.contactService(stale)
        XCTAssertEqual(scene.contacts, [], "旧弹窗的按钮回来后也无效")

        shop.open()
        await authResetWait { shop.state.dialog == .contact }
        let ticket = shop.state.ticket
        shop.contactService(ticket)
        shop.contactService(ticket)
        XCTAssertEqual(scene.contacts, ["ProductDetail"], "进店弹窗与页面共用同一客服出口，只触发一次")
        assertNoPurchaseOrShare(scene, page, "店铺受限")
    }

    // MARK: - 进店作废

    func testCoveringTheDetailCancelsShopOpening() async throws {
        let scene = makeScene()
        let (page, shop) = try await shopInFlight(scene)
        _ = try scene.cover()
        await assertCancelled(scene, page, "被覆盖")
        XCTAssertFalse(shop.canTap, "下层页面不能进店")
        shop.open()
        await authResetDrain()
        XCTAssertEqual(scene.shopRequests.count, 1, "下层页面的点击不发请求")
        scene.router.path.removeLast()
        await assertNeedsNewTap(scene, page, "被覆盖后返回")
    }

    func testBackgroundCancelsShopOpening() async throws {
        let scene = makeScene()
        let (page, _) = try await shopInFlight(scene)
        scene.trade.sceneChanged(active: false)
        await assertCancelled(scene, page, "进后台")
        XCTAssertEqual(page.shop?.canTap, false)
        scene.trade.sceneChanged(active: true)
        await assertNeedsNewTap(scene, page, "回前台")
    }

    func testLeavingTheDetailCancelsShopForGood() async throws {
        let scene = makeScene()
        let (page, shop) = try await shopInFlight(scene)
        page.onBack()
        XCTAssertTrue(scene.router.path.isEmpty, "前提：真正出栈")
        await assertCancelled(scene, page, "退出详情")
        XCTAssertFalse(shop.available, "出栈后不再可用")
        // 重新打开同款是新页面，旧执行器不会因此复活。
        let (_, reopened) = try scene.openDetail()
        shop.open()
        await authResetDrain()
        XCTAssertEqual(scene.shopRequests.count, 1)
        XCTAssertEqual(reopened.shop?.canTap, true)
        XCTAssertFalse(reopened.shop === shop)
    }

    func testAnotherProductSheetCancelsShopAndBlocksBothActions() async throws {
        let scene = makeScene()
        let (page, shop) = try await shopInFlight(scene)
        page.setPresented(.gallery, true)
        await assertCancelled(scene, page, "打开其他商品弹层")
        shop.open()
        page.onBuyIntent(DetailRouteScene.card())
        await authResetDrain()
        XCTAssertEqual(scene.shopRequests.count, 1, "弹层盖着时不能进店")
        assertNoPurchaseOrShare(scene, page, "弹层盖着时点购买")
        page.setPresented(.gallery, false)
        await assertNeedsNewTap(scene, page, "弹层关闭")
    }

    /// 反馈半屏随换号移除：旧半屏不能一直挡住新账号，它迟到的关闭也不能解除另一个弹层的遮挡。
    func testAccountSwitchReleasesTheOldFeedbackSheetButNotAnotherSheet() async throws {
        let scene = makeScene()
        try await scene.deliver(["product_feedback": true])
        let (_, page) = try scene.openDetail()
        let shop = try XCTUnwrap(page.shop)
        let old = try XCTUnwrap(page.feedback)
        old.open(DetailRouteScene.card())
        page.setPresented(.feedback(ObjectIdentifier(old)), true)
        XCTAssertFalse(shop.canTap, "前提：反馈盖着")
        try scene.switchToUserB()
        XCTAssertFalse(page.presentingProductSheet, "旧账号的半屏不再占着页面")
        XCTAssertTrue(shop.canTap, "新账号可以进店")
        page.setPresented(.gallery, true)
        page.setPresented(.feedback(ObjectIdentifier(old)), false)
        XCTAssertTrue(page.presentingProductSheet, "旧半屏迟到的关闭不影响图廊")
        XCTAssertFalse(shop.canTap)
        shop.open()
        page.onBuyIntent(DetailRouteScene.card())
        await authResetDrain()
        XCTAssertEqual(scene.shopRequests.count, 0)
        assertNoPurchaseOrShare(scene, page, "图廊盖着")
    }

    func testOpenFeedbackFormBlocksShopUntilClosed() async throws {
        let scene = makeScene()
        try await scene.deliver(["product_feedback": true])
        let (_, page) = try scene.openDetail()
        let shop = try XCTUnwrap(page.shop)
        let feedback = try XCTUnwrap(page.feedback)
        XCTAssertTrue(shop.canTap)
        feedback.open(DetailRouteScene.card())
        XCTAssertFalse(shop.canTap, "反馈半屏打开")
        shop.open()
        await authResetDrain()
        XCTAssertEqual(scene.shopRequests.count, 0)
        feedback.close()
        XCTAssertTrue(shop.canTap, "关闭后恢复")
        assertNoPurchaseOrShare(scene, page, "反馈")
    }

    func testSwitchingAccountDropsShopOpeningAndTheNextTapUsesTheNewAccount() async throws {
        let scene = makeScene()
        let (page, _) = try await shopInFlight(scene)
        try scene.switchToUserB()
        await assertCancelled(scene, page, "换号")
        await assertNeedsNewTap(scene, page, "换号后")
        XCTAssertEqual(scene.shopRequests.last?.header("Authorization")?.hasSuffix("at-b"), true)
    }

    // MARK: - 授权等待与购买互斥

    /// 外部授权允许短暂进后台；后台期间详情又被别的页面盖住，就连授权一起作废，回来也不续。
    func testAuthorizationSurvivesBackgroundButNotBeingCoveredThere() async throws {
        let probe = try AuthSystemSessionProbe.installed(for: self)
        let scene = makeScene()
        probe.beforeRestore { scene.router.path.removeAll() }
        addTeardownBlock { @MainActor in UserDefaultsWebCodeAttempts().clear() }
        scene.script.setShop(.reply(code: 30101, data: Self.authorization))
        let (_, page) = try scene.openDetail()
        let shop = try XCTUnwrap(page.shop)
        shop.open()
        await authResetWait { shop.state.dialog == .authorize(30101) }
        XCTAssertEqual(shop.state.dialog, .authorize(30101), "前提：授权说明已弹出")
        shop.authorize(shop.state.ticket)
        await authResetWait { probe.starts == 1 }
        XCTAssertEqual(probe.starts, 1, "前提：系统授权已启动")
        scene.trade.sceneChanged(active: false)
        await authResetDrain()
        XCTAssertEqual(probe.cancels(), 0, "只是进后台：授权保留")
        _ = try scene.cover()
        await authResetWait { probe.cancels() == 1 }
        XCTAssertEqual(probe.cancels(), 1, "后台期间被盖住：授权收掉")
        XCTAssertFalse(shop.state.blocksPurchase)
        scene.router.path.removeLast()
        scene.trade.sceneChanged(active: true)
        await authResetDrain()
        XCTAssertEqual(probe.starts, 1, "回来不再拉起授权")
        XCTAssertEqual(scene.shopRequests.count, 1, "回来不自动进店")
        XCTAssertEqual(AuthResetStub.binds, 0, "不绑定")
        assertNoPurchaseOrShare(scene, page, "授权作废")
    }

    func testShopInProgressBlocksBuyingAndNeverFallsBackToIt() async throws {
        let scene = makeScene()
        let (page, shop) = try await shopInFlight(scene)
        page.onBuyIntent(DetailRouteScene.card())
        await authResetDrain()
        assertNoPurchaseOrShare(scene, page, "进店中点购买")
        XCTAssertTrue(shop.state.busy, "进店不受影响")
        // 作废进店之后，那次被挡下的购买也不补发。
        shop.cancel()
        await authResetDrain()
        assertNoPurchaseOrShare(scene, page, "进店取消后")

        scene.script.setShop(.reply(code: 30146, data: "{}"))
        shop.open()
        await authResetWait { shop.state.toast != nil }
        XCTAssertEqual(shop.state.toast?.key, "error.30146")
        await authResetDrain()
        assertNoPurchaseOrShare(scene, page, "进店失败")

        page.onBuyIntent(DetailRouteScene.card())
        await authResetWait { !scene.buyRequests.isEmpty }
        XCTAssertEqual(scene.buyRequests.count, 1, "用户再点购买才发购买请求")
    }
}
