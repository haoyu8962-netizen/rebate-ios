import Clipboard
@testable import Couli
import CouliNetwork
import Foundation
import Product
import ProductSearch
import Router
import Trade
import XCTest

/// 识别结果（parse 种子）与随后补取的商品卡。补取卡除五项详情字段外全部与种子不同，任何一项被带进页面都能看出来。
enum SeedSample {
    static let key = "tb:visual-milk"
    static let siblingKey = "tb:other-milk"
    static let ref = "ref-seed"
    static let siblingRef = "ref-sibling"
    static let link = "seed-link"
    static let siblingLink = "sibling-link"
    static let image = "https://img.example.test/product-v/milk.png"
    /// 只允许补这些字段。券到期时间与进店另有条件。
    static let details: Set<String> = [
        "images", "shop_logo", "shop_scores", "sales_text", "shop_entry", "coupon_end_at",
    ]

    static func seed(_ changes: TradeObject = [:]) throws -> TradeObject {
        var card = try ProductVisualCards.card("tb_coupon_range")
        card["rebate_basis"] = "normal"
        card["item_ref"] = ref
        card["link_id"] = link
        card["image"] = image
        return card.merging(changes) { $1 }
    }

    static func sibling() throws -> TradeObject {
        try seed([
            "product_key": siblingKey, "item_ref": siblingRef, "link_id": siblingLink, "title": "低脂牛奶",
            "price_fen": 7000, "final_price_fen": 6000, "est_net_price_fen": 5700,
            "rebate_min_fen": 300, "rebate_max_fen": 300,
        ])
    }

    static func extras() -> TradeObject {
        [
            "images": [["url": image], ["url": "https://img.example.test/product-v/milk-2.png"]],
            "shop_logo": "https://img.example.test/product-v/logo.png",
            "shop_scores": [["key": "desc", "value": "高"], ["key": "serv", "value": "中"]],
            "sales_text": "已拼 10 万+", "shop_entry": true, "coupon_end_at": "2027-03-01T00:00:00+08:00",
        ]
    }

    /// 同一商品、同一券额与券后价。getProduct 会另外登记 detail 链接，所以 link_id 等都与 parse 的不同。
    static func fresh(of seed: TradeObject, _ changes: TradeObject = [:]) -> TradeObject {
        let other: TradeObject = [
            "image": "https://img.example.test/product-v/other.png", "title": "补取到的标题",
            "link_id": "detail-link", "item_ref": "ref-detail", "est_net_price_fen": 1, "rebate_min_fen": 998,
            "rebate_max_fen": 999, "quoted_at": "2026-10-22T10:01:00+08:00", "stale": true, "age_sec": 900,
            "cta": ["text_key": "btn.buy"], "benefit_tags": ["补取标签"], "disclaimer_keys": ["price_basis.general"],
            "spec_text": "补取规格", "favorited": true, "client_card_rev": 99,
        ]
        return seed.merging(other) { $1 }.merging(extras()) { $1 }.merging(changes) { $1 }
    }

    /// 除允许补的字段外的全部内容。
    static func original(_ card: TradeObject) -> NSDictionary {
        NSDictionary(dictionary: card.filter { !details.contains($0.key) })
    }
}

/// 字段条件的一组输入：种子与补取卡各自的改动。
struct SeedCase {
    let name: String
    let seed: TradeObject
    let fresh: TradeObject

    init(_ name: String, seed: TradeObject = [:], fresh: TradeObject = [:]) {
        self.name = name
        self.seed = seed
        self.fresh = fresh
    }
}

/// 由识别结果打开的一页详情。
@MainActor
struct SeededDetail {
    let destination: RouteDestination
    let page: ProductPageConfig
    /// 这一页打开之前已发出的商品 GET 数。
    let earlier: Int

    var snapshot: ProductSnapshot {
        page.controller.snapshot
    }

