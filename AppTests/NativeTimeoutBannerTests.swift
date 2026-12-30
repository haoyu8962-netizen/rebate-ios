import Clipboard
@testable import Couli
import Foundation
import Product
import ProductSearch
import Purchase
import Router
import SwiftUI
import Trade
import XCTest

/// 规划 03 §4.5。购买超时后，榜单、收藏、AI 页和链接落地页都要在页面上给出唯一的【重试】，点按沿用原请求与原键。
/// 购买和重试都从无障碍树点真实按钮，HTTP 只走 WalletStubProtocol。
///
/// 旧实现下榜单、收藏、AI 三条应失败。落地页一条旧实现就应通过，因为 LinkLandingContent 的 ProductPurchaseBar
/// 已自带超时条。它防止在浮层里再加一条后，同页出现两个【重试】。
@MainActor
final class NativeTimeoutBannerTests: SearchPurchaseLoginCase {
    private struct Stage {
        let app: MeAppFixture
        let search: AppSearch
        let clipboard: AppClipboard
        let destination: RouteDestination
    }

    private let config = """
    {"kf":{},"agent":{"enabled":true,"whitelist_only":false},"legal":{"ai_third_party":{"version":1}},
     "features":{"rank_platforms":["taobao"],"flags":{"agent.entry.visible":true},
      "search_status":{"taobao":"on","jd":"on","pdd":"off"},
      "platform_status":{"taobao":"on","jd":"on","pdd":"not_launched"}}}
    """

    private var card: TradeObject {
        [
            "card_id": "c2", "product_key": "tb:milk", "platform": "taobao", "link_id": "L1", "title": "本机样例牛奶",
            "availability": "ok", "price_fen": 5600, "coupon_fen": 1000, "final_price_fen": 4600,
            "rebate_basis": "normal", "rebate_min_fen": 120, "rebate_max_fen": 120, "est_net_price_fen": NSNull(),
            "item_ref": NSNull(), "image": NSNull(), "shop_name": NSNull(), "shop_type": NSNull(),
            "spec_text": NSNull(), "ad_label": NSNull(), "tlj": NSNull(), "is_presale": false, "stale": false,
            "age_sec": 3, "quoted_at": "2026-10-02T09:30:00+08:00", "source": "taobao_union",
            "match_tag": "matched", "benefit_tags": [String](), "disclaimer_keys": [String](),
            "cta": ["text_key": "btn.buy"],
        ]
    }

    // MARK: - 装配

    private func stage(_ destination: RouteDestination) async throws -> Stage {
        try A11yTree.enable(self)
        script.ok("GET /v1/config", config)
        script.on("POST " + path, .disconnect)
        let app = make()
        await app.loadConfig()
        await waitUntil("本机配置没有生效") {
            app.config.agentAccess.available && app.me.rankPlatforms == ["taobao"]
        }
        let search = mounted(app)
        let clipboard = AppClipboard(
            system: FakeSystemClipboard(), store: MemoryClipboardHashStore(), api: FakeParseApi(), router: app.router,
            deps: AppClipboard.Deps(
                privacy: { .consented }, privacyPrompting: { false }, forceUpdate: { false }, configJson: { "{}" },
                guest: { false }, sessionGeneration: { 1 }, networkEpoch: { 1 }
            )
        )
        search.clipboard = clipboard
        app.router.path.append(destination)
        return Stage(app: app, search: search, clipboard: clipboard, destination: destination)
    }

    private func mount(_ content: some View, _ stage: Stage) -> A11yCanvas {
        let app = stage.app
        return A11yCanvas(AnyView(
            content
                .environmentObject(app.me).environmentObject(app.config).environmentObject(app.login)
                .environmentObject(app.router).environmentObject(app.routing.privacy)
                .environmentObject(app.routing.environment).environmentObject(stage.search)
                .environmentObject(stage.clipboard).environmentObject(AppAgentSession())
        ))
    }

    /// 真实的 DiscoveryShoppingPage。收藏路由未开放，列表读取会被 since.ios 拦下，所以收藏目的地也带平台取本机榜单数据。
    /// 页面、执行器、浮层和 spm 仍按收藏目的地走。
    private func checkDiscovery(_ route: String, spm: String) async throws {
        let row: TradeObject = ["rank": 1, "product_card": card]
        let payload: TradeObject = [
            "items": [row], "next_cursor": NSNull(), "categories": [String](), "channel": "sample",
            "notice_key": "rank.notice",
        ]
        script.ok("GET /v1/rank/hot", MeSamples.json(payload))
        let stage = try await stage(RouteDestination(route: route))
        let page = DiscoveryShoppingPage(
            destination: stage.destination, platforms: ["taobao"], initial: "taobao", me: stage.app.me,
            search: stage.search
        )
        try await check(stage, canvas: mount(page, stage), spm: spm)
    }

    // MARK: - 判据

    private func buttons(_ nodes: [A11yNode], prefix: String) -> [A11yNode] {
        nodes.filter { $0.isElement && $0.isButton && $0.label.hasPrefix(prefix) }
    }

    private func retries(_ nodes: [A11yNode]) -> [A11yNode] {
        nodes.filter { $0.isElement && $0.isButton && $0.label == "重试" }
    }

