import Agent
import AgentCore
import ClientCore
import Config
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import Router
import Session
import SwiftUI
import UIKit
import XCTest

// 已开放的首页、商品和订单画板都要先从夹具服务器确认当前账号配置。
// 走 AppConfig 的实际拉取与生效流程，避免把包内默认数据当成用户的入口资格。
extension AppConfig {
    func confirmAgentForVisualTest(file: StaticString = #filePath, line: UInt = #line) async {
        startIfSettled(.settled)
        for _ in 0..<150 {
            if store.appliedFetchId > 0 {
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThan(store.appliedFetchId, 0, file: file, line: line)
        XCTAssertTrue(agentAccess.available, file: file, line: line)
    }
}

@MainActor
final class AgentWiringTests: XCTestCase {
    private let enabled = AgentAvailability(config: """
    {"agent":{"enabled":true,"whitelist_only":true,"examples":["看看蓝牙耳机"]},
     "features":{"flags":{"agent.entry.visible":true}},"legal":{"ai_third_party":{"version":1}}}
    """)

    private struct FixtureDevice: DeviceCredentials {
        var deviceId: String? = "agent-test-device"
        var installSecret: String? {
            deviceId
        }
    }

    override func setUpWithError() throws {
        AppStubProtocol.reset()
    }

    override func tearDown() {
        AppStubProtocol.reset()
    }

    private func makeClient() -> ApiClient {
        ApiClient(
            identity: ClientIdentity(platform: "ios", appVersion: "1.0.0", build: "1", channel: "c"),
            context: {
                let url = URL(string: "https://fixture.invalid")
                return NetworkContext(
                    privacy: PrivacyRaw.full, environmentSettled: true, credentialsReadable: true,
                    update: UpdateRaw.supported, apiBaseURL: url, streamBaseURL: url
                )
            },
            device: FixtureDevice(), tokens: MemorySessionTokens(),
            pendingKeys: PendingKeyStore(backend: MemoryPendingKeyBackend(), clock: { 0 }),
            configuration: AppStubProtocol.configuration()
        )
    }

    private func destination(_ fields: [String: JSONValue], readonly: Bool = false) -> RouteDestination {
        RouteDestination(route: "AgentChat", params: ["context": .object(fields)], readonly: readonly)
    }

    func testRegisteredRouteAndExactEntryContextOnly() {
        XCTAssertNotNil(RouteViewRegistry.builders["AgentChat"])
        XCTAssertTrue(enabled.available)
        XCTAssertEqual(AppAgentSession.context(destination(["product_key": .string("jd:8")])), .product("jd:8"))
        XCTAssertEqual(AppAgentSession.context(destination(["order_id": .string("7")])), .order("7"))
        XCTAssertNil(AppAgentSession.context(destination(["order_id": .string("7")], readonly: true)))
        XCTAssertNil(AppAgentSession.context(destination(["order_id": .string("7"), "text": .string("x")])))
        XCTAssertNil(AppAgentSession.context(destination(["text": .string(" ")])))
        XCTAssertNil(AppAgentSession.context(destination(["text": .string("不上传剪贴板原文")])))
        XCTAssertNil(AppAgentSession.context(destination(["secret": .string("x")])))
        XCTAssertNil(AppAgentSession.context(destination(["text": .string(String(repeating: "人", count: 501))])))
    }

    func testUpdatingFilingOrExamplesKeepsTheSameConversationButConsentChangeResetsIt() {
        let client = makeClient()
        let owner = client.currentOwnership(credentialsReadable: true)
        let entry = destination(["order_id": .string("7")])
        let session = AppAgentSession()
        let chat = session.resolve(client: client, owner: owner, availability: enabled, entry: entry)
        chat.draft = "正在写的消息"
        let updated = AgentAvailability(config: """
        {"agent":{"enabled":true,"whitelist_only":true,"examples":["新示例"],"filing_text":"新版备案"},
         "features":{"flags":{"agent.entry.visible":true}},"legal":{"ai_third_party":{"version":1}}}
        """)
        session.discardIfChanged(owner, availability: updated)
        let refreshed = session.resolve(client: client, owner: owner, availability: updated, entry: entry)
        XCTAssertTrue(chat === refreshed)
        XCTAssertEqual(refreshed.draft, "正在写的消息")
        XCTAssertEqual(refreshed.availability.examples, ["新示例"])
        XCTAssertEqual(refreshed.availability.filing, "新版备案")
        let renewed = AgentAvailability(config: """
        {"agent":{"enabled":true,"whitelist_only":true},
         "features":{"flags":{"agent.entry.visible":true}},"legal":{"ai_third_party":{"version":2}}}
        """)
        session.discardIfChanged(owner, availability: renewed)
        XCTAssertFalse(session.isActive)
        XCTAssertTrue(refreshed.draft.isEmpty)
    }

    func testOwnershipChangeDoesNotInheritOrderOrDraftAndDisablingErasesState() {
        let session = AppAgentSession()
        let client = makeClient()
        let route = destination(["order_id": .string("7")])
        let current = client.currentOwnership(credentialsReadable: true)
        let old = session.resolve(client: client, owner: current, availability: enabled, entry: route)
        old.draft = "draft"
        let changed = RequestOwnership(account: nil, generation: current.generation + 1, epoch: current.epoch)
        let fresh = session.resolve(client: client, owner: changed, availability: enabled, entry: route)
        XCTAssertFalse(old === fresh)
        XCTAssertNil(fresh.context)
        XCTAssertEqual(old.draft, "")
        XCTAssertNil(old.context)
        fresh.draft = "new"
        let closed = AgentAvailability(config: "{}")
        session.discardIfChanged(changed, availability: closed)
        XCTAssertEqual(fresh.draft, "")
        XCTAssertTrue(AppStubProtocol.requests.isEmpty)
    }

    func testTabReentryRetainsChatAndDoesNotPostOrReload() async {
        AppStubProtocol.install { _ in
            .json(status: 200, body: #"{"code":0,"msg":"","data":{"session":null},"trace_id":"t"}"#)
        }
        let session = AppAgentSession()
        let client = makeClient()
        let owner = client.currentOwnership(credentialsReadable: true)
        let item = destination(["product_key": .string("jd:8")])
        let first = session.resolve(client: client, owner: owner, availability: enabled, entry: item)
        await first.open()
        XCTAssertEqual(first.context, .product("jd:8"))
        first.draft = "耳机"
        let again = session.resolve(client: client, owner: owner, availability: enabled,
                                    entry: RouteDestination(route: "AgentChat"))
        await again.open()
        XCTAssertTrue(first === again)
        XCTAssertEqual(again.draft, "耳机")
        XCTAssertEqual(AppStubProtocol.requests.map(\.path), ["/v1/agent/sessions/current"])
    }

    private let history = """
    {"code":0,"msg":"","trace_id":"t","data":{"expired":false,"items":[
     {"message_id":"u","role":"user","text":"看看耳机"},
     {"message_id":"a","role":"assistant","text":"这两款可以比较一下。","cards":[
       {"card_id":"c1","type":"product_list","schema_version":1,"fallback_text":"fallback",
        "data":{"result_set_id":"sample-set","layout":"grid","items":[
         {"card_id":"c2","product_key":"jd:1","platform":"jd","title":"无线蓝牙耳机 半入耳式",
          "item_ref":null,"image":null,"shop_name":null,"shop_type":null,
           "est_net_price_fen":null,"benefit_tags":[],"spec_text":null,"is_presale":false,"tlj":null,
           "link_id":"019a0000-0000-7000-8000-000000000302","quoted_at":"2026-10-06T10:00:00+08:00",
           "stale":false,"age_sec":3,"source":"jd_union","disclaimer_keys":["price_basis"],"ad_label":null,
           "availability":"ok",
          "rebate_basis":"normal","rebate_min_fen":280,"rebate_max_fen":280,"final_price_fen":4900,
          "price_fen":4900,"coupon_fen":0,"match_tag":"matched","cta":{"text_key":"btn.buy"}},
         {"card_id":"c3","product_key":"taobao:2","platform":"taobao","shop_type":"tmall",
          "title":"蓝牙耳机 降噪版","price_fen":6900,"coupon_fen":0,"final_price_fen":6900,
          "item_ref":null,"image":null,"shop_name":null,
           "est_net_price_fen":null,"benefit_tags":[],"spec_text":null,"is_presale":false,"tlj":null,
           "link_id":"019a0000-0000-7000-8000-000000000303","quoted_at":"2026-10-06T10:00:00+08:00",
           "stale":false,"age_sec":3,"source":"taobao_union","disclaimer_keys":["price_basis"],"ad_label":null,
           "availability":"ok","match_tag":"matched",
          "rebate_min_fen":null,"rebate_max_fen":null,"rebate_basis":"amount_unknown",
          "cta":{"text_key":"btn.buy"}}]}}]}]}}
    """

    func testOlderGridHistoryIsShownInOrderUsingTheAgentScreen() async throws {
        let reply = history
        AppStubProtocol.install { request in
            if request.path.hasSuffix("/current") {
                return .json(
                    status: 200,
                    body: #"{"code":0,"msg":"","data":{"session":{"session_id":"s"}},"trace_id":"t"}"#
                )
            }
            return .json(status: 200, body: reply)
        }
        let client = makeClient()
        let chat = AgentChatController(client: client, owner: client.currentOwnership(credentialsReadable: true),
                                       availability: enabled)
        await chat.open()
        XCTAssertEqual(chat.messages.map(\.id), ["u", "a"])
        XCTAssertEqual(chat.messages.last?.cards.first?.products.map(\.id), ["c2", "c3"])
        XCTAssertEqual(
            AppStubProtocol.requests.map(\.path),
            ["/v1/agent/sessions/current", "/v1/agent/sessions/s/messages"]
        )
        let texts = AppSearchTexts()
        let actions = AgentActions(
            text: { AgentDraftTexts.feedback[$0] ?? texts.text($0) },
            search: { _ in XCTFail("unexpected navigation") }, quota: { _ in XCTFail("unexpected quota") },
            open: { _ in XCTFail("unexpected open") },
            buy: { _ in XCTFail("unexpected purchase") }, prepare: { _, data in data }, consent: [:],
            paste: AnyView(AgentPasteControl(enabled: true) { nil })
        )
        for mode in [ColorScheme.light, .dark] {
            try await render(chat, actions, mode: mode, width: 390, size: .large)
        }
        try await render(chat, actions, mode: .light, width: 320, size: .accessibility3)
    }

    private func render(
        _ chat: AgentChatController, _ actions: AgentActions, mode: ColorScheme, width: CGFloat, size: DynamicTypeSize
    ) async throws {
        let probes = ProductVisualProbes()
        let root = AgentScreen(chat: chat, actions: actions)
            .environment(\.colorScheme, mode)
            .environment(\.dynamicTypeSize, size)
            .environment(\.couliLayoutProbe, probes.probe)
        let host = UIHostingController(rootView: root)
        if #available(iOS 16.4, *) {
            host.safeAreaRegions = []
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let original = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: width < 360 ? 1800 : 844)
        window.overrideUserInterfaceStyle = mode == .dark ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            original?.makeKey()
        }
        for _ in 0..<60 {
            window.layoutIfNeeded()
            if probes["agent.product.c3"] != nil {
                break
            }
            try await Task.sleep(nanoseconds: 16_000_000)
        }
        let first = try probes.rect("agent.product.c2")
        let second = try probes.rect("agent.product.c3")
        XCTAssertGreaterThan(first.width, window.bounds.width / 2)
        for card in [first, second] {
            XCTAssertGreaterThanOrEqual(card.minX, -0.5)
            XCTAssertLessThanOrEqual(card.maxX, window.bounds.width + 0.5)
        }
        XCTAssertEqual(first.minX, second.minX, accuracy: 1)
        XCTAssertEqual(first.width, second.width, accuracy: 1)
        XCTAssertLessThanOrEqual(first.maxY, second.minY)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.lifetime = .keepAlways
        attachment.name = "agent-history-\(mode)-\(Int(width))"
        add(attachment)
    }
}

extension AgentWiringTests {
    private func entryConfig() -> (AppConfig, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = ClientFile(name: "agent-lkg.json", baseDirectory: directory)
        let config = AppConfig(
            client: makeClient(), file: file,
            environmentRegistry: EnvironmentSwitchCleanerRegistry(cleaners: [])
        )
        return (config, directory)
    }

