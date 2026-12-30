@testable import Couli
import Foundation
import Login
import Purchase
import Router
import SwiftUI
import Trade
import UIKit
import XCTest

/// 仅替换网络应答和系统网页登录窗口。沿用真实 AppTrade、Router、授权回跳解析、网络层和授权管理页。
enum AuthConfirmationStub {
    typealias Network = WalletStubProtocol
    static let list = "/v1/unions/bindings"
    static let url = "/v1/unions/taobao/auth-url"
    static let bind = "/v1/unions/taobao/bindings"

    static func success(_ data: String) -> Network.Reply {
        .envelope(code: 0, data: data, headers: [:])
    }

    static var bound: Network.Reply {
        success(#"{"platform":"taobao","status":"active"}"#)
    }

    static func rows(_ status: String) -> Network.Reply {
        success(#"{"items":[{"platform":"taobao","status":"\#(status)"}]}"#)
    }

    static func install(listReply: Network.Reply = rows("unbound")) {
        Network.install { request in
            switch request.path {
            case list: listReply
            case url, bind: .hold
            default: success("{}")
            }
        }
    }

    static func count(_ path: String) -> Int {
        Network.requests.filter { $0.path == path }.count
    }

    /// 只返回确已挂起的这一轮请求，超时不能假定前置条件已满足。
    @MainActor
    static func held(_ path: String, number: Int) async throws -> Int {
        func target() -> Network.Recorded? {
            Network.requests.filter { $0.path == path }.dropFirst(number - 1).first
        }
        await authResetWait {
            guard let entry = target() else { return false }
            return Network.heldIds.contains(entry.id)
        }
        let entry = try XCTUnwrap(target(), "缺少第 \(number) 次 \(path)")
        XCTAssertEqual(entry.method, path == bind ? "POST" : "GET")
        return try XCTUnwrap(Network.heldIds.first { $0 == entry.id }, "请求应由本例放行")
    }

    static func releaseURL(_ id: Int, number: Int) {
        let data = #"{"state":"S\#(number)","auth_methods":["web_code"],"#
            + #""auth_url":"https://oauth.taobao.com/authorize?view=wap"}"#
        Network.release(id, with: success(data))
    }
}

@MainActor
final class AuthConfirmationScene {
    typealias Stub = AuthConfirmationStub
    let rig: AuthResetRig
    let web = WebCodeAuthorizerRig()
    private let suite: String
    private var page: Page?

    @MainActor
    struct Page {
        let destination: RouteDestination
        let config: AuthManagePageConfig
        let canvas: A11yCanvas

        var controller: AuthManageController {
            config.controller
        }

        func node(_ id: String) -> A11yNode? {
            A11yTree.node("authManage." + id, in: canvas.root)
        }

        func assertReady() throws {
            let action = try XCTUnwrap(node("authorize.taobao"))
            XCTAssertTrue(action.isButton)
            XCTAssertFalse(action.traits.contains(.notEnabled))
            let status = try XCTUnwrap(node("status.taobao"))
            XCTAssertTrue(status.label.contains(config.texts.text(PurchaseKeys.manageUnauthorized)))
            XCTAssertFalse(status.label.contains(config.texts.text("auth.confirming")))
        }

        func assertBusy(confirming: Bool) throws {
            let status = try XCTUnwrap(node("status.taobao"))
            let progress = config.texts.text("auth.confirming")
            let loading = config.texts.text("state.loading")
            XCTAssertFalse(progress.isEmpty)
            XCTAssertFalse(loading.isEmpty)
            XCTAssertTrue(status.label.contains(config.texts.text(PurchaseKeys.platform("taobao"))))
            XCTAssertTrue(status.label.contains(config.texts.text(PurchaseKeys.manageUnauthorized)))
            XCTAssertEqual(status.label.contains(progress), confirming, "只在已提交、等待服务端确认时播报确认中")
            XCTAssertEqual(status.label.contains(loading), !confirming)
            XCTAssertNil(node("authorize.taobao"))
            let other = try XCTUnwrap(node("status.pdd"))
            XCTAssertFalse(other.label.contains(progress), "确认状态只属于发起的平台")
        }

        func assertAuthorized() async throws {
            let active = config.texts.text(PurchaseKeys.manageAuthorized)
            let found = await canvas.wait {
                $0.contains { $0.id == "authManage.status.taobao" && $0.label.contains(active) }
            }
            XCTAssertTrue(found, "按重新读取的列表显示已授权")
            XCTAssertNil(node("authorize.taobao"))
            XCTAssertNil(node("purpose.taobao"))
            XCTAssertNil(node("notice"))
            let status = try XCTUnwrap(node("status.taobao"))
            XCTAssertFalse(status.label.contains(config.texts.text("auth.confirming")))
        }
    }

    init() throws {
        let name = "AuthManageConfirmationTests." + UUID().uuidString
        suite = name
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        WalletStubProtocol.reset()
        Stub.install()
        let fixture = OrdersAppFixture.make(
            suiteName: name, defaults: defaults, configuration: WalletStubProtocol.configuration()
        )
        let runner = fixture.runner
        let trade = AppTrade(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            login: fixture.login, credentialsReadable: { runner.credentialsReadable }, track: { _, _ in }
        )
        rig = AuthResetRig(fixture: fixture, trade: trade)
    }

    func finish() async {
        pop()
        rig.router.path.removeAll()
        rig.trade.pending.clear()
        for id in WalletStubProtocol.heldIds {
            WalletStubProtocol.release(id, with: .disconnect)
        }
        await authResetDrain()
        WalletStubProtocol.reset()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
    }

    @discardableResult
    func open() async throws -> Page {
        XCTAssertNil(page)
        let destination = try rig.openManageRoute()
        let config = rig.trade.authManagePage(destination, webCode: web.authorizer)
        let canvas = A11yCanvas(AnyView(NavigationStack { AuthManageScreen(config: config) }), width: 320)
        let mounted = Page(destination: destination, config: config, canvas: canvas)
        page = mounted
        let ready = await canvas.wait { $0.contains { $0.id == "authManage.status.taobao" } }
        XCTAssertTrue(ready)
        XCTAssertTrue(rig.trade.isPageVisible(destination.id))
        return mounted
    }

    func pop() {
        guard let current = page else { return }
        rig.router.close(current.destination)
        current.canvas.close()
        page = nil
        XCTAssertFalse(rig.router.path.contains { $0.id == current.destination.id })
    }

    func switchAccount() throws {
        let fixture = rig.fixture
        fixture.network.client.signOut()
        try fixture.tokens.save(access: "at-b", refresh: "rt-b", scope: "full", account: "user-b")
        fixture.login.host.sessionSynced()
        XCTAssertEqual(rig.trade.requestOwnership().account, "user-b")
    }

    func requestURL(number: Int = 1) async throws -> Int {
        let current = try XCTUnwrap(page)
        try current.assertReady()
        current.controller.authorize("taobao")
        return try await Stub.held(Stub.url, number: number)
    }

    func startWeb(_ id: Int, number: Int = 1) async throws -> WebCodeFakeLauncher.Start {
        Stub.releaseURL(id, number: number)
        await authResetWait { web.launcher.starts.count == number }
        return try XCTUnwrap(web.launcher.starts.dropFirst(number - 1).first)
    }

    func submit(_ start: WebCodeFakeLauncher.Start, number: Int = 1) async throws -> Int {
        let callback = try XCTUnwrap(URL(string: "couli://auth/taobao?code=C\(number)&state=S\(number)"))
        start.completion(callback, nil)
        return try await Stub.held(Stub.bind, number: number)
    }

    func beginBinding(number: Int = 1) async throws -> Int {
        let id = try await requestURL(number: number)
        let start = try await startWeb(id, number: number)
        return try await submit(start, number: number)
    }

    func assertNoReplay(attempts: Int = 1) {
        XCTAssertEqual(Stub.count(Stub.url), attempts, "没有额外取授权地址")
        XCTAssertEqual(Stub.count(Stub.bind), attempts, "每次只提交一次凭证")
        XCTAssertEqual(web.launcher.starts.count, attempts)
        XCTAssertFalse(WalletStubProtocol.requests.contains { $0.path.hasSuffix("/open") }, "不重放购买")
        XCTAssertNil(rig.trade.pending.peek())
    }
}
