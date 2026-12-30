import Agent
import AgentCore
import ClientCore
import Config
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import ProductSearch
import Router
import Session
import SwiftUI
import UIKit
import XCTest

/// UI-r3 助手页：标题栏的新对话 / 说明两个图标、欢迎区示例、输入区上方的快捷入口。
/// 读屏双击触发按钮（不靠坐标），只用夹具服务器，不发真实请求。
@MainActor
final class AgentScreenTests: XCTestCase {
    private struct FixtureDevice: DeviceCredentials {
        var deviceId: String? = "agent-screen-device"
        var installSecret: String? {
            deviceId
        }
    }

    private let availability = AgentAvailability(config: """
    {"agent":{"enabled":true,"whitelist_only":true,"examples":["看看蓝牙耳机","帮我比比两款扫地机"],
      "filing_text":"备案说明示例"},
     "features":{"flags":{"agent.entry.visible":true}},"legal":{"ai_third_party":{"version":1}}}
    """)

    private let emptySession = #"{"code":0,"msg":"","data":{"session":null},"trace_id":"t"}"#
    private let history = """
    {"code":0,"msg":"","trace_id":"t","data":{"expired":false,"items":[
     {"message_id":"u","role":"user","text":"看看耳机"},
     {"message_id":"a","role":"assistant","text":"这两款可以比较一下。"}]}}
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

    /// 与 AgentRouteView 同一取词顺序：反馈草稿 → 页面草稿 → 文案字典。
    private func text(_ key: String) -> String {
        AgentDraftTexts.feedback[key] ?? AgentDraftTexts.page[key] ?? AppSearchTexts().text(key)
    }

    private func actions(shortcutTaps: @escaping (String) -> Void = { _ in }) -> AgentActions {
        AgentActions(
            text: text,
            search: { _ in XCTFail("unexpected search") }, quota: { _ in XCTFail("unexpected quota") },
            open: { _ in XCTFail("unexpected open") }, buy: { _ in XCTFail("unexpected purchase") },
            prepare: { _, data in data }, consent: [:],
            shortcuts: [
                AgentShortcut(id: "agent.chip.help", title: "订单帮助", icon: .help) { shortcutTaps("help") },
                AgentShortcut(id: "agent.chip.wallet", title: "查余额", icon: .wallet) { shortcutTaps("wallet") },
            ]
        )
    }

    private func mount(_ chat: AgentChatController, _ actions: AgentActions,
                       size: DynamicTypeSize = .large, width: CGFloat = 390) async -> A11yCanvas {
        let page = A11yCanvas(AnyView(AgentScreen(chat: chat, actions: actions)), width: width, size: size)
        canvas = page
        await page.pump()
        return page
    }

    private func openedChat(reply: @escaping (String) -> String?) async -> AgentChatController {
        let session = emptySession
        AppStubProtocol.install { request in
            .json(status: 200, body: reply(request.path) ?? session)
        }
        let client = makeClient()
        let chat = AgentChatController(client: client, owner: client.currentOwnership(credentialsReadable: true),
                                       availability: availability)
        await chat.open()
        return chat
    }

    // MARK: - 标题栏

    func testHeaderHasNewChatAndInfoIconButtonsWithSpokenNamesAndFullTargets() async throws {
        let chat = await openedChat { _ in nil }
        let page = await mount(chat, actions())
        let new = try XCTUnwrap(A11yTree.node("agent.new", in: page.root), A11yTree.dump(A11yTree.nodes(page.root)))
        let info = try XCTUnwrap(A11yTree.node("agent.info", in: page.root))
        // 两个都是纯图标：读屏要读出名字，且是按钮。
        XCTAssertEqual(new.label, text("agent.new_chat"))
        XCTAssertEqual(info.label, text("agent.draft.info"))
        XCTAssertTrue(new.isButton)
        XCTAssertTrue(info.isButton)
        // couliHitTarget：命中区不小于 44（新稿两枚图标约 24pt，靠命中区补足）。
        for node in [new, info] {
            XCTAssertGreaterThanOrEqual(node.frame.width, CouliHitTarget.minimum - 0.5, node.description)
            XCTAssertGreaterThanOrEqual(node.frame.height, CouliHitTarget.minimum - 0.5, node.description)
        }
        // 同一行，新对话在说明左边，互不重叠。
        XCTAssertEqual(new.frame.midY, info.frame.midY, accuracy: 1)
        XCTAssertLessThanOrEqual(new.frame.maxX, info.frame.minX + 0.5)
        // 标题是读屏标题，读在两个图标前面。
        let title = try XCTUnwrap(A11yTree.elements(page.root).first { $0.label == text("agent.draft.title") })
        XCTAssertTrue(title.isHeader)
        XCTAssertLessThan(title.frame.minX, new.frame.minX)
    }

    func testNewChatClearsHistoryBackToWelcomeWithoutAnyRequest() async throws {
        let reply = history
        let current = #"{"code":0,"msg":"","data":{"session":{"session_id":"s"}},"trace_id":"t"}"#
        let chat = await openedChat { path in path.hasSuffix("/current") ? current : reply }
        XCTAssertEqual(chat.messages.map(\.id), ["u", "a"], "前提：有历史消息")
        let page = await mount(chat, actions())
        XCTAssertNil(A11yTree.node("agent.welcome", in: page.root), "有历史时不显示欢迎区")
        let sent = AppStubProtocol.requests.count
        let new = try XCTUnwrap(A11yTree.node("agent.new", in: page.root))
        XCTAssertTrue(A11yTree.activate(new))
        let back = await page.wait { nodes in nodes.contains { $0.id == "agent.welcome" } }
        XCTAssertTrue(back, "新对话后回到欢迎区")
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertEqual(AppStubProtocol.requests.count, sent, "新对话只在本机清空，不发请求")
    }

    func testInfoSheetShowsAILabelCommissionAndFilingThenCloses() async throws {
        let chat = await openedChat { _ in nil }
        let page = await mount(chat, actions())
        // 备案说明在标题下也照常显示（说明弹层不是唯一出处）。
        XCTAssertNotNil(A11yTree.node("agent.filing", in: page.root))
        let info = try XCTUnwrap(A11yTree.node("agent.info", in: page.root))
        XCTAssertTrue(A11yTree.activate(info))
        let lines = [text("ai_label"), text("agent.disclaimer.commission"), "备案说明示例"]
        let shown = await page.wait { nodes in lines.allSatisfy { line in nodes.contains { $0.label == line } } }
        XCTAssertTrue(shown, "说明弹层要有 AI 生成标识、推广说明、备案：\n" + A11yTree.dump(A11yTree.nodes(page.root)))
        let heading = A11yTree.elements(page.root).first { $0.label == text("agent.name") && $0.isHeader }
        XCTAssertNotNil(heading, "弹层标题是读屏标题")
        XCTAssertNotNil(page.window.rootViewController?.presentedViewController, "说明以弹层呈现")
        let close = try XCTUnwrap(
            A11yTree.elements(page.root).first { $0.label == text("agent.report.close") && $0.isButton }
        )
        XCTAssertTrue(A11yTree.activate(close))
        let deadline = Date().addingTimeInterval(4)
        while page.window.rootViewController?.presentedViewController != nil, Date() < deadline {
            await page.pump(0.1)
        }
        XCTAssertNil(page.window.rootViewController?.presentedViewController, "【关闭】收起弹层")
        XCTAssertEqual(chat.messages.count, 0, "看说明不改对话")
    }

    // MARK: - 欢迎区与快捷入口

    func testWelcomeExamplesFillTheDraftWithoutSending() async throws {
        let chat = await openedChat { _ in nil }
        let page = await mount(chat, actions())
        XCTAssertNotNil(A11yTree.node("agent.welcome", in: page.root))
        let heading = A11yTree.elements(page.root).first { $0.label == text("agent.examples_title") }
        XCTAssertEqual(heading?.isHeader, true, "示例标题是读屏标题")
        let buttons = availability.examples.map { example in
            A11yTree.elements(page.root).first { $0.isButton && $0.label.contains(example) }
        }
        XCTAssertEqual(buttons.compactMap(\.self).count, 2, "每条服务端示例一行按钮")
        for row in buttons.compactMap(\.self) {
            XCTAssertGreaterThanOrEqual(row.frame.height, CouliHitTarget.minimum - 0.5, row.description)
        }
        let first = try XCTUnwrap(buttons[0])
        XCTAssertLessThan(first.frame.minY, try XCTUnwrap(buttons[1]).frame.minY, "按服务端顺序从上到下")
        let sent = AppStubProtocol.requests.count
        XCTAssertTrue(A11yTree.activate(first))
        await page.pump()
        XCTAssertEqual(chat.draft, availability.examples[0], "点示例只填进输入框")
        XCTAssertEqual(AppStubProtocol.requests.count, sent, "点示例不直接发送")
        XCTAssertTrue(chat.messages.isEmpty)
    }

    func testShortcutsFollowOrdersChipEachRunsItsOwnActionOnce() async throws {
        let chat = await openedChat { _ in nil }
        var taps: [String] = []
        let page = await mount(chat, actions { taps.append($0) })
        let orders = try XCTUnwrap(A11yTree.node("agent.chip.orders", in: page.root))
        let help = try XCTUnwrap(A11yTree.node("agent.chip.help", in: page.root))
        let wallet = try XCTUnwrap(A11yTree.node("agent.chip.wallet", in: page.root))
        XCTAssertLessThan(orders.frame.minX, help.frame.minX)
        XCTAssertLessThan(help.frame.minX, wallet.frame.minX)
        for chip in [orders, help, wallet] {
            XCTAssertTrue(chip.isButton, chip.description)
            XCTAssertGreaterThanOrEqual(chip.frame.height, CouliHitTarget.minimum - 0.5, chip.description)
        }
        XCTAssertTrue(A11yTree.activate(help))
        XCTAssertTrue(A11yTree.activate(wallet))
        await page.pump(0.2)
        XCTAssertEqual(taps, ["help", "wallet"])
        XCTAssertTrue(chat.messages.isEmpty, "跳转类快捷入口不发消息")
    }

    func testHeroArtHiddenAtAccessibilitySizes() async {
        let chat = await openedChat { _ in nil }
        var withArt = actions()
        withArt.heroArt = AnyView(Color.clear.couliProbe("agent.test.heroArt", role: "image"))
        for (size, shows) in [(DynamicTypeSize.large, true), (.accessibility3, false)] {
            let probes = A11yProbes()
            let page = A11yCanvas(AnyView(AgentScreen(chat: chat, actions: withArt)), width: 390, size: size,
                                  probe: probes.probe)
            await page.pump()
            XCTAssertEqual(probes["agent.test.heroArt"] != nil, shows, "\(size)：大字号下收起插画，给文字让位")
            XCTAssertNotNil(A11yTree.node("agent.welcome", in: page.root))
            page.close()
        }
    }
}

extension AgentScreenTests {
    private func productChat(quote: Bool) async -> AgentChatController {
        let current = #"{"code":0,"msg":"","data":{"session":{"session_id":"s"}},"trace_id":"t"}"#
        let card = quote ? """
        {"card_id":"q","type":"rebate_quote","schema_version":1,"fallback_text":"should not render",
         "data":{"product":{"platform":"jd","product_key":"jd:1","rebate_basis":"no_rebate","link_id":"private"},
         "tlj_kind":"unknown","material":null}}
        """ : """
        {"card_id":"c1","type":"product_list","schema_version":1,"fallback_text":"fallback",
         "data":{"result_set_id":"set","layout":"list","items":[
          {"card_id":"c2","product_key":"jd:1","platform":"jd","title":"耳机",
           "item_ref":null,"image":null,"shop_name":null,"shop_type":null,"est_net_price_fen":null,
           "benefit_tags":[],"spec_text":null,"is_presale":false,"tlj":null,"ad_label":null,
           "link_id":"link","quoted_at":"2026-10-06T10:00:00+08:00","stale":false,"age_sec":3,
           "source":"jd_union","disclaimer_keys":[],"availability":"ok","match_tag":"matched",
           "rebate_basis":"normal","rebate_min_fen":120,"rebate_max_fen":120,
           "final_price_fen":1300,"price_fen":1300,"coupon_fen":0,"cta":{"text_key":"btn.buy"}}]}}
        """
        let history = """
        {"code":0,"msg":"","trace_id":"t","data":{"expired":false,"items":[
          {"message_id":"u","role":"user","text":"「耳机」"},
          {"message_id":"a","role":"assistant","text":"","cards":[\(card)]}]}}
        """
        return await openedChat { $0.hasSuffix("/current") ? current : history }
    }

    private func keepNotice(_ page: A11yCanvas, _ name: String) {
        let image = UIGraphicsImageRenderer(bounds: page.window.bounds).image { _ in
            page.window.drawHierarchy(in: page.window.bounds, afterScreenUpdates: true)
        }
        let shot = XCTAttachment(image: image)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testInitialUnpromotedPasteOffersOnlySearchAndDoesNotNavigateBeforeTap() async throws {
        let chat = await productChat(quote: true)
        var actions = actions()
        var opened: [AgentProductNotice] = []
        actions.similar = { opened.append($0) }
        let page = await mount(chat, actions)
        let labels = A11yTree.elements(page.root).map(\.label)
        XCTAssertTrue(labels.contains(text("no_rebate.notice")), labels.description)
        XCTAssertFalse(labels.contains("should not render"))
        XCTAssertTrue(opened.isEmpty)
        XCTAssertNil(A11yTree.node("agent.unavailable.more", in: page.root))
        XCTAssertNil(A11yTree.node("agent.product", in: page.root))
        let button = try XCTUnwrap(A11yTree.element(labelled: text("clipboard.search_by_name"), in: page.root))
        XCTAssertTrue(button.isButton)
        XCTAssertGreaterThanOrEqual(button.frame.height, CouliHitTarget.minimum - 0.5)
        keepNotice(page, "agent-unpromoted")
        XCTAssertTrue(A11yTree.activate(button))
        await page.pump()
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(opened.first?.platform, "jd")
        XCTAssertNil(opened.first?.title)
        XCTAssertEqual(AppStubProtocol.requests.count, 2)
    }

    func testPurchaseStopAppendsAccessibleActionsAtNarrowLargeTextAndLeavesHistoryInPlace() async throws {
        let chat = await productChat(quote: false)
        let product = try XCTUnwrap(chat.messages.last?.cards.first?.products.first)
        let page = await mount(chat, actions(), size: .accessibility3, width: 320)
        let status = try XCTUnwrap(ProductStop(item: product.fields, reason: .jdUnsupported, duringPurchase: true))
        chat.appendPurchaseNotice(status, instance: product.instance)
        await page.pump(0.8)
        keepNotice(page, "agent-stopped-narrow")
        let nodes = A11yTree.elements(page.root)
        let more = try XCTUnwrap(nodes.first { $0.isButton && $0.label == text("agent.refresh_batch") })
        let similar = try XCTUnwrap(nodes.first { $0.isButton && $0.label == text("btn.search_similar") })
        XCTAssertFalse(more.frame.intersects(similar.frame))
        for action in [more, similar] {
            XCTAssertGreaterThanOrEqual(action.frame.height, CouliHitTarget.minimum - 0.5)
            XCTAssertGreaterThanOrEqual(action.frame.minX, -0.5)
            XCTAssertLessThanOrEqual(action.frame.maxX, page.window.frame.maxX + 0.5)
        }
        XCTAssertEqual(chat.messages.last?.cards.first?.products.first?.payload, product.payload)
        XCTAssertEqual(AppStubProtocol.requests.count, 2)
    }
}

extension AgentScreenTests {
    func testAgentFont200() async throws {
        for (width, dark) in [(CGFloat(320), false), (390, false), (390, true)] {
            let chat = await openedChat { _ in nil }
            let view = AgentScreen(chat: chat, actions: actions()).environment(\.colorScheme, dark ? .dark : .light)
            let page = A11yCanvas(AnyView(view), width: width, height: 1570, size: A11yCanvas.font200)
            defer { page.close() }
            page.window.overrideUserInterfaceStyle = dark ? .dark : .light
            await page.pump(0.8)
            for id in ["agent.input", "agent.send", "agent.new", "agent.info"] {
                let node = try XCTUnwrap(A11yTree.node(id, in: page.root), id)
                XCTAssertTrue(page.window.bounds.insetBy(dx: -1, dy: -1).contains(node.frame), node.description)
            }
            page.compareFont200("Agent-font200-w\(Int(width))-\(dark ? "dark" : "light")")
        }
    }
}

extension AgentScreenTests {
    /// #24 test-change：使用和实际装配一致的系统粘贴控件，不能把「查余额」半截留在普通字号屏幕外。
    func testAllShortcutsAndSystemPasteFitAtStandardText() async throws {
        let chat = await openedChat { _ in nil }
        var taps: [String] = []
        var shortcuts = actions { taps.append($0) }
        shortcuts.paste = AnyView(AgentPasteControl(enabled: true) { nil })
        for width: CGFloat in [375, 390, 402, 440, 768] {
            let page = await mount(chat, shortcuts, width: width)
            let entries = A11yTree.elements(page.root)
            let identifiers = ["agent.chip.orders", "agent.chip.help", "agent.chip.wallet"]
            let buttons = try identifiers.map { id in
                try XCTUnwrap(entries.first { $0.id == id }, "\(width) \(id) " + A11yTree.dump(entries))
            }
            var edge: CGFloat = 0
            for button in buttons {
                XCTAssertTrue(button.isButton)
                XCTAssertGreaterThanOrEqual(button.frame.minX, edge)
                XCTAssertGreaterThanOrEqual(button.frame.width, CouliHitTarget.minimum - 0.5)
                XCTAssertGreaterThanOrEqual(button.frame.height, CouliHitTarget.minimum - 0.5)
                XCTAssertLessThanOrEqual(button.frame.maxX, width, "\(width) \(button.id) \(button.frame)")
                edge = button.frame.maxX
            }
            XCTAssertTrue(A11yTree.activate(buttons[2]))
            await page.pump(0.1)
            page.close()
            canvas = nil
        }
        XCTAssertEqual(taps, Array(repeating: "wallet", count: 5))
        XCTAssertTrue(chat.messages.isEmpty)
    }
}
