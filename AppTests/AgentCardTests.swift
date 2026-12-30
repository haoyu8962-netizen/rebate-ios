import Agent
@testable import AgentCore
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import Generated
import Router
import Session
import SwiftUI
import UIKit
import XCTest

/// AI 对话里的订单、收益、登录、客服、页面引导卡，以及拒绝单独同意后的页面。只用夹具服务器，不发真实请求。
@MainActor
final class AgentCardTests: XCTestCase {
    private struct FixtureDevice: DeviceCredentials {
        var deviceId: String? = "agent-card-device"
        var installSecret: String? {
            deviceId
        }
    }

    private struct PromptCase {
        let type: String
        let data: String
        let button: String
        let action: AgentCardAction
    }

    private let availability = AgentAvailability(config: """
    {"agent":{"enabled":true},"features":{"flags":{"agent.entry.visible":true}},
     "legal":{"ai_third_party":{"version":1}}}
    """)
    private let live = """
    {"as_of":"2026-10-12T10:03:00+08:00","withdrawable_fen":234,"estimated_total_fen":5678,
     "next_credit_period":"2026-10","credit_overdue":false,
     "latest_withdrawal":{"title_key":"withdrawal_status.PENDING_REVIEW.label","amount_fen":1000},
     "actions":[{"route":"Wallet","text_key":"agent.earnings.open_wallet"},
                {"route":"WithdrawRecords","text_key":"agent.earnings.open_records"}]}
    """
    private let past = """
    {"as_of":"2026-10-12T10:03:00+08:00",
     "actions":[{"route":"Wallet","text_key":"agent.earnings.open_wallet"},
                {"route":"WithdrawRecords","text_key":"agent.earnings.open_records"}]}
    """
    private let order = """
    {"order_id":"o1","platform":"jd","title":"洗衣液 3kg","is_other_product":false,"display_status":"WAITING",
     "reason":null,"est_rebate_fen":450,"expected_credit_period":"2026-10"}
    """

    private var canvas: A11yCanvas?

    override func setUp() async throws {
        AppStubProtocol.reset()
        try A11yTree.enable(self)
    }

    override func tearDown() async throws {
        canvas?.close()
        canvas = nil
        AppStubProtocol.reset()
    }

    private func text(_ key: String) -> String {
        AgentDraftTexts.feedback[key] ?? AgentDraftTexts.page[key] ?? AppSearchTexts().text(key)
    }

    private func show(
        _ cards: [(String, String)], hidden: Bool = false, size: DynamicTypeSize = .large, width: CGFloat = 390,
        act: @escaping (AgentCardAction) -> Void = { _ in }
    ) async -> A11yCanvas {
        let items = cards.enumerated().map { index, card in
            """
            {"card_id":"c\(index)","type":"\(card.0)","schema_version":1,"fallback_text":"降级文案","data":\(card.1)}
            """
        }.joined(separator: ",")
        let history = """
        {"code":0,"msg":"","trace_id":"t","data":{"expired":false,"items":[
         {"message_id":"a","role":"assistant","text":"","cards":[\(items)]}]}}
        """
        let current = #"{"code":0,"msg":"","data":{"session":{"session_id":"s"}},"trace_id":"t"}"#
        AppStubProtocol.install { .json(status: 200, body: $0.path.hasSuffix("/current") ? current : history) }
        return await mount(hidden: hidden, size: size, width: width, act: act).1
    }

