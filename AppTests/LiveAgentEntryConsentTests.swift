@testable import Couli
import CouliNetwork
import Foundation
import Me
import MeCore
import Product
import Router
import Trade
import XCTest

/// R4 / BR-AI-12：账号 A 的开放资格不能经「撤回隐私同意 → 重新同意」留给游客。
/// 内部名单只对名单里的账号开放（04 §10.1：游客永不因名单放行），所以游客要等自己的配置确认。
/// 撤回走隐私中心的真实按钮与 `AppMe.withdrawConsent`；用例不调用 `agentSessionChanged`、`sessionStateChanged`。
@MainActor
final class LiveAgentEntryConsentTests: MeTestCase {
    private static let configKey = "GET /v1/config"

    private struct Scene {
        let app: MeAppFixture
        let search: AppSearch
        let trade: AppTrade

        /// 经真实路由打开商品详情。入口只看页面自己的状态，不需要商品内容。
        @MainActor
        func openDetail() throws -> ProductPageConfig {
            app.router.open(RouteRequest(
                route: "ProductDetail", values: ["platform": .string("taobao"), "product_key": .string("tb:milk")],
                from: .inApp
            ))
            let destination = try XCTUnwrap(app.router.path.last)
            XCTAssertEqual(destination.route, "ProductDetail", "前提：商品详情已打开")
            return search.productPage(destination)
        }
    }

    private static func config(agent: Bool) throws -> String {
        let data = Data(MeSamples.config.utf8)
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var section = root["agent"] as? [String: Any] ?? [:]
        section["enabled"] = agent
        section["whitelist_only"] = true
        root["agent"] = section
        var features = root["features"] as? [String: Any] ?? [:]
        features["flags"] = ["agent.entry.visible": true]
        root["features"] = features
        return MeSamples.json(root)
    }

    /// 与 CouliApp 相同的接法，账号 A 的配置已确认开放。
    private func memberScene() async throws -> Scene {
        let app = make()
        let runner = app.runner
        let privacy = app.routing.privacy
        let trade = AppTrade(
            network: app.network, config: app.config, privacy: privacy, routing: app.routing, login: app.login,
            credentialsReadable: { runner.credentialsReadable }, track: { _, _ in }
        )
        let search = AppSearch(
            network: app.network, config: app.config, privacy: privacy, routing: app.routing, trade: trade,
            restorationDefaults: defaults, credentialsReadable: { runner.credentialsReadable }
        )
        app.login.agentConfig = app.config
        try script.ok(Self.configKey, Self.config(agent: true))
        app.config.startIfSettled(.settled)
        await waitUntil("账号 A 的配置没有确认") { app.config.agentAccess.available }
        let scene = Scene(app: app, search: search, trade: trade)
        let page = try scene.openDetail()
        XCTAssertTrue(page.showAgent, "前提：账号 A 看得到入口")
        page.onBack()
        return scene
    }

    /// 隐私中心【撤回同意】→ 确认 → 基本模式 →【开启完整功能】→ 同意，成为游客。之后的配置请求一律挂起。
    private func withdrawThenConsentAsGuest(_ scene: Scene) async throws {
        let app = scene.app
        let privacy = app.routing.privacy
        script.on(Self.configKey, .hold)
        let entry = try XCTUnwrap(app.open("PrivacyCenter"))
        entry.appeared()
        let center = try XCTUnwrap(entry.controller() as? PrivacyCenterController)
        PrivacyCenterActions.make(center, center.state).askWithdraw()
        PrivacyCenterActions.make(center, center.state).confirmWithdraw(try XCTUnwrap(center.state.dialog))
        await waitUntil("撤回没有完成") {
            privacy.state.decision == .basicMode && !app.me.deps.withdraw.busy
        }
        XCTAssertNil(app.me.deps.withdraw.failed, "前提：本机清理成功")
        privacy.requestFullFunction()
        privacy.agree()
        XCTAssertEqual(privacy.state.decision, .consented, "前提：重新同意生效")
        // 撤回竖起的凭据禁读屏障由同意后的第一条请求放下（生产里是设备注册）；这里发一条与配置、会话无关的。
        _ = await app.client.send(ApiCall(operationId: "listArticles"))
        let identity = app.client.identitySnapshot(credentialsReadable: app.runner.credentialsReadable)
        XCTAssertTrue(identity.known, "前提：身份已有结论")
        XCTAssertFalse(identity.member, "前提：现在是游客")
        XCTAssertTrue(app.router.path.isEmpty, "前提：撤回已清栈")
    }

    /// 放行挂起的配置请求，并等一份撤回之后才发出的配置得到确认。
    private func confirmGuest(_ scene: Scene, agent: Bool, after issued: UInt64) async throws {
        let body = try Self.config(agent: agent)
        script.ok(Self.configKey, body)
        let held = Set(WalletStubProtocol.heldIds)
        for request in requests("GET", "/v1/config") where held.contains(request.id) {
            WalletStubProtocol.release(request.id, with: .envelope(code: 0, data: body, headers: [:]))
        }
        let store = scene.app.config.store
        await waitUntil("没有为游客重新确认配置") { store.appliedFetchId > issued }
        XCTAssertNil(requests("GET", "/v1/config").last?.header("Authorization"), "确认的是游客，不是账号 A")
    }

    func testGuestDoesNotInheritTheFormerMembersEntryBeforeOrAfterADenial() async throws {
        let scene = try await memberScene()
        defer { withExtendedLifetime(scene) {} }
        let issued = scene.app.config.store.issuedFetchId
        try await withdrawThenConsentAsGuest(scene)

        // 底部 AI 助手 Tab 与搜索入口都读这个值。
        XCTAssertFalse(scene.app.config.agentAccess.available, "游客的配置还没确认，不能沿用账号 A 的资格")
        let page = try scene.openDetail()
        XCTAssertFalse(page.showAgent, "确认前商品页没有入口")
        let path = scene.app.router.path
        page.onAskAI()
        XCTAssertEqual(scene.app.router.path, path, "确认前点击不离开商品页")
        XCTAssertNotEqual(scene.app.router.tabRoot.route, "AgentChat", "确认前点击不进 AI 助手")

        try await confirmGuest(scene, agent: false, after: issued)
        XCTAssertFalse(scene.app.config.agentAccess.available, "服务端对游客关闭")
        XCTAssertFalse(page.showAgent, "服务端对游客关闭，商品页仍没有入口")
    }

    func testGuestGainsTheEntryOnceItsOwnConfigurationIsConfirmed() async throws {
        let scene = try await memberScene()
        defer { withExtendedLifetime(scene) {} }
        let issued = scene.app.config.store.issuedFetchId
        try await withdrawThenConsentAsGuest(scene)
        let page = try scene.openDetail()
        XCTAssertFalse(page.showAgent, "确认前没有入口")

        try await confirmGuest(scene, agent: true, after: issued)
        XCTAssertTrue(scene.app.config.agentAccess.available, "服务端对游客开放")
        XCTAssertTrue(page.showAgent, "同一个商品页随确认出现入口")
        page.onAskAI()
        XCTAssertEqual(scene.app.router.tabRoot.route, "AgentChat", "确认后可以进入")
        XCTAssertEqual(
            scene.app.router.tabRoot.params, ["context": .object(["product_key": .string("tb:milk")])], "带当前商品"
        )
    }
}
