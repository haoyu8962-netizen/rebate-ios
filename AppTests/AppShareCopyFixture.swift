import ClientCore
import Clipboard
import Combine
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import Generated
import Privacy
@testable import Product
import ProductSearch
import Router
import Trade
import Update
import Web
import WebKit
import XCTest

/// 只接入 AppClipboard 的系统端口。写入、去重与写入失败仍经过真实 ClipboardWriter。
@MainActor
final class ShareReceiptBoard: SystemClipboard {
    var values: [String] = []
    var onWrite: (() -> Void)?
    var statusChecks = 0
    var opens = 0
    var events: [ShareInteraction] = []
    var changeCount: Int {
        values.count
    }

    func detectLink(_ completion: @escaping @MainActor (Bool) -> Void) {
        XCTFail("分享复制不能读取或探测剪贴板")
        completion(false)
    }

    func write(_ text: String) {
        values.append(text)
        onWrite?()
    }
}

@MainActor
private final class ShareEnabledPlatform: PurchaseStatusSource {
    func purchaseStatus(platform: String) -> String? {
        platform == "taobao" ? "on" : nil
    }

    func observePurchaseStatus(_: @escaping @MainActor () -> Void) -> SearchObservation {
        SearchObservation {}
    }
}

/// 测试路由表仅开放 ProductShare。AppWeb 取自 AppRouting 的栈，按同一批目的地同步，保留真实返回和出栈清理。
@MainActor
final class ShareCopyScene {
    let app: MeAppFixture
    let checker: StubUpdateChecker
    let router: Router
    let share: AppShare
    let web: AppWeb
    let clipboard: AppClipboard
    let board = ShareReceiptBoard()
    private let navigation: AnyCancellable

    init(app: MeAppFixture, checker: StubUpdateChecker, directory: URL) throws {
        self.app = app
        self.checker = checker
        var routes = app.router.routes
        routes[AppShare.route] = try XCTUnwrap(routes[AppShare.route]).withSinceIOS("1.0.0")
        let router = Router(routes: routes, pendingStore: PendingActionStore(backend: MemoryPendingBackend())) {
            app.routing.guardState
        }
        self.router = router
        navigation = router.$path.sink { [weak target = app.router] path in
            MainActor.assumeIsolated { target?.path = path }
        }
        let privacy = app.routing.privacy
        let tracker = AppTracker(
            privacy: privacy, update: app.update, network: app.network, environmentReady: { false },
            credentialsReadable: { app.runner.credentialsReadable },
            file: ClientFile(name: "copy-tracker.json", baseDirectory: directory),
            withdrawalRegistry: app.withdrawal, environmentRegistry: app.environmentSwitch, sink: { _, _ in false }
        )
        var auth = TrustedWebAuthDependencies(dataStore: .nonPersistent(),
                                              pendingFile: directory.appendingPathComponent("copy-pending.json"))
        auth.clear = { _, _, _ in true }
        auth.makeStore = { .nonPersistent() }
        web = AppWeb(
            config: app.config, network: app.network, routing: app.routing, privacy: privacy, update: app.update,
            tracker: tracker, permissions: AppPermissions(file: ClientFile(
                name: "copy-permissions",
                baseDirectory: directory
            )),
            withdrawalRegistry: app.withdrawal, environmentRegistry: app.environmentSwitch, auth: auth
        )
        clipboard = AppClipboard(
            system: board, store: app.ledgerStore, api: FakeParseApi(), router: router,
            deps: .init(privacy: { privacy.routerPrivacy }, privacyPrompting: { privacy.isPrompting },
                        forceUpdate: { app.routing.mustShowForceUpdate }, configJson: { "{}" },
                        guest: { app.client.isolatedAccount == nil },
                        sessionGeneration: { app.client.sessionGeneration },
                        networkEpoch: { app.network.ownershipNow().epoch }), boot: { "share-test-boot" }
        )
        clipboard.purchaseSource = ShareEnabledPlatform()
        share = AppShare(network: app.network, router: router, lifetimes: web.routeLifetimes)
        share.web = web
        share.me = app.me
        share.clipboard = clipboard
        share.fetchImage = { _ in
            XCTFail("本地物料无图片")
            return Data()
        }
        router.open(RouteRequest(route: "ProductDetail", values: [
            "platform": .string("taobao"), "product_key": .string("tb:sample"),
        ], from: .inApp))
    }

    func open() async throws -> ProductSharePageConfig {
        let origin = try XCTUnwrap(router.path.last)
        XCTAssertEqual(origin.route, "ProductDetail")
        let product: [String: Any] = [
            "platform": "taobao", "product_key": "tb:sample", "title": "小样", "item_ref": "item-ref",
            "availability": "ok", "rebate_basis": "normal", "rebate_min_fen": 100, "link_id": "source",
        ]
        XCTAssertTrue(share.open(from: product, origin: origin.id))
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.route, AppShare.route)
        XCTAssertEqual(app.router.path.last?.id, destination.id)
        let page = share.page(destination)
        let board = board
        page.controller.onInteraction = { board.events.append($0) }
        page.controller.start()
        await waitUntil("真实 AppShare 未收到本地分享物料") { page.controller.phase != .generating }
        XCTAssertEqual(page.controller.phase, .ready)
        XCTAssertEqual(page.controller.request.itemRef, "item-ref")
        XCTAssertTrue(page.copyContextCurrent())
        XCTAssertTrue(page.canCopy)
        XCTAssertTrue(page.wechatStatus() == .disabled)
        page.wechatStatus = {
            board.statusChecks += 1
            return .installed
        }
        page.onOpenWechat = {
            board.opens += 1
            return true
        }
        return page
    }

    func recheck() {
        let interval = Int64(UpdateGate.defaultRecheckIntervalSec + 1) * 1000
        app.update.gate.apply(result: UpdateFixtures.ok, now: app.update.clock() - interval)
        checker.outcome = nil
        app.routing.sceneEnteredBackground()
        app.routing.sceneBecameActive()
        XCTAssertEqual(app.routing.guardState.update, .checking)
    }

    func close() {
        board.onWrite = nil
        router.path = []
        navigation.cancel()
    }
}