    func card(file: StaticString = #filePath, line: UInt = #line) throws -> TradeObject {
        try XCTUnwrap(snapshot.product, "详情要有商品", file: file, line: line)
    }

    func purchase(file: StaticString = #filePath, line: UInt = #line) throws -> OpenPurchaseController {
        try XCTUnwrap(page.purchase, "详情要接上购买", file: file, line: line)
    }
}

/// 真实 AppNetwork + AppClipboard + Router + AppSearch + AppTrade，只替换网络应答。
@MainActor
final class SeedFlow {
    typealias Network = WalletStubProtocol
    private static let products = "/v1/products/"

    let app: OrdersAppFixture
    let trade: AppTrade
    let search: AppSearch
    let clipboard: AppClipboard

    var router: Router {
        app.routing.router
    }

    init(suite: String, defaults: UserDefaults) {
        let fixture = OrdersAppFixture.make(
            suiteName: suite, defaults: defaults, configuration: WalletStubProtocol.configuration()
        )
        app = fixture
        let runner = fixture.runner
        trade = AppTrade(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            login: fixture.login, credentialsReadable: { runner.credentialsReadable }, track: { _, _ in }
        )
        search = AppSearch(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            trade: trade, restorationDefaults: defaults, credentialsReadable: { runner.credentialsReadable }
        )
        let client = fixture.network.client
        clipboard = AppClipboard(
            system: FakeSystemClipboard(), store: MemoryClipboardHashStore(), api: client,
            router: fixture.routing.router,
            deps: AppClipboard.Deps(
                privacy: { fixture.privacy.routerPrivacy }, privacyPrompting: { fixture.routing.showsPrivacyDialog },
                forceUpdate: { fixture.routing.mustShowForceUpdate }, configJson: { fixture.config.snapshotJson },
                guest: { !fixture.login.loggedIn }, sessionGeneration: { client.sessionGeneration },
                networkEpoch: { client.invalidationTicket }
            )
        )
        search.clipboard = clipboard
        clipboard.sceneActive()
    }

    // MARK: - 识别并打开

    /// 粘贴 → parse → 详情。多张时点第 `pick` 张。商品 GET 与 open 一律等用例放行。
    func open(_ cards: [TradeObject], pick: Int = 0) async throws -> SeededDetail {
        XCTAssertTrue(router.path.isEmpty, "前提：从首页识别")
        let earlier = productGets.count
        install(cards)
        clipboard.pasted(entry: ManualPasteAction.entryHome, text: "https://e.tb.cn/h.Demo01")
        await clipboard.waitForParse()
        if cards.count > 1 {
            let result = try XCTUnwrap(clipboard.result, "多张要先列出")
            var listed: [TradeObject] = []
            if case let .cardList(rows, _) = result.kind {
                listed = rows.compactMap(\.card)
            }
            XCTAssertEqual(listed.count, cards.count, "多张都要列出")
            XCTAssertEqual(productGets.count, earlier, "还没选中，不取商品")
            try clipboard.openCard(result.id, card: XCTUnwrap(listed.dropFirst(pick).first))
        }
        let destination = try XCTUnwrap(router.path.last, "识别结果要打开详情")
        XCTAssertEqual(destination.route, "ProductDetail")
        let page = search.productPage(destination)
        // 与页面出现时一致。种子页的 start 不能再触发一次加载。
        page.controller.start()
        return SeededDetail(destination: destination, page: page, earlier: earlier)
    }

    func open(_ card: TradeObject) async throws -> SeededDetail {
        try await open([card])
    }

    func install(_ cards: [TradeObject]) {
        let rows: [TradeObject] = cards.map {
            ["hit": ["platform": "taobao", "kind": "url", "raw": "https://e.tb.cn/h.Demo01"], "card": $0]
        }
        let parsed = envelope(["results": rows])
        let empty = envelope([:])
        let prefix = Self.products
        Network.install { request in
            if request.path == "/v1/inputs/parse" {
                return parsed
            }
            let product = request.method == "GET" && request.path.hasPrefix(prefix)
            return product || request.path.hasSuffix("/open") ? .hold : empty
        }
    }

