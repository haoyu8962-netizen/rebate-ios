@testable import AgentCore
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import Me
import MeCore
import Router
import SwiftUI
import XCTest

/// 隐私中心【撤回 AI 服务同意】（BR-AI-13）：真实 App 组装 + 生产接线，只用夹具服务器。
@MainActor
final class PrivacyAiConsentTests: PrivacyVisualTestCase {
    private let agent = AppAgentSession()
    private let row = "privacy.aiConsent.withdraw"
    private var shape = Canvas()
    private let agreed = #"{"session":null}"#

    private var root: NSObject {
        get throws {
            let host = try XCTUnwrap(page?.window?.rootViewController)
            return try XCTUnwrap((host.presentedViewController ?? host).view)
        }
    }

    private func labels() throws -> [String] {
        try A11yTree.elements(root).map(\.label)
    }

    private func tap(_ label: String) throws {
        let shown = try labels()
        let node = try XCTUnwrap(A11yTree.elements(root).first { $0.isButton && $0.label == label },
                                 "\(label) 不在：\(shown)")
        XCTAssertGreaterThanOrEqual(node.frame.height, CouliHitTarget.minimum - 0.5)
        XCTAssertTrue(A11yTree.activate(node))
    }

    private func sessionReads() -> Int {
        WalletStubProtocol.requests("GET", "/v1/agent/sessions/current").count
    }

    /// 打开隐私中心，外面套 RootView 同一个 `AgentWithdrawHost`。
    private func open(level: Level = .member, assistant: Bool = true, size: DynamicTypeSize = .large)
        async throws -> SettingsVisualHost {
        try A11yTree.enable(self)
        let canvas = Canvas(width: size == .large ? 390 : 320, height: 1200, size: size)
        shape = canvas
        let host = try fresh(Setup(level: level, canvas: canvas, push: "not_asked"))
        host.fixture.me.deviceId = { "device-fixture-0001" }
        let data = try Data(PrivacyVisualData.config(kf: nil, filing: "").utf8)
        var config = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var assistantConfig = config["agent"] as? [String: Any] ?? [:]
        assistantConfig["enabled"] = assistant
        assistantConfig["whitelist_only"] = false
        config["agent"] = assistantConfig
        config["features"] = ["flags": ["agent.entry.visible": assistant]]
        var legal = config["legal"] as? [String: Any] ?? [:]
        legal["ai_third_party"] = ["version": 7]
        config["legal"] = legal
        host.script.ok("GET /v1/config", MeSamples.json(config))
        host.fixture.config.startIfSettled(.settled)
        if level != .basic {
            await waitUntil("配置没有拉到") {
                (host.fixture.me.configObject("agent") as? [String: Any])?[PrivacyVisualData.marker] != nil
            }
            XCTAssertEqual(host.fixture.config.agentAccess.available, assistant, "前提：AI 助手开关")
        }
        return host
    }

    private func mount(_ host: SettingsVisualHost) async throws {
        let center = try XCTUnwrap(host.fixture.open("PrivacyCenter"))
        let environment = EnvironmentStore(defaultEnvironment: .test, defaults: UserDefaults(),
                                           registry: .init(cleaners: []))
        host.mountScreen(AnyView(
            center.screen().modifier(AgentWithdrawHost(agent.withdrawal))
                .environmentObject(host.fixture.config).environmentObject(host.fixture.routing.privacy)
                .environmentObject(environment).environmentObject(host.fixture.login)
                .environmentObject(host.fixture.me)
        ), canvas: shape)
        try await Task.sleep(nanoseconds: 800_000_000)
    }