    private func waitForConfig(_ config: AppConfig, until id: UInt64) async throws {
        for _ in 0..<150 {
            if config.store.appliedFetchId == id {
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(config.store.appliedFetchId, id)
    }

    func testEntryNeedsNewConfirmationOnAccountChangeAndBindingButNotTokenRefresh() async throws {
        let (config, directory) = entryConfig()
        defer { try? FileManager.default.removeItem(at: directory) }
        let reply = """
        {"code":0,"msg":"","data":{"agent":{"enabled":true,"whitelist_only":true},
         "features":{"flags":{"agent.entry.visible":true}}}}
        """
        AppStubProtocol.install { _ in .json(status: 200, body: reply) }
        // The account is already bound on the server. getMe resolves that after the first config.
        config.agentSessionChanged(generation: 1, state: .loggedIn)
        XCTAssertFalse(config.agentAccess.available)
        config.startIfSettled(.settled)
        try await waitForConfig(config, until: 1)
        XCTAssertTrue(config.agentAccess.available)
        config.agentSessionChanged(generation: 1, state: .phoneBound)
        XCTAssertEqual(config.store.issuedFetchId, 1)
        XCTAssertTrue(config.agentAccess.available)

        // Account B has the same state as A. A matching response still needs confirmation for B.
        config.agentSessionChanged(generation: 2, state: .phoneBound)
        XCTAssertFalse(config.agentAccess.available)
        guard config.store.issuedFetchId == 2 else { return XCTFail("missing new account fetch") }
        try await waitForConfig(config, until: 2)
        XCTAssertTrue(config.agentAccess.available)
        let hidden = reply.replacingOccurrences(of: "visible\":true", with: "visible\":false")
        AppStubProtocol.install { _ in .json(status: 200, body: hidden) }
        config.agentSessionChanged(generation: 3, state: .loggedIn)
        try await waitForConfig(config, until: 3)
        XCTAssertFalse(config.agentAccess.available)
        AppStubProtocol.install { _ in .json(status: 200, body: reply) }
        config.agentSessionChanged(generation: 3, state: .phoneBound, bindingEpoch: 1)
        XCTAssertFalse(config.agentAccess.available)
        try await waitForConfig(config, until: 4)
        XCTAssertTrue(config.agentAccess.available)
        AppStubProtocol.install { _ in .json(status: 200, body: hidden) }
        config.agentSessionChanged(generation: 4, state: .guest, bindingEpoch: 1)
        XCTAssertFalse(config.agentAccess.available)
        try await waitForConfig(config, until: 5)
        XCTAssertFalse(config.agentAccess.available)
    }

    func testOldConfigCompletingDuringLogoutNeverReopensTheAgent() async throws {
        let (config, directory) = entryConfig()
        defer { try? FileManager.default.removeItem(at: directory) }
        let visible = """
        {"code":0,"msg":"","data":{"agent":{"enabled":true,"whitelist_only":true},
         "features":{"flags":{"agent.entry.visible":true}}}}
        """
        var first = true
        AppStubProtocol.install { _ in
            defer { first = false }
            return first
                ? .json(status: 200, body: visible)
                : .json(status: 400, body: "{\"code\":20001,\"msg\":\"invalid\"}")
        }
        config.agentSessionChanged(generation: 1, state: .phoneBound)
        config.startIfSettled(.settled)
        config.agentSessionChanged(generation: 2, state: .guest)
        try await waitForConfig(config, until: 1)
        XCTAssertFalse(config.agentAccess.available)
        XCTAssertEqual(config.store.issuedFetchId, 2)
    }
}

extension AgentWiringTests {
    func testVisibleAgentAndTradeExpireInForegroundAndRecoverAfterFreshReply() async throws {
        let (config, directory) = entryConfig()
        defer { try? FileManager.default.removeItem(at: directory) }
        let reply = """
        {"code":0,"msg":"","data":{"lkg_max_age_sec":1,"agent":{"enabled":true,"whitelist_only":true},
         "features":{"flags":{"agent.entry.visible":true},"platform_status":{"jd":"on"}}}}
        """
        AppStubProtocol.install { _ in .json(status: 200, body: reply) }
        config.agentSessionChanged(generation: 1, state: .loggedIn)
        config.startIfSettled(.settled)
        try await waitForConfig(config, until: 1)
        XCTAssertTrue(config.agentAccess.available)
        XCTAssertEqual(config.purchaseStatus(platform: "jd"), "on")
        var notified = false
        let token = config.observePurchaseStatus { notified = true }
        for _ in 0..<200 where !notified {
            try await Task.sleep(for: .milliseconds(20))
        }
        token.cancel()
        XCTAssertTrue(notified)
        XCTAssertFalse(config.agentAccess.available)
        XCTAssertEqual(config.purchaseStatus(platform: "jd"), "maintenance")
        config.requestFresh()
        try await waitForConfig(config, until: 2)
        XCTAssertTrue(config.agentAccess.available)
        XCTAssertEqual(config.purchaseStatus(platform: "jd"), "on")
    }
}

extension AgentWiringTests {
    func testGuideFallbackReportsWithoutNavigation() {
        let router = Router(pendingStore: PendingActionStore(backend: MemoryPendingBackend())) {
            GuardState(privacyState: .consented, updateState: .ok, sessionState: .guest,
                       environmentSettled: true, appVersion: "1.0.0", isDebugBuild: false)
        }
        let client = makeClient()
        let chat = AppAgentSession(router: router).resolve(
            client: client, owner: client.currentOwnership(credentialsReadable: true),
            availability: enabled, entry: RouteDestination(route: "AgentChat")
        )
        var reports: [String] = []
        router.onEntryBlocked = { reports.append($0 + "/" + $1.rawValue) }
        chat.onBlockedGuide?("Withdraw")
        chat.onBlockedGuide?("do-not-record")
        XCTAssertEqual(reports, ["Withdraw/in_app"])
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertNil(router.lastDecision)
    }
}
