@testable import Couli
import DesignSystem
import Foundation
import Router
import SwiftUI
import UIKit
import XCTest

/// 本机假服务的应答：配置固定；取商品先直接回，之后可以改成挂起；open、进店一律挂起，等用例放行。
final class ProductModalScript: @unchecked Sendable {
    private let lock = NSLock()
    private var config = "{}"
    private var product: String?

    func setConfig(_ json: String) {
        lock.withLock { config = json }
    }

    /// nil = 之后的取商品请求挂起。
    func setProduct(_ json: String?) {
        lock.withLock { product = json }
    }

    /// 在网络线程执行，不能带主线程隔离。
    func answer(_ request: WalletStubProtocol.Recorded) -> WalletStubProtocol.Reply {
        if request.path.hasSuffix("/open") {
            return .hold
        }
        let (config, product) = lock.withLock { (config, product) }
        if request.path == "/v1/config" {
            return .envelope(code: 0, data: config, headers: [:])
        }
        guard ProductModalPage.isProduct(request) else {
            return .envelope(code: 0, data: "{}", headers: [:])
        }
        guard let product else { return .hold }
        return .envelope(code: 0, data: product, headers: [:])
    }

    func install() {
        let reply: @Sendable (WalletStubProtocol.Recorded) -> WalletStubProtocol.Reply = { [self] in answer($0) }
        WalletStubProtocol.install(reply)
    }
}

/// 真实组合的商品详情：AppNetwork + AppConfig + AppTrade + AppSearch + Router + 生产的 `ProductDetailRouteView`。
/// 只替换网络应答和图片。用例全程点界面，不读、不写页面配置里的弹层标记。
@MainActor
final class ProductModalPage {
    typealias Network = WalletStubProtocol
    typealias Card = [String: Any]
    nonisolated static let key = "tb:visual-milk"
    static let firstLink = "visual-link"
    static let freshLink = "reloaded-link"

    let app: OrdersAppFixture
    let trade: AppTrade
    let search: AppSearch
    let script = ProductModalScript()
    private(set) var destination: RouteDestination!
    private(set) var canvas: A11yCanvas!
    /// 统一客服出口收到的来源路由。
    private(set) var contacts: [String] = []

    init(suite: String, defaults: UserDefaults) {
        script.install()
        let fixture = OrdersAppFixture.make(
            suiteName: suite, defaults: defaults, configuration: WalletStubProtocol.configuration()
        )
        app = fixture
        let runner = fixture.runner
        trade = AppTrade(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            login: fixture.login, credentialsReadable: { runner.credentialsReadable }, track: { _, _ in }
        )
        search = AppSearch(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            trade: trade, restorationDefaults: defaults, credentialsReadable: { runner.credentialsReadable }
        )
        // 与 CouliApp 一致：客服出口在页面创建之前接上。
        trade.customerService = { [weak self] in self?.contacts.append($0) }
    }

    var router: Router {
        app.routing.router
    }

    // MARK: - 打开与关闭

    /// 打开反馈开关、进入详情，等商品内容出来。
    func open(_ card: Card, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await enableFeedback(file: file, line: line)
        script.setProduct(MeSamples.json(card))
        router.open(RouteRequest(
            route: "ProductDetail", values: ["platform": .string("taobao"), "product_key": .string(Self.key)],
            from: .inApp
        ))
        destination = try XCTUnwrap(router.path.last, file: file, line: line)
        XCTAssertEqual(destination.route, "ProductDetail", "前提：商品详情已打开", file: file, line: line)
        canvas = A11yCanvas(
            AnyView(ProductDetailRouteView(destination: destination).environmentObject(search)), height: 956
        )
        for id in ["product.buy", "product.contact", "product.feedback.entry", "product.shop.enter"] {
            try await element(id, file: file, line: line)
        }
    }

    private func enableFeedback(file: StaticString, line: UInt) async throws {
        let config = app.config
        let parsed = try JSONSerialization.jsonObject(with: Data(config.snapshotJson.utf8))
        var root = try XCTUnwrap(parsed as? Card, file: file, line: line)
        var features = root["features"] as? Card ?? [:]
        features["flags"] = ["product_feedback": true]
        root["features"] = features
        script.setConfig(MeSamples.json(root))
        let before = config.issuedFetchId
        config.startIfSettled(.settled)
        await authResetWait { config.appliedFetchId > before }
        XCTAssertGreaterThan(config.appliedFetchId, before, "前提：反馈开关已生效", file: file, line: line)
    }