    private func mount(
        hidden: Bool = false, size: DynamicTypeSize = .large, width: CGFloat = 390,
        consent: [String: String] = [:], act: @escaping (AgentCardAction) -> Void = { _ in }
    ) async -> (AgentChatController, A11yCanvas) {
        let client = ApiClient(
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
        let chat = AgentChatController(client: client, owner: client.currentOwnership(credentialsReadable: true),
                                       availability: availability)
        await chat.open()
        // 固定在 2026-10-12，月份写法不随运行日期变化。
        let builder = AgentCardBuilder(hidden: hidden, now: { 1_791_770_580_000 }, act: act)
        let actions = AgentActions(
            text: text, search: { _ in }, quota: { _ in }, open: { _ in }, buy: { _ in }, prepare: { _, data in data },
            consent: consent, card: { builder.content($0) }
        )
        let page = A11yCanvas(AnyView(AgentScreen(chat: chat, actions: actions)), width: width, size: size)
        canvas = page
        await page.pump()
        keep(page, "\(name)-\(hidden)-\(size)-\(Int(width))")
        return (chat, page)
    }

    /// 附在测试结果里给人看，不当基准比对。
    private func keep(_ page: A11yCanvas, _ name: String) {
        let image = UIGraphicsImageRenderer(bounds: page.window.bounds).image { _ in
            page.window.drawHierarchy(in: page.window.bounds, afterScreenUpdates: true)
        }
        let shot = XCTAttachment(image: image)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func labels(_ page: A11yCanvas) -> String {
        A11yTree.elements(page.root).map(\.label).joined(separator: "\n")
    }

    private func tap(_ title: String, in page: A11yCanvas) throws {
        let button = try XCTUnwrap(A11yTree.elements(page.root).first { $0.isButton && $0.label == title },
                                   title + "\n" + labels(page))
        XCTAssertGreaterThanOrEqual(button.frame.height, CouliHitTarget.minimum - 0.5, button.description)
        XCTAssertTrue(A11yTree.activate(button))
    }

    func testOrderCardShowsServerFieldsAndOpensThatOrder() async throws {
        var taps: [AgentCardAction] = []
        let page = await show([("order_status", order)]) { taps.append($0) }
        let spoken = labels(page)
        for part in ["京东", "洗衣液 3kg", "已收货，等待联盟结算", "预计 10 月结算"] {
            XCTAssertTrue(spoken.contains(part), part + "\n" + spoken)
        }
        XCTAssertTrue(spoken.contains("4.5"), spoken)
        XCTAssertFalse(spoken.contains("降级文案"))
        XCTAssertTrue(taps.isEmpty, "不自动打开")
        try tap("查看订单", in: page)
        XCTAssertEqual(taps, [.order("o1")])
    }

    func testEarningsCardButtonsAndHiddenAmounts() async throws {
        var taps: [AgentCardAction] = []
        let page = await show([("earnings_summary", live)]) { taps.append($0) }
        let spoken = labels(page)
        for part in ["可提现余额", "2.34", "预估收益", "56.78", "最早预计 10 月结算", "审核中", "更新于 10:03"] {
            XCTAssertTrue(spoken.contains(part), part + "\n" + spoken)
        }
        try tap(text("agent.earnings.open_records"), in: page)
        try tap(text("agent.earnings.open_wallet"), in: page)
        XCTAssertEqual(taps, [.guide("WithdrawRecords"), .guide("Wallet")])
        page.close()

        let masked = await labels(show([("earnings_summary", live), ("order_status", order)], hidden: true))
        for amount in ["2.34", "56.78", "4.5", "10 元", "¥10"] {
            XCTAssertFalse(masked.contains(amount), "隐藏金额时读屏也不能读出 \(amount)\n" + masked)
        }
        XCTAssertTrue(masked.contains("审核中"))
    }

    func testPastEarningsShowNoAmount() async {
        let spoken = await labels(show([("earnings_summary", past)]))
        XCTAssertTrue(spoken.contains(text("agent.earnings.history")), spoken)
        XCTAssertFalse(spoken.contains("可提现余额"), spoken)
        XCTAssertFalse(spoken.contains("¥"), spoken)
    }

    func testPromptCardsRunOnlyTheirOwnAction() async throws {
        let auth = #"{"platform":null,"reason":"%@","resume_link_id":null}"#
        let cases: [PromptCase] = [
            .init(type: "auth_required", data: auth.replacingOccurrences(of: "%@", with: "login"),
                  button: "agent.login", action: .login),
            .init(type: "auth_required", data: auth.replacingOccurrences(of: "%@", with: "bind_phone"),
                  button: "agent.bind_phone", action: .bindPhone),
            .init(type: "handoff", data: #"{"entry":"kf","summary":"s"}"#,
                  button: "agent.card.handoff.title", action: .service),
            .init(type: "page_guide", data: #"{"route":"AuthManage","text_key":"agent.guide.AuthManage"}"#,
                  button: "agent.guide.open", action: .guide("AuthManage")),
        ]
        for item in cases {
            var taps: [AgentCardAction] = []
            let page = await show([(item.type, item.data)]) { taps.append($0) }
            try tap(text(item.button), in: page)
            XCTAssertEqual(taps, [item.action])
            page.close()
        }
    }

    func testUnknownOrBrokenCardsKeepTheServerFallbackWithoutButtons() async {
        let page = await show([
            ("page_guide", #"{"route":"Settings","text_key":"agent.guide.Settings"}"#), ("claim_draft", "{}"),
        ])
        XCTAssertEqual(A11yTree.elements(page.root).filter { $0.label == "降级文案" }.count, 2, labels(page))
        XCTAssertNil(A11yTree.node("agent.card.action", in: page.root))
    }

    func testGuideRoutesAllPassTheAgentEntryGuard() {
        for route in ["Wallet", "WithdrawRecords", "AuthManage", "OrderList", "InviteShare", "Messages"] {
            XCTAssertEqual(Routes.spec(route)?.agentGuide, true, route)
            XCTAssertFalse((DefaultTexts.text("agent.guide." + route) ?? "").isEmpty, route)
        }
    }

    func testCardsAtLargeTypeOnNarrowScreen() async {
        let page = await show([("order_status", order), ("earnings_summary", live)], size: .accessibility3, width: 320)
        for node in A11yTree.elements(page.root) where node.isButton {
            XCTAssertLessThanOrEqual(node.frame.maxX, 320.5, node.description)
        }
    }

    func testDeclinedConsentShowsOnlyExplanationAndWayBack() async throws {
        AppStubProtocol.install { _ in
            .json(status: 200, body: """
            {"code":10004,"msg":"","data":{"consent_type":"ai_third_party"},"trace_id":"t"}
            """)
        }
        let (chat, page) = await mount(consent: AgentDraftTexts.consent)
        XCTAssertTrue(chat.needsConsent, "首次进入就弹单独同意")
        await chat.answerConsent(false)
        let shown = await page.wait { nodes in nodes.contains { $0.label == self.text("agent.draft.consent_again") } }
        XCTAssertTrue(shown, labels(page))
        keep(page, name + "-declined")
        XCTAssertNil(A11yTree.node("agent.input", in: page.root), "没有同意就没有输入框")
        XCTAssertNil(A11yTree.node("agent.new", in: page.root))
        try tap(text("agent.draft.consent_again"), in: page)
        XCTAssertTrue(chat.needsConsent)
    }
}

/// 同意弹窗里的按钮：点【暂不使用】才向服务端登记，没有表态就离开不登记（BR-AI-13）。
extension AgentCardTests {
    private var consentRequests: Int {
        AppStubProtocol.requests.filter { $0.path == "/v1/consents" }.count
    }

    /// 打开页面，点弹窗里的一个按钮，等页面停到说明页。
    private func leaveSheet(consent: [String: String], tapping title: String) async throws -> AgentChatController {
        AppStubProtocol.install { request in
            request.path == "/v1/consents" ? .json(status: 200, body: #"{"code":0,"msg":"","data":{},"trace_id":"t"}"#)
                : .json(status: 200, body: """
                {"code":10004,"msg":"","data":{"consent_type":"ai_third_party"},"trace_id":"t"}
                """)
        }
        let (chat, page) = await mount(consent: consent)
        var button: A11yNode?
        for _ in 0..<60 where button == nil {
            await page.pump()
            if let sheet = page.window.rootViewController?.presentedViewController?.view {
                button = A11yTree.elements(sheet).first { $0.isButton && $0.label == title }
            }
        }
        try XCTAssertTrue(A11yTree.activate(XCTUnwrap(button, "弹窗里没有「\(title)」")))
        for _ in 0..<60 where !chat.consentDeclined || consentRequests == 0 {
            await page.pump()
        }
        XCTAssertTrue(chat.consentDeclined && !chat.needsConsent)
        return chat
    }

    func testTappingDeclineInTheSheetSendsOneRecord() async throws {
        let title = try XCTUnwrap(AgentDraftTexts.consent["decline"])
        _ = try await leaveSheet(consent: AgentDraftTexts.consent, tapping: title)
        XCTAssertEqual(consentRequests, 1)
    }

    func testClosingTheSheetWithoutConsentTextSendsNoRecord() async throws {
        _ = try await leaveSheet(consent: [:], tapping: text("agent.report.close"))
        XCTAssertEqual(consentRequests, 0, "没看到同意正文，不能算表态")
    }
}

@MainActor
final class AgentDiagnosticWiringTests: XCTestCase {
    func testOnlyContractFieldsGoToAgentEvents() {
        let run = UUID().uuidString
        let message = UUID().uuidString
        func event(_ issue: AgentStreamDiagnostic.Issue) -> TrackEvent {
            let diagnostic = AgentStreamDiagnostic(runID: run, messageID: message, issue: issue)
            let value = AppAgentSession.event(diagnostic, configVersion: "47")
            XCTAssertEqual(value.page, "AgentChat")
            XCTAssertEqual(value.fields["config_version"], .string("47"))
            XCTAssertEqual(value.fields["run_id"], .string(run))
            XCTAssertEqual(value.fields["message_id"], .string(message))
            XCTAssertTrue(value.missingRequired.isEmpty)
            return value
        }
        let gap = event(.sequenceGap(expected: 3, received: 5))
        XCTAssertEqual(gap.name, "agent_stream_seq_gap")
        XCTAssertEqual(gap.fields["expected"], .integer(3))
        XCTAssertEqual(gap.fields["received"], .integer(5))
        XCTAssertEqual(gap.fields.count, 8)
        let oversize = event(.frameTooLarge)
        XCTAssertEqual(oversize.name, "agent_stream_frame_too_large")
        XCTAssertEqual(Set(oversize.fields.keys), ["run_id", "message_id", "schema_version",
                                                   "bridge_version", "config_version", "h5_release"])
        for kind in [AgentStreamDiagnostic.Limit.cards, .frames, .text] {
            let limit = event(.limit(kind))
            XCTAssertEqual(limit.name, "agent_stream_limit")
            XCTAssertEqual(limit.fields["kind"], .string(String(describing: kind)))
            XCTAssertEqual(limit.fields.count, 7)
        }
        let unknown = event(.unknownEvent("new.event"))
        XCTAssertEqual(unknown.name, "agent_stream_unknown_event")
        XCTAssertEqual(unknown.fields["type"], .string("new.event"))
        XCTAssertEqual(unknown.fields.count, 7)
    }
}

extension AppClientCoreWiringTests {
    func testOnlyCurrentAgentSessionMayReportAndWithdrawalRemovesDiagnostics() {
        let fixture = makeFixture(consented: true)
        let client = fixture.network.client
        let owner = client.currentOwnership(credentialsReadable: true)
        let session = AppAgentSession(tracker: fixture.tracker)
        let enabled = AgentAvailability(config: """
        {"agent":{"enabled":true,"whitelist_only":true},
         "features":{"flags":{"agent.entry.visible":true}},"legal":{"ai_third_party":{"version":1}}}
        """)
        let chat = session.resolve(client: client, owner: owner, availability: enabled,
                                   entry: RouteDestination(route: "AgentChat"))
        let issue = AgentStreamDiagnostic(runID: nil, messageID: nil, issue: .limit(.text))
        chat.onStreamDiagnostic?(issue)
        XCTAssertEqual(fixture.tracker.queue?.queueSize, 1)
        client.invalidateSessions()
        XCTAssertNotEqual(client.currentOwnership(credentialsReadable: true), owner)
        chat.onStreamDiagnostic?(issue)
        XCTAssertEqual(fixture.tracker.queue?.queueSize, 1)
        fixture.privacy.withdraw()
        chat.onStreamDiagnostic?(issue)
        XCTAssertEqual(fixture.tracker.queue?.queueSize, 0)
    }
}