    func envelope(_ object: Any) -> Network.Reply {
        .envelope(code: 0, data: MeSamples.json(object), headers: [:])
    }

    // MARK: - 请求

    var productGets: [Network.Recorded] {
        Network.requests.filter { $0.method == "GET" && $0.path.hasPrefix(Self.products) }
    }

    var opens: [Network.Recorded] {
        Network.requests.filter { $0.path.hasSuffix("/open") }
    }

    /// 这一页发出的商品 GET 数。
    func gets(_ detail: SeededDetail) -> Int {
        productGets.count - detail.earlier
    }

    /// 等这一页的第 `number` 次商品 GET 发出并挂住。
    func heldGet(
        _ detail: SeededDetail, _ number: Int = 1, file: StaticString = #filePath, line: UInt = #line
    ) async throws -> Network.Recorded {
        let index = detail.earlier + number - 1
        await authResetWait { self.productGets.dropFirst(index).first.map { Network.heldIds.contains($0.id) } ?? false }
        let request = try XCTUnwrap(
            productGets.dropFirst(index).first, "缺少第 \(number) 次商品 GET", file: file, line: line
        )
        XCTAssertTrue(Network.heldIds.contains(request.id), "商品 GET 应仍在途", file: file, line: line)
        return request
    }

    func heldOpen(_ number: Int = 1, file: StaticString = #filePath, line: UInt = #line) async throws -> Int {
        await authResetWait { self.opens.dropFirst(number - 1).first.map { Network.heldIds.contains($0.id) } ?? false }
        let request = try XCTUnwrap(opens.dropFirst(number - 1).first, "缺少第 \(number) 次 open", file: file, line: line)
        XCTAssertTrue(Network.heldIds.contains(request.id), "open 应仍在途", file: file, line: line)
        return request.id
    }

    func answer(_ request: Network.Recorded, _ card: TradeObject) {
        Network.release(request.id, with: envelope(card))
    }

    /// 放行补取并等销量文字出现，证明这次响应确实已经处理。
    func enrich(
        _ detail: SeededDetail, with fresh: TradeObject, _ name: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let request = try await heldGet(detail, file: file, line: line)
        answer(request, fresh)
        await authResetWait { detail.snapshot.product?["sales_text"] is String }
        XCTAssertEqual(
            detail.snapshot.product?["sales_text"] as? String, fresh["sales_text"] as? String,
            "\(name)：补取要生效", file: file, line: line
        )
    }

    // MARK: - 购买

    func buy(_ detail: SeededDetail, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertTrue(detail.page.controller.buyIntent(), "应可购买", file: file, line: line)
        try detail.page.onBuyIntent(detail.card(file: file, line: line))
        XCTAssertEqual(try detail.purchase().state.phase, .loading, file: file, line: line)
    }

    /// 取消只挡外跳，返回的复核结果仍要写进页面。
    func buyThenCancel(_ detail: SeededDetail) async throws -> Int {
        try buy(detail)
        let id = try await heldOpen()
        let purchase = try detail.purchase()
        purchase.cancelLoading(purchase.state.loadingTicket)
        XCTAssertEqual(purchase.state.phase, .idle, "前提：用户已取消")
        return id
    }

    /// 与种子同价同返利的复核结果，差异由 `changes` 给出。
    func recheck(_ card: TradeObject, _ changes: TradeObject) -> Network.Reply {
        let same: TradeObject = [
            "attempt_id": "attempt-1", "availability": "ok", "price_changed": false, "requote_failed": false,
            "old_final_price_fen": card["final_price_fen"] ?? NSNull(),
            "new_final_price_fen": card["final_price_fen"] ?? NSNull(),
            "new_rebate_min_fen": card["rebate_min_fen"] ?? NSNull(),
            "new_rebate_max_fen": card["rebate_max_fen"] ?? NSNull(),
            "new_link_id": NSNull(), "quoted_at": "2026-10-22T10:05:00+08:00",
            "jump": ["primary": ["type": "h5", "value": "https://example.invalid/item"], "fallbacks": [TradeObject]()],
        ]
        return envelope(same.merging(changes) { $1 })
    }