    private func keep(_ name: String) async throws {
        let shot = try await XCTAttachment(image: frame())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testConsentedUserWithdrawsAfterConfirmingAndChatIsCleared() async throws {
        let host = try await open()
        host.script.ok("GET /v1/agent/sessions/current", agreed)
        host.script.ok("POST /v1/consents", "{}")
        let client = host.fixture.client
        let chat = agent.resolve(client: client, owner: client.currentOwnership(credentialsReadable: true),
                                 availability: host.fixture.config.agentAccess,
                                 entry: RouteDestination(route: "AgentChat", params: [:]))
        chat.draft = "没发出的字"
        try await mount(host)
        try await keep("ai-consent-row")
        XCTAssertEqual(sessionReads(), 1)
        prepareAlert()
        try tap("撤回 AI 服务同意")
        await waitUntil("确认框没有出现") { self.agent.withdrawal.confirming }
        _ = try await confirmation("撤回 AI 服务同意？", action: "撤回")
        try await keep("ai-consent-dialog")
        XCTAssertEqual(consentRecords, 0, "没确认前不发送")
        // #24 test-change：系统 UIAlertAction 不支持进程内 accessibilityActivate；真点两种选择见
        // PrivacyVisualUITests.testAgentWithdrawalIsSeparateAndRequiresExplicitConfirmation。
        // 本组继续量原生按钮和正文，按本次编号确认并检查真实客户端请求。
        let request = try XCTUnwrap(agent.withdrawal.confirmationID)
        let pending = try XCTUnwrap(agent.withdrawal.confirm(request))
        XCTAssertNil(agent.withdrawal.confirm(request))
        await pending.value
        await waitUntil("撤回没有发出") { self.consentRecords == 1 }
        let sent = try XCTUnwrap(WalletStubProtocol.requests("POST", "/v1/consents").first).json
        XCTAssertEqual(sent["type"] as? String, "ai_third_party")
        XCTAssertEqual(sent["accepted"] as? Bool, false)
        XCTAssertEqual(sent["version"] as? Int, 7)
        XCTAssertEqual(sent["channel"] as? String, "privacy_center")
        await waitUntil("对话没有清空") { chat.consentDeclined }
        XCTAssertTrue(chat.draft.isEmpty)
        await waitUntil("撤回后这一行还在") {
            ((try? self.labels()) ?? []).contains("撤回 AI 服务同意") == false
        }
        XCTAssertEqual(host.fixture.me.identity().level, MeLevel.member, "只撤 AI 同意，不退出登录")
        XCTAssertEqual(withdrawRecords, 0, "不能误撤隐私同意")
    }

    func testCancelKeepsConsent() async throws {
        let host = try await open()
        host.script.ok("GET /v1/agent/sessions/current", agreed)
        try await mount(host)
        prepareAlert()
        try tap("撤回 AI 服务同意")
        await waitUntil("确认框没有出现") { self.agent.withdrawal.confirming }
        _ = try await confirmation("撤回 AI 服务同意？", action: "撤回")
        try await keep("ai-consent-cancel")
        let request = try XCTUnwrap(agent.withdrawal.confirmationID)
        agent.withdrawal.cancel(request)
        XCTAssertNil(agent.withdrawal.confirm(request))
        XCTAssertFalse(agent.withdrawal.confirming)
        XCTAssertEqual(consentRecords, 0)
        XCTAssertTrue(agent.withdrawal.visible)
    }

    func testRowIsAbsentWhenAssistantClosedOrBasicModeAndNothingIsRequested() async throws {
        for (level, assistant) in [(Level.member, false), (.basic, true)] {
            let host = try await open(level: level, assistant: assistant)
            host.script.ok("GET /v1/agent/sessions/current", agreed)
            try await mount(host)
            XCTAssertFalse(try labels().contains("撤回 AI 服务同意"))
            XCTAssertEqual(sessionReads(), 0)
        }
    }

    /// 冷启动、刚登录就进隐私中心：配置晚到，停在本页也要重新查并出现入口。
    func testRowAppearsWhenConfigArrivesWhileThePageIsOpen() async throws {
        let host = try await open(assistant: false)
        host.script.ok("GET /v1/agent/sessions/current", agreed)
        try await mount(host)
        XCTAssertFalse(try labels().contains("撤回 AI 服务同意"))
        XCTAssertEqual(sessionReads(), 0)

        let current = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(host.fixture.config.snapshotJson.utf8)
        ) as? [String: Any])
        var config = current
        var assistant = config["agent"] as? [String: Any] ?? [:]
        assistant["enabled"] = true
        config["agent"] = assistant
        config["features"] = ["flags": ["agent.entry.visible": true]]
        host.script.ok("GET /v1/config", MeSamples.json(config))
        host.fixture.config.requestFresh()
        await waitUntil("配置没有更新") { host.fixture.config.agentAccess.available }
        await waitUntil("入口没有出现") {
            ((try? self.labels()) ?? []).contains("撤回 AI 服务同意")
        }
        XCTAssertEqual(sessionReads(), 1)
    }

    func testRowFitsLargeTypeOnNarrowScreen() async throws {
        let host = try await open(size: .accessibility3)
        host.script.ok("GET /v1/agent/sessions/current", agreed)
        try await mount(host)
        try await keep("ai-consent-large")
        XCTAssertEqual(page?.window?.bounds.width, 320, "前提：窄屏")
        let node = try XCTUnwrap(A11yTree.elements(root).first { $0.label == "撤回 AI 服务同意" })
        XCTAssertLessThanOrEqual(node.frame.maxX, 320.5)
        prepareAlert()
        try tap("撤回 AI 服务同意")
        let alert = try await confirmation("撤回 AI 服务同意？", action: "撤回")
        XCTAssertTrue(alert.controller.traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
        XCTAssertFalse(alert.primary.intersects(alert.cancel))
        XCTAssertEqual(consentRecords, 0)
        try await keep("ai-consent-large-dialog")
    }
}