    /// 点购买，断连后停在超时。
    private func buy(_ stage: Stage, canvas: A11yCanvas, spm: String) async throws -> WalletStubProtocol.Recorded {
        let ready = await canvas.wait { self.buttons($0, prefix: "购买").count == 1 }
        XCTAssertTrue(ready, "页面没有唯一的购买按钮\n" + A11yTree.dump(A11yTree.nodes(canvas.root)))
        let button = try XCTUnwrap(buttons(A11yTree.nodes(canvas.root), prefix: "购买").first)
        XCTAssertTrue(retries(A11yTree.nodes(canvas.root)).isEmpty, "购买前不应有重试")
        XCTAssertTrue(A11yTree.activate(button))
        await waitUntil("购买没有发出") { self.requests("POST", self.path).count == 1 }
        let first = try XCTUnwrap(requests("POST", path).first)
        XCTAssertEqual(first.json["spm"] as? String, spm)
        let closed = await canvas.wait { nodes in !nodes.contains { $0.id == "purchase.opening" } }
        XCTAssertTrue(closed, "断连后加载层没有收起")
        XCTAssertEqual(stage.search.trade?.transactionBusy, true, "超时仍属同一次购买")
        return first
    }

    private func check(_ stage: Stage, canvas: A11yCanvas, spm: String) async throws {
        defer {
            canvas.close()
            stage.app.router.path.removeAll()
            withExtendedLifetime(stage) {}
        }
        let first = try await buy(stage, canvas: canvas, spm: spm)
        let key = try XCTUnwrap(first.header("Idempotency-Key"))
        _ = await canvas.wait { !self.retries($0).isEmpty }
        await canvas.pump(0.5)
        let nodes = A11yTree.nodes(canvas.root)
        let found = retries(nodes)
        guard found.count == 1, let retry = found.first else {
            return XCTFail("超时后应有且只有一个重试，实际 \(found.count) 个\n" + A11yTree.dump(nodes))
        }
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        XCTAssertFalse(retry.frame.isEmpty)
        XCTAssertTrue(canvas.window.bounds.insetBy(dx: -1, dy: -1).contains(retry.frame), retry.description)
        XCTAssertTrue(nodes.contains { $0.label.contains("网络不稳定，请重试") }, A11yTree.dump(nodes))
        XCTAssertEqual(requests("POST", path).count, 1, "用户点按前不能自动重发")

        script.fail("POST " + path, 50305)
        XCTAssertTrue(A11yTree.activate(retry))
        await waitUntil("点按重试没有发出请求") { self.requests("POST", self.path).count > 1 }
        let gone = await canvas.wait { nodes in
            self.retries(nodes).isEmpty && !nodes.contains { $0.id == "purchase.opening" }
        }
        XCTAssertTrue(gone, "重试有结果后超时条仍在")
        await quietWindow(0.2)
        let records = requests("POST", path)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.last?.header("Idempotency-Key"), key)
        XCTAssertEqual(records.last?.body, first.body)
        XCTAssertEqual(stage.app.router.path, [stage.destination], "重试不能离开发起页")
        XCTAssertNil(A11yTree.node("purchase.browser", in: canvas.root), "不能外跳")
    }

    // MARK: - 入口

    func testRankingTimeoutOffersOneRetryWithOriginalRequest() async throws {
        try await checkDiscovery(DiscoveryFeed.ranking, spm: "HotRankList.list.buy")
    }

    func testFavoritesTimeoutOffersOneRetryWithOriginalRequest() async throws {
        try await checkDiscovery(DiscoveryFeed.favorites, spm: "Favorites.list.buy")
    }

    func testAgentTimeoutOffersOneRetryWithOriginalRequest() async throws {
        let list: TradeObject = [
            "card_id": "c1", "type": "product_list", "schema_version": 1, "fallback_text": "降级文案",
            "data": ["result_set_id": "set", "layout": "list", "items": [card]] as TradeObject,
        ]
        let reply: TradeObject = ["message_id": "a", "role": "assistant", "text": "", "cards": [list]]
        let history: TradeObject = ["expired": false, "items": [reply]]
        script.ok("GET /v1/agent/sessions/current", #"{"session":{"session_id":"s"}}"#)
        script.ok("GET /v1/agent/sessions/s/messages", MeSamples.json(history))
        let stage = try await stage(RouteDestination(route: "AgentChat"))
        let page = AgentRouteView(destination: stage.destination)
        try await check(stage, canvas: mount(page, stage), spm: "AgentChat.card.buy")
    }

    /// 落地页路由未开放，LinkLandingRouteView 只会停在加载态。这里用页面自己的执行器，按它的写法组合真实内容和浮层。
    func testLandingTimeoutKeepsExactlyOneRetryWithOriginalRequest() async throws {
        let stage = try await stage(RouteDestination(route: LinkLanding.route, params: ["link_id": .string("L1")]))
        let model = AppLinkLanding(destination: stage.destination, search: stage.search, me: stage.app.me)
        defer { withExtendedLifetime(model) {} }
        let purchase = try XCTUnwrap(model.purchase)
        let payload: TradeObject = [
            "link_kind": "share", "viewer_is_sharer": false, "product_card": card,
            "quoted_at": "2026-10-02T09:30:00+08:00",
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let landing = try XCTUnwrap(LinkLanding(data: data, requested: "L1", signedIn: true))
        let texts = stage.search.texts
        let page = LinkLandingContent(
            page: landing, texts: texts, status: stage.search.purchaseStatus.purchase(platform: landing.platform),
            purchase: purchase, buy: { _ in purchase.buy(landing.card, spm: "LinkLanding.card.buy") }
        )
        .purchaseOverlay(purchase, texts: texts, host: .linkLanding)
        try await check(stage, canvas: mount(page, stage), spm: "LinkLanding.card.buy")
    }
}