    // MARK: - 会话

    func signIn(as account: String) throws {
        let previous = app.network.ownershipNow()
        app.network.client.signOut()
        try app.tokens.save(access: "at-next", refresh: "rt-next", scope: "full", account: account)
        app.login.host.sessionSynced()
        XCTAssertEqual(app.network.ownershipNow().account, account)
        XCTAssertNotEqual(app.network.ownershipNow(), previous, "前提：会话已换")
    }
}

@MainActor
class ProductSeedEnrichmentCase: XCTestCase {
    func makeFlow() throws -> SeedFlow {
        let suite = "ProductSeedEnrichment." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        WalletStubProtocol.reset()
        let flow = SeedFlow(suite: suite, defaults: defaults)
        addTeardownBlock { @MainActor in
            flow.router.path.removeAll()
            flow.trade.pending.clear()
            for id in WalletStubProtocol.heldIds {
                WalletStubProtocol.release(id, with: .disconnect)
            }
            await authResetDrain()
            WalletStubProtocol.reset()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default
                .removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        }
        return flow
    }

    func assertSame(
        _ actual: TradeObject, _ expected: TradeObject, _ why: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for key in Set(actual.keys).union(expected.keys).sorted()
            where actual[key] as? NSObject != expected[key] as? NSObject {
            XCTFail(
                "\(why)：\(key) 应为 \(String(describing: expected[key]))，实为 \(String(describing: actual[key]))",
                file: file, line: line
            )
        }
    }

    /// 除允许补的字段外与之前完全一致，也没有多出别的字段。
    func assertOriginalKept(
        _ detail: SeededDetail, _ before: TradeObject, _ why: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let kept = try SeedSample.original(detail.card(file: file, line: line)) as? TradeObject ?? [:]
        assertSame(kept, SeedSample.original(before) as? TradeObject ?? [:], why, file: file, line: line)
    }

    /// 页面仍是种子的正常态，可购买，没有错误、提示或限流置灰。
    func assertNormal(
        _ detail: SeededDetail, _ why: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(detail.snapshot.phase, .content, why, file: file, line: line)
        XCTAssertNil(detail.snapshot.notice, why, file: file, line: line)
        XCTAssertNil(detail.snapshot.error, why, file: file, line: line)
        XCTAssertFalse(detail.snapshot.retryBlocked, why, file: file, line: line)
        XCTAssertTrue(detail.page.controller.canBuy, "\(why)：可购买", file: file, line: line)
    }

    /// 没有自动的购买复核、外跳、授权或页面跳转。
    func assertNoPurchaseWork(
        _ flow: SeedFlow, _ detail: SeededDetail, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let extra = WalletStubProtocol.requests.map(\.path).filter {
            $0.hasSuffix("/open") || $0.contains("auth-url") || $0.contains("bindings") || $0.contains("link_jump")
        }
        XCTAssertEqual(extra, [], "补取不带出购买或授权请求", file: file, line: line)
        let purchase = try detail.purchase(file: file, line: line)
        XCTAssertNil(purchase.current, "不建购买尝试", file: file, line: line)
        XCTAssertEqual(purchase.state.phase, .idle, file: file, line: line)
        XCTAssertNil(purchase.state.dialog, file: file, line: line)
        XCTAssertNil(flow.trade.pending.peek(), "不登记待办", file: file, line: line)
        XCTAssertEqual(flow.router.path.map(\.id), [detail.destination.id], "不跳页", file: file, line: line)
    }

    /// 严格的 JSON true。数字 1 与字符串都不算。
    func isTrue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue
    }
}
