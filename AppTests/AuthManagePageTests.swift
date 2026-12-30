@testable import Couli
import Purchase
import SwiftUI
import Trade
import UIKit
import XCTest

/// 用客户端真实页面和本机列表应答验收授权管理；测试不打开平台授权页。
@MainActor
final class AuthManagePageTests: XCTestCase {
    private let suite = "AuthManagePageTests." + UUID().uuidString

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
        AppStubProtocol.reset()
    }

    override func tearDown() {
        AppStubProtocol.reset()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        super.tearDown()
    }

    private func reply(_ items: String, code: Int = 0) {
        AppStubProtocol.install { request in
            guard request.path.hasSuffix("/unions/bindings") else { return .hold }
            let data = "{\"items\":[\(items)]}"
            return .json(
                status: code == 0 ? 200 : 400,
                body: "{\"code\":\(code),\"msg\":\"\",\"data\":\(data),\"trace_id\":\"sampleABCDEF\"}"
            )
        }
    }

    private func page() throws -> (AuthManagePageConfig, A11yCanvas) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let rig = AuthResetRig.make(suiteName: suite, defaults: defaults)
        let destination = try rig.openManageRoute()
        let config = rig.trade.authManagePage(destination)
        let canvas = A11yCanvas(AnyView(NavigationStack { AuthManageScreen(config: config) }), width: 320)
        addTeardownBlock { @MainActor in
            canvas.close()
            rig.router.path.removeAll()
            rig.trade.pending.clear()
        }
        return (config, canvas)
    }

    func testEachActionNamesItsPlatformAndOtherActionDisablesDuringRequest() async throws {
        reply("")
        let (config, canvas) = try page()
        let ready = await canvas.wait { $0.contains { $0.id == "authManage.authorize.pdd" } }
        XCTAssertTrue(ready)
        for platform in AuthManageController.platforms {
            let name = config.texts.text(PurchaseKeys.platform(platform))
            let action = try XCTUnwrap(A11yTree.node("authManage.authorize." + platform, in: canvas.root))
            XCTAssertTrue(action.label.contains(name))
            XCTAssertTrue(action.isButton)
            XCTAssertFalse(action.traits.contains(.notEnabled))
            let purpose = try XCTUnwrap(A11yTree.node("authManage.purpose." + platform, in: canvas.root))
            XCTAssertTrue(purpose.label.contains(name))
            XCTAssertFalse(purpose.label.contains("{"))
        }
        XCTAssertFalse(AppStubProtocol.requests.contains { $0.path.hasSuffix("/auth-url") })
        config.controller.authorize("taobao")
        await canvas.pump()
        XCTAssertNil(A11yTree.node("authManage.authorize.taobao", in: canvas.root))
        let other = try XCTUnwrap(A11yTree.node("authManage.authorize.pdd", in: canvas.root))
        XCTAssertTrue(other.traits.contains(.notEnabled))
        let busy = try XCTUnwrap(A11yTree.node("authManage.status.taobao", in: canvas.root))
        XCTAssertTrue(busy.label.contains(config.texts.text(PurchaseKeys.manageUnauthorized)))
        XCTAssertTrue(busy.label.contains(config.texts.text("state.loading")))
    }

    func testRefreshFailureKeepsRowsAndOnlyOffersRetryUntilLoaded() async throws {
        reply(#"{"platform":"taobao","status":"active"}"#)
        let (config, canvas) = try page()
        let ready = await canvas.wait { $0.contains { $0.id == "authManage.authorize.pdd" } }
        XCTAssertTrue(ready)
        XCTAssertNil(A11yTree.node("authManage.purpose.taobao", in: canvas.root))
        reply("", code: 50001)
        config.controller.load()
        let failed = await canvas.wait { $0.contains { $0.id == "authManage.retry" } }
        XCTAssertTrue(failed)
        let known = try XCTUnwrap(A11yTree.node("authManage.status.taobao", in: canvas.root))
        XCTAssertTrue(known.label.contains(config.texts.text(PurchaseKeys.manageAuthorized)))
        let stale = try XCTUnwrap(A11yTree.node("authManage.authorize.pdd", in: canvas.root))
        XCTAssertTrue(stale.traits.contains(.notEnabled))
        let retry = try XCTUnwrap(A11yTree.node("authManage.retry", in: canvas.root))
        XCTAssertTrue(retry.isButton)
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        reply(#"{"platform":"taobao","status":"blocked"},{"platform":"pdd","status":"active"}"#)
        config.controller.load()
        let restored = await canvas.wait { $0.contains { $0.id == "authManage.contact.taobao" } }
        XCTAssertTrue(restored)
        XCTAssertNil(A11yTree.node("authManage.retry", in: canvas.root))
        XCTAssertNil(A11yTree.node("authManage.authorize.taobao", in: canvas.root))
        XCTAssertNil(A11yTree.node("authManage.authorize.pdd", in: canvas.root))
        XCTAssertNil(A11yTree.node("authManage.purpose.pdd", in: canvas.root))
        XCTAssertFalse(AppStubProtocol.requests.contains { $0.path.hasSuffix("/auth-url") })
    }
}
