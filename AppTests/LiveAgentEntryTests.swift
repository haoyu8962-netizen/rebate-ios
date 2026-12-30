@testable import Couli
import Foundation
import Orders
import Product
import Router
import XCTest

/// R4 / BR-AI-12：AI 助手关闭时没有入口。详情页开着时开关变化要落到这一页，旧点击在执行时再核对一次。
@MainActor
final class LiveAgentEntryTests: LiveAgentEntryCase {
    private static let productEntry = "product.askAI"
    private static let orderEntry = "orderDetail.askAI"

    // MARK: - 商品详情

    func testOpenProductFollowsAgentSwitchAndReopensWithItsContext() async throws {
        let scene = try makeLiveScene()
        try await setAgent(true, scene)
        let (destination, page) = try scene.openDetail()
        let canvas = try mount(ProductDetailScreen(config: page))
        await assertEntry(Self.productEntry, shown: true, on: canvas, "前提：进页时开放")
        let loaded = requestCount("/v1/products/")
        let old = page.onAskAI

        try await setAgent(false, scene)
        XCTAssertFalse(page.showAgent, "关闭后这一页的入口状态要跟着变")
        await assertEntry(Self.productEntry, shown: false, on: canvas, "页面开着时关闭")
        assertInert(old, scene, "关闭前排队的点击")
        assertInert(page.onAskAI, scene, "关闭期间的点击")
        XCTAssertNotNil(A11yTree.node("product.buy", in: canvas.root), "商品内容和购买仍在")

        try await setAgent(true, scene)
        XCTAssertTrue(page.showAgent, "重新开放后同一页恢复")
        await assertEntry(Self.productEntry, shown: true, on: canvas, "重新开放")
        XCTAssertEqual(scene.router.path.map(\.id), [destination.id], "一直是同一页")
        XCTAssertEqual(page.controller.snapshot.phase, .content)
        XCTAssertEqual(requestCount("/v1/products/"), loaded, "没有靠重建页面、重新取商品来刷新入口")

        let entry = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == Self.productEntry })
        XCTAssertTrue(A11yTree.activate(entry), "重新开放后可点")
        await assertAgentOpened(scene, key: "product_key", value: Self.productKey,
                                expected: .product(Self.productKey), "重新开放后点击商品入口")
    }

    /// 包内示例写着开放，但没有本次身份的确认：先没有入口，确认后同一页出现。
    func testProductOpenedBeforeConfirmationGainsEntryOnTheSamePage() async throws {
        let scene = try makeLiveScene()
        let (_, page) = try scene.openDetail()
        let canvas = try mount(ProductDetailScreen(config: page))
        let loaded = await canvas.wait { $0.contains { $0.id == "product.buy" } }
        XCTAssertTrue(loaded, "前提：商品已显示")
        XCTAssertFalse(page.showAgent)
        await assertEntry(Self.productEntry, shown: false, on: canvas, "配置还没确认")
        assertInert(page.onAskAI, scene, "配置还没确认")
        try await setAgent(true, scene)
        XCTAssertTrue(page.showAgent)
        await assertEntry(Self.productEntry, shown: true, on: canvas, "配置确认开放")
    }

    func testProductTapIsInertWhileCoveredAndAfterLeaving() async throws {
        let scene = try makeLiveScene()
        try await setAgent(true, scene)
        let (_, page) = try scene.openDetail()
        let old = page.onAskAI
        let search = try scene.cover()
        assertInert(old, scene, "商品页被搜索页盖住")
        scene.router.close(search)
        page.onBack()
        XCTAssertTrue(scene.router.path.isEmpty, "前提：真正出栈")
        assertInert(old, scene, "商品页已离开")

        let (_, reopened) = try scene.openDetail()
        assertInert(old, scene, "同一商品重新打开后，上一页的点击")
        reopened.onAskAI()
        await assertAgentOpened(scene, key: "product_key", value: Self.productKey,
                                expected: .product(Self.productKey), "新页面自己的点击")
    }

    func testProductTapFromFormerAccountIsNotReused() async throws {
        let scene = try makeLiveScene()
        try await setAgent(true, scene)
        let (destination, page) = try scene.openDetail()
        let old = page.onAskAI
        try await switchToConfirmedUserB(scene) {
            XCTAssertFalse(page.showAgent, "新账号确认前没有入口")
            assertInert(old, scene, "刚换账号")
        }
        XCTAssertEqual(scene.router.path.map(\.id), [destination.id], "前提：商品页仍开着")
        assertInert(old, scene, "新账号已开放，上一账号的点击")
        XCTAssertTrue(page.showAgent, "新账号自己的入口")
        page.onAskAI()
        await assertAgentOpened(scene, key: "product_key", value: Self.productKey,
                                expected: .product(Self.productKey), "新账号自己的点击")
    }

    // MARK: - 订单详情

    func testOpenOrderFollowsAgentSwitchAndReopensWithItsContext() async throws {
        let scene = try makeLiveScene()
        try await setAgent(true, scene)
        let (destination, page) = try await openOrder(scene)
        let canvas = try mount(OrderDetailScreen(config: page))
        await assertEntry(Self.orderEntry, shown: true, on: canvas, "前提：进页时开放")
        let loaded = requestCount("/v1/orders/\(Self.orderId)")
        let old = try XCTUnwrap(page.onAskAI)

        try await setAgent(false, scene)
        XCTAssertFalse(page.showAgent, "关闭后这一页的入口状态要跟着变")
        await assertEntry(Self.orderEntry, shown: false, on: canvas, "页面开着时关闭")
        assertInert(old, scene, "关闭前排队的点击")
        assertInert({ page.onAskAI?() }, scene, "关闭期间的点击")
        XCTAssertNotNil(A11yTree.node("orderDetail.status", in: canvas.root), "订单内容仍在")

        try await setAgent(true, scene)
        XCTAssertTrue(page.showAgent, "重新开放后同一页恢复")
        await assertEntry(Self.orderEntry, shown: true, on: canvas, "重新开放")
        XCTAssertEqual(scene.router.path.map(\.id), [destination.id], "一直是同一页")
        XCTAssertTrue(scene.rig.fixture.orders.details[destination.id]?.controller === page.controller, "没有换执行器")
        XCTAssertEqual(requestCount("/v1/orders/\(Self.orderId)"), loaded, "没有靠重建页面、重新取订单来刷新入口")

        let entry = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == Self.orderEntry })
        XCTAssertTrue(A11yTree.activate(entry), "重新开放后可点")
        await assertAgentOpened(scene, key: "order_id", value: Self.orderId,
                                expected: .order(Self.orderId), "重新开放后点击订单入口")
    }

    func testOrderTapIsInertWhileCoveredAndAfterLeaving() async throws {
        let scene = try makeLiveScene()
        try await setAgent(true, scene)
        let (destination, page) = try await openOrder(scene)
        let old = try XCTUnwrap(page.onAskAI)
        let search = try scene.cover()
        assertInert(old, scene, "订单页被搜索页盖住")
        scene.router.close(search)
        scene.router.close(destination)
        XCTAssertTrue(scene.router.path.isEmpty, "前提：真正出栈")
        assertInert(old, scene, "订单页已离开")

        let (_, reopened) = try await openOrder(scene)
        assertInert(old, scene, "同一订单重新打开后，上一页的点击")
        try XCTUnwrap(reopened.onAskAI)()
        await assertAgentOpened(scene, key: "order_id", value: Self.orderId,
                                expected: .order(Self.orderId), "新页面自己的点击")
    }

    /// 换号时订单页会被移出导航栈；上一账号的订单号不能借旧点击带进新账号的对话。
    func testOrderTapFromFormerAccountIsNotReused() async throws {
        let scene = try makeLiveScene()
        try await setAgent(true, scene)
        let (_, page) = try await openOrder(scene)
        let old = try XCTUnwrap(page.onAskAI)
        try await switchToConfirmedUserB(scene) {
            XCTAssertFalse(scene.router.path.contains { $0.route == "OrderDetail" }, "前提：旧订单已移出")
            assertInert(old, scene, "刚换账号")
        }
        assertInert(old, scene, "新账号已开放，上一账号的点击")
    }
}
