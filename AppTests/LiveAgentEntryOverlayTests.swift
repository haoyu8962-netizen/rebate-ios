@testable import Couli
import Foundation
import Product
import Router
import Trade
import XCTest

/// R4：商品页自己的模态浮层盖着时，之前交给【问 AI】按钮的闭包不能切走页面。
/// 浮层都由真实购买、进店流程产生。切 Tab 会清栈，页面离开又会作废这次购买。
@MainActor
final class LiveAgentEntryOverlayTests: LiveAgentEntryCase {
    private static let authorization = "{\"auth_url\":\"https://oauth.taobao.com/authorize?view=wap\","
        + "\"state\":\"S1\",\"auth_methods\":[\"web_code\"]}"

    /// 购买请求回 30101（需要淘宝授权），其余照旧。
    private func requireAuthorization(_ scene: DetailRouteScene) {
        let script = scene.script
        let body = "{\"code\":30101,\"msg\":\"\",\"data\":\(Self.authorization),\"trace_id\":\"trace-auth\"}"
        AppStubProtocol.install { request in
            request.path.hasSuffix("/open") && !request.path.hasSuffix("/shop/open")
                ? .json(status: 400, body: body) : script.answer(request.path)
        }
    }

    /// 最短真实路径：同一轮事件里先后点中【购买】和【问 AI】，加载层还没来得及画出来。
    func testAskAITapInTheSameTurnAsBuyDoesNotLeaveTheDetail() async throws {
        let scene = try makeLiveScene()
        try await setAgent(true, scene)
        let (destination, page) = try scene.openDetail()
        let canvas = try mount(ProductDetailScreen(config: page))
        await assertEntry("product.askAI", shown: true, on: canvas, "前提：入口已显示")
        let elements = A11yTree.elements(canvas.root)
        let buy = try XCTUnwrap(elements.first { $0.id == "product.buy" })
        let ask = try XCTUnwrap(elements.first { $0.id == "product.askAI" })

        XCTAssertTrue(A11yTree.activate(buy), "前提：购买可点")
        XCTAssertEqual(page.purchase?.state.phase, .loading, "前提：购买已进入加载")
        _ = A11yTree.activate(ask)

        XCTAssertEqual(scene.router.path.map(\.id), [destination.id], "仍停在商品页")
        XCTAssertNotEqual(scene.router.tabRoot.route, "AgentChat", "不切到 AI 助手")
        XCTAssertEqual(page.purchase?.isLeft, false, "这次购买没有因切页作废")
    }

    func testOldTapIsInertWhilePurchaseIsLoadingAndWorksAfterCancel() async throws {
        let scene = try makeLiveScene()
        try await setAgent(true, scene)
        let (_, page) = try scene.openDetail()
        let old = page.onAskAI
        page.onBuyIntent(DetailRouteScene.card())
        let purchase = try XCTUnwrap(page.purchase)
        XCTAssertEqual(purchase.state.phase, .loading, "前提：购买加载层已显示")

        assertInert(old, scene, "购买加载中")

        purchase.cancelLoading(purchase.state.loadingTicket)
        XCTAssertEqual(purchase.state.phase, .idle, "前提：已取消加载")
        page.onAskAI()
        await assertAgentOpened(scene, key: "product_key", value: Self.productKey,
                                expected: .product(Self.productKey), "取消后点击")
    }

    func testOldTapIsInertWhileAuthorizationSheetIsUp() async throws {
        let scene = try makeLiveScene()
        try await setAgent(true, scene)
        requireAuthorization(scene)
        let (_, page) = try scene.openDetail()
        let old = page.onAskAI
        page.onBuyIntent(DetailRouteScene.card())
        let purchase = try XCTUnwrap(page.purchase)
        let sheet = PurchaseDialog.authSheet(platform: "taobao", busy: false)
        await authResetWait { purchase.state.dialog == sheet }
        XCTAssertEqual(purchase.state.dialog, sheet, "前提：授权说明已弹出")

        assertInert(old, scene, "授权说明盖着商品页")
        XCTAssertEqual(purchase.state.dialog, sheet, "授权说明仍在")
        XCTAssertFalse(purchase.isLeft, "这次购买没有因切页作废")
    }

    /// 进店与购买同为页面级模态（`AppTrade.sensitiveOverlay` 把两者一起算）。
    func testOldTapIsInertWhileShopIsOpening() async throws {
        let scene = try makeLiveScene()
        try await setAgent(true, scene)
        let (_, page) = try scene.openDetail()
        let old = page.onAskAI
        let shop = try XCTUnwrap(page.shop)
        shop.open()
        XCTAssertTrue(shop.state.blocksPurchase, "前提：进店加载层已显示")

        assertInert(old, scene, "进店加载中")
        XCTAssertTrue(shop.state.blocksPurchase, "进店没有因切页作废")
    }
}
