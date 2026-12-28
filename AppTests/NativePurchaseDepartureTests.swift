@testable import Couli
import Foundation
import Generated
import Login
import Router
import SwiftUI
import Trade
import XCTest

/// 三个路由尚未开放 sinceIOS。只装配已存在的页面，收藏模拟会话失效后的游客点击。
/// 不修改路由表，不主张游客可进收藏。登录、协议、帮助和返回均走真实路由。
@MainActor
final class NativePurchaseDepartureTests: SearchPurchaseLoginCase {
    private struct Click {
        let page: AnyObject
        let purchase: OpenPurchaseController
        let spm: String
    }

    private func buy(_ source: RouteDestination, app: MeAppFixture, search: AppSearch) throws -> Click {
        let card: TradeObject = [
            "product_key": "tb:milk", "platform": "taobao", "availability": "ok", "link_id": "L1",
            "title": "本机样例牛奶", "price_fen": 5600, "coupon_fen": 1000, "final_price_fen": 4600,
            "rebate_basis": "normal", "rebate_min_fen": 120, "rebate_max_fen": 120,
        ]
        if source.route == LinkLanding.route {
            let page = AppLinkLanding(destination: source, search: search, me: app.me)
            let purchase = try XCTUnwrap(page.purchase)
            let payload: TradeObject = [
                "link_kind": "share", "viewer_is_sharer": false, "product_card": card,
                "quoted_at": "2026-10-02T09:30:00+08:00",
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let content = try XCTUnwrap(LinkLanding(data: data, requested: "L1", signedIn: false))
            // 落地页读取也受 sinceIOS 限制，在解析真实分享结构后从页面自己的执行器发起。
            purchase.buy(content.card, spm: "LinkLanding.card.buy")
            return Click(page: page, purchase: purchase, spm: "LinkLanding.card.buy")
        }
        let page = DiscoveryShopping(search: search, destination: source, client: app.client)
        let purchase = try XCTUnwrap(page.purchase)
        let ranked = source.route == DiscoveryFeed.ranking
        var feed = DiscoveryFeed(platform: ranked ? "taobao" : nil)
        let row: TradeObject = [
            "rank": 1, "product_card": card, "platform": "taobao", "product_key": "tb:milk", "invalid": false,
        ]
        let payload: TradeObject = [
            "items": [row], "next_cursor": NSNull(), "categories": [], "channel": "sample", "notice_key": "rank.notice",
        ]
        XCTAssertTrue(try feed.append(JSONSerialization.data(withJSONObject: payload)))
        page.binding = .constant(feed)
        page.buy(try XCTUnwrap(feed.rows.first))
        return Click(page: page, purchase: purchase, spm: ranked ? "HotRankList.list.buy" : "Favorites.list.buy")
    }

    private func visit(_ app: MeAppFixture, route: String, login: RouteDestination, help: Bool) {
        // 同一主线程回合进出，最终可见的还是同一个登录页。
        let overlay = help ? "Help" : "Agreement"
        if help {
            app.router.open(RouteRequest(route: overlay, from: .inApp))
        } else {
            app.login.pageConfig(restricted: false).onAgreement("privacy")
        }
        XCTAssertEqual(app.router.path.compactMap(\.route), [route, "Login", overlay])
        app.router.removeRoute(overlay)
        XCTAssertEqual(app.router.path.last?.id, login.id)
        XCTAssertEqual(app.login.purchaseLogin, !help)
    }

    private func check(_ route: String, visitHelp: Bool) async throws {
        let app = make(account: nil)
        await app.loadConfig()
        let search = mounted(app)
        let source = RouteDestination(
            route: route,
            params: route == LinkLanding.route ? ["link_id": .string("L1")] : [:]
        )
        app.router.path.append(source)
        let click = try buy(source, app: app, search: search)
        defer { withExtendedLifetime(click.page) {} }
        await waitUntil("游客购买未进入登录页") { app.router.path.last?.route == RoutePolicy.login }
        XCTAssertEqual(app.router.path.compactMap(\.route), [route, "Login"])
        let login = try XCTUnwrap(app.router.path.last)
        XCTAssertTrue(app.login.purchaseLogin)
        let initial = requests("POST", path)
        XCTAssertEqual(initial.count, 1)
        let first = try XCTUnwrap(initial.first)
        XCTAssertNil(first.header("Authorization"))
        XCTAssertEqual(first.json["spm"] as? String, click.spm)
        let key = try XCTUnwrap(first.header("Idempotency-Key"))
        script.fail("POST " + path, 50305)

        visit(app, route: route, login: login, help: visitHelp)
        let result = await app.login.service.login(
            phone: "13800138000", code: "123456", consentAtMillis: 100, invite: "", restricted: false
        )
        XCTAssertEqual(result.stateRaw, LoginOutcome.loggedIn)
        XCTAssertEqual(app.login.account, "member")
        XCTAssertEqual(app.router.path, [source])
        if !visitHelp {
            await waitUntil("查看协议后原点击没有继续") { self.requests("POST", self.path).count > 1 }
        }
        click.purchase.resumeAfterLogin()
        search.trade?.sceneChanged(active: false)
        search.trade?.sceneChanged(active: true)
        await quietWindow(0.2)
        let records = requests("POST", path)
        XCTAssertEqual(records.count, visitHelp ? 1 : 2)
        XCTAssertNil(backend.read())
        if !visitHelp {
            XCTAssertEqual(records.last?.header("Idempotency-Key"), key)
            XCTAssertNotNil(records.last?.header("Authorization"))
            XCTAssertEqual(records.last?.body, first.body)
        }
    }

    func testRankingHelpCancelsPurchase() async throws {
        try await check(DiscoveryFeed.ranking, visitHelp: true)
    }

    func testRankingAgreementKeepsPurchase() async throws {
        try await check(DiscoveryFeed.ranking, visitHelp: false)
    }

    func testFavoritesHelpCancelsPurchase() async throws {
        try await check(DiscoveryFeed.favorites, visitHelp: true)
    }

    func testFavoritesAgreementKeepsPurchase() async throws {
        try await check(DiscoveryFeed.favorites, visitHelp: false)
    }

    func testLandingHelpCancelsPurchase() async throws {
        try await check(LinkLanding.route, visitHelp: true)
    }

    func testLandingAgreementKeepsPurchase() async throws {
        try await check(LinkLanding.route, visitHelp: false)
    }
}