    func close() async {
        canvas?.window.rootViewController?.dismiss(animated: false)
        canvas?.close()
        router.path.removeAll()
        for id in Network.heldIds {
            Network.release(id, with: .disconnect)
        }
        await authResetDrain()
    }

    // MARK: - 界面

    var presented: Bool {
        canvas.window.rootViewController?.presentedViewController != nil
    }

    var elements: [A11yNode] {
        A11yTree.elements(canvas.window)
    }

    func has(_ id: String) -> Bool {
        A11yTree.node(id, in: canvas.window) != nil
    }

    /// 等到读屏能停留、可用的元素。
    @discardableResult
    func element(_ id: String, file: StaticString = #filePath, line: UInt = #line) async throws -> A11yNode {
        func usable(_ node: A11yNode) -> Bool {
            node.id == id && node.isElement && !node.traits.contains(.notEnabled)
        }
        let found = await canvas.wait { $0.contains { usable($0) } }
        XCTAssertTrue(found, "读屏到不了 \(id)\n\(A11yTree.dump(elements))", file: file, line: line)
        return try XCTUnwrap(elements.first { usable($0) }, id, file: file, line: line)
    }

    func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let target = try await element(id, file: file, line: line)
        XCTAssertTrue(A11yTree.activate(target), "点不动 \(id)", file: file, line: line)
    }

    // MARK: - 请求

    /// getProduct（不含走势、反馈、进店等子路径）。
    nonisolated static func isProduct(_ request: Network.Recorded) -> Bool {
        request.method == "GET" && (request.path.removingPercentEncoding ?? request.path) == "/v1/products/" + key
    }

    var shops: [Network.Recorded] {
        Network.requests.filter { $0.path.hasSuffix("/shop/open") }
    }

    var purchases: [Network.Recorded] {
        Network.requests.filter { $0.path.hasSuffix("/open") && !$0.path.hasSuffix("/shop/open") }
    }

    /// 点购买，返回挂起的 open 请求编号。`link` 证明用的是哪一张卡。
    func buy(link: String, file: StaticString = #filePath, line: UInt = #line) async throws -> Int {
        let count = purchases.count
        try await tap("product.buy", file: file, line: line)
        await authResetWait { self.purchases.count > count && Network.heldIds.contains(self.purchases.last?.id ?? -1) }
        XCTAssertEqual(purchases.count, count + 1, "点购买应发出一次请求", file: file, line: line)
        let request = try XCTUnwrap(purchases.last, file: file, line: line)
        XCTAssertEqual(request.path, "/v1/links/\(link)/open", file: file, line: line)
        return request.id
    }

    /// 点购买得到 30144（商品信息失效）：不弹窗、不拦操作，页面在后台重取整卡。返回挂起的重取请求编号。
    func startReload(file: StaticString = #filePath, line: UInt = #line) async throws -> Int {
        let count = Network.requests.filter(Self.isProduct).count
        script.setProduct(nil)
        let purchase = try await buy(link: Self.firstLink, file: file, line: line)
        Network.release(purchase, with: .envelope(code: 30144, data: "{}", headers: [:]))
        func pending() -> Int? {
            Network.requests.filter(Self.isProduct).dropFirst(count).last { Network.heldIds.contains($0.id) }?.id
        }
        await authResetWait { pending() != nil }
        let request = try XCTUnwrap(pending(), "30144 后应重取商品", file: file, line: line)
        let idle = await canvas.wait { nodes in !nodes.contains { $0.id == "purchase.opening" } }
        XCTAssertTrue(idle, "前提：重取期间没有加载层，用户可以继续操作", file: file, line: line)
        return request
    }

    /// 重取的整卡到达，并留出界面提交与系统转场的时间。
    func deliver(_ card: Card, to request: Int, file: StaticString = #filePath, line: UInt = #line) async {
        XCTAssertTrue(Network.heldIds.contains(request), "前提：重取仍在途", file: file, line: line)
        Network.release(request, with: .envelope(code: 0, data: MeSamples.json(card), headers: [:]))
        await canvas.pump(1.2)
    }
}
