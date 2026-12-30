import AgentCore
@testable import Couli
import CouliNetwork
import Foundation
import Orders
import Product
import Router
import SwiftUI
import XCTest

/// R4 / BR-AI-12：详情页打开期间 AI 助手开关变化。真实 AppConfig 拉取与确认、AppSearch / AppOrders 组装，只换传输层。
@MainActor
class LiveAgentEntryCase: ProductDetailRouteCase {
    nonisolated static let orderId = "C"
    static let productKey = "tb:milk"

    /// 与 CouliApp 一样把登录会话接到配置上：换账号先收起，等新账号的配置确认。
    func makeLiveScene() throws -> DetailRouteScene {
        let scene = makeScene()
        let script = scene.script
        let order = OrderVisualData.envelope(try OrderVisualData.detail("detail_estimated"))
        AppStubProtocol.install { request in
            request.path == "/v1/orders/\(Self.orderId)" ? .json(status: 200, body: order)
                : script.answer(request.path)
        }
        OrderVisualImages.install()
        addTeardownBlock { OrderVisualImages.uninstall() }
        scene.rig.fixture.login.agentConfig = scene.rig.fixture.config
        return scene
    }

    /// 服务端下发开关并等 AppConfig 确认；不碰页面。
    func setAgent(
        _ enabled: Bool, _ scene: DetailRouteScene, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await scene.deliver(["agent.entry.visible": enabled], file: file, line: line)
        XCTAssertEqual(scene.rig.fixture.config.agentAccess.available, enabled, "前提：开关已确认", file: file, line: line)
    }

    /// 经真实路由与 `AppOrders.detailPage` 打开订单，等内容出来。
    func openOrder(_ scene: DetailRouteScene) async throws -> (RouteDestination, OrderDetailPageConfig) {
        scene.router.open(RouteRequest(
            route: "OrderDetail", values: ["order_id": .string(Self.orderId)], from: .inApp
        ))
        let destination = try XCTUnwrap(scene.router.path.last)
        XCTAssertEqual(destination.route, "OrderDetail", "前提：订单详情已打开")
        let page = scene.rig.fixture.orders.detailPage(destination)
        page.controller.start()
        await authResetWait { page.controller.snapshot.phase == .content }
        XCTAssertEqual(page.controller.snapshot.phase, .content, "前提：订单已显示")
        return (destination, page)
    }

    /// 换到 user-b，并等新账号自己的配置确认开放。
    func switchToConfirmedUserB(_ scene: DetailRouteScene, whileUnconfirmed check: () -> Void) async throws {
        try scene.switchToUserB()
        XCTAssertFalse(scene.rig.fixture.config.agentAccess.available, "前提：换号后先收起")
        check()
        await authResetWait { scene.rig.fixture.config.agentAccess.available }
        XCTAssertTrue(scene.rig.fixture.config.agentAccess.available, "前提：新账号的开关已确认")
    }

    func mount(_ page: some View) throws -> A11yCanvas {
        try A11yTree.enable(self)
        let canvas = A11yCanvas(AnyView(page), height: 1800)
        addTeardownBlock { @MainActor in canvas.close() }
        return canvas
    }

    // MARK: - 判据

    /// 同一个挂着的页面上，入口随开关出现或消失。
    func assertEntry(
        _ id: String, shown: Bool, on canvas: A11yCanvas, _ when: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        let met = await canvas.wait(3) { nodes in nodes.contains { $0.id == id } == shown }
        XCTAssertTrue(met, "\(when)：界面上的 \(id) 应\(shown ? "出现" : "消失")", file: file, line: line)
    }

    /// 旧点击什么都不做。`action` 是当时交给按钮的闭包，留住它等于一次已排队、还没执行的点按。
    func assertInert(
        _ action: () -> Void, _ scene: DetailRouteScene, _ when: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let router = scene.router
        let path = router.path.map(\.id)
        let root = router.tabRoot.id
        action()
        XCTAssertEqual(router.path.map(\.id), path, "\(when)：不改导航栈", file: file, line: line)
        XCTAssertEqual(router.tabRoot.id, root, "\(when)：不切到 AI 助手", file: file, line: line)
        XCTAssertNil(router.tabRoot.params["context"], "\(when)：不带出上下文", file: file, line: line)
        XCTAssertFalse(router.consentRequested, "\(when)：不弹同意请求", file: file, line: line)
    }

    /// 已进 AI 助手：带且只带这一条上下文；对话是空的，没有发出任何 AI 请求。
    func assertAgentOpened(
        _ scene: DetailRouteScene, key: String, value: String, expected: AgentContext, _ when: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        let router = scene.router
        XCTAssertEqual(router.lastDecision?.kind, .open, when, file: file, line: line)
        XCTAssertEqual(router.tabRoot.route, "AgentChat", when, file: file, line: line)
        XCTAssertEqual(router.tabRoot.params, ["context": .object([key: .string(value)])], when, file: file, line: line)
        XCTAssertTrue(router.path.isEmpty, "\(when)：切 Tab 后详情出栈", file: file, line: line)
        let client = scene.rig.fixture.network.client
        let chat = AppAgentSession().resolve(
            client: client, owner: client.currentOwnership(credentialsReadable: true),
            availability: scene.rig.fixture.config.agentAccess, entry: router.tabRoot
        )
        XCTAssertEqual(chat.context, expected, "\(when)：对话带上原上下文", file: file, line: line)
        XCTAssertEqual(chat.draft, "", "\(when)：不预填", file: file, line: line)
        XCTAssertTrue(chat.messages.isEmpty, "\(when)：没有消息", file: file, line: line)
        await authResetDrain()
        XCTAssertFalse(chat.sending, "\(when)：不自动发送", file: file, line: line)
        let sent = AppStubProtocol.requests.map(\.path).filter { $0.hasPrefix("/v1/agent") }
        XCTAssertEqual(sent, [], "\(when)：没有 AI 请求", file: file, line: line)
    }

    func requestCount(_ prefix: String) -> Int {
        AppStubProtocol.requests.filter { $0.path.hasPrefix(prefix) }.count
    }
}
