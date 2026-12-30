import Config
@testable import Couli
import Foundation
import OrderCore
import Router
import SwiftUI
import WalletCore
import XCTest

/// 页面一直开着时帮助文章被撤下或替换（04 §10.1：只认当前生效配置）；拉取失败不是撤下，继续用上一份。
/// 重新进页、三处入口的读取与目标校验见 HelpLinkScopeTests。
@MainActor
private enum VisibleHelpRig {
    static func link(_ article: String) -> [String: Any] {
        ["route": "Help", "params": ["article_id": article]]
    }

    /// 假服务改回这份 `help_links`（nil = 整块不带），等真实 AppConfig 确认这份 200。
    static func deliver(_ links: [String: Any]?, to config: AppConfig, script: WalletScript) async throws {
        let parsed = try JSONSerialization.jsonObject(with: Data(MeSamples.config.utf8))
        var object = try XCTUnwrap(parsed as? [String: Any])
        object["help_links"] = links
        script.ok("GET /v1/config", MeSamples.json(object))
        let issued = config.store.issuedFetchId
        config.startIfSettled(.settled)
        if config.store.issuedFetchId == issued {
            config.requestFresh()
        }
        await waitUntil("新的 200 没有生效") { config.store.appliedFetchId > issued }
    }

    /// 重新拉取一次并断连。
    static func failFetch(_ config: AppConfig, script: WalletScript) async {
        let applied = config.store.appliedFetchId
        let sent = WalletStubProtocol.requests("GET", "/v1/config").count
        script.on("GET /v1/config", .disconnect)
        config.requestFresh()
        await waitUntil("没有重新拉取") { WalletStubProtocol.requests("GET", "/v1/config").count > sent }
        await settle()
        XCTAssertEqual(config.store.appliedFetchId, applied, "前提：这次拉取失败")
    }

    /// 页面实例没变；`article` 为 nil 时没有导航，否则其上恰好是这一篇。
    static func assertPath(_ router: Router, page: RouteDestination, article: String?, _ when: String,
                           file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(router.path.first, page, "\(when)：原页面不变", file: file, line: line)
        let opened = router.path.dropFirst()
        XCTAssertEqual(opened.map(\.route), article == nil ? [] : ["Help"], when, file: file, line: line)
        guard let article else { return }
        XCTAssertEqual(opened.last?.params, ["article_id": .string(article)], when, file: file, line: line)
    }
}

/// 提现页：配置变化前渲染出的【提现规则】回调，变化后才点到。
@MainActor
final class WithdrawVisibleHelpLinkTests: WalletFlowTestCase {
    private func check(article: String?, _ when: String,
                       change: @MainActor (AppConfig) async throws -> Void) async throws {
        let fixture = make()
        let config = fixture.wallet.config
        addTeardownBlock { @MainActor in try? config.cleaner.cleanForEnvironmentSwitch() }
        try await VisibleHelpRig.deliver(
            [HelpLink.withdrawRules: VisibleHelpRig.link("article-old")], to: config, script: script
        )
        let controller = try await withdraw(fixture)
        await typeAmount(controller, "10")
        let page = try XCTUnwrap(fixture.router.path.last)
        XCTAssertEqual(controller.state.helpTarget?.params, ["article_id": "article-old"], "前提：规则入口已显示")
        let rendered = actions(controller)

        try await change(config)
        rendered.rules()

        VisibleHelpRig.assertPath(fixture.router, page: page, article: article, when)
        XCTAssertTrue(posts.isEmpty, "看规则不能提交提现")
    }

    func testRemovedArticleDoesNotOpenFromTheVisiblePage() async throws {
        try await check(article: nil, "文章已撤下") {
            try await VisibleHelpRig.deliver(nil, to: $0, script: script)
        }
    }

    func testReplacedArticleOpensTheCurrentOneFromTheVisiblePage() async throws {
        try await check(article: "article-new", "文章已替换") {
            try await VisibleHelpRig.deliver(
                [HelpLink.withdrawRules: VisibleHelpRig.link("article-new")], to: $0, script: script
            )
        }
    }

    func testFailedFetchKeepsTheArticleOnTheVisiblePage() async throws {
        try await check(article: "article-old", "拉取失败") {
            await VisibleHelpRig.failFetch($0, script: script)
        }
    }
}

/// 订单详情（BR-TEXT-03「比价说明入口」）：「查看说明」先弹系统半屏摘要，【查看完整说明】才打开当时生效的文章。
/// 目标可能在渲染时就进入按钮，所以都点真实页面上的按钮，不只读 `page.helpLinks`。
@MainActor
final class OrderVisibleHelpLinkTests: MeTestCase {
    @MainActor
    private struct Shown {
        let fixture: OrdersAppFixture
        let page: RouteDestination
        let canvas: A11yCanvas

        var router: Router {
            fixture.routing.router
        }

        var entries: [A11yNode] {
            A11yTree.elements(canvas.root).filter { $0.id == "orderDetail.viewHelp" }
        }

        var presented: UIViewController? {
            canvas.window.rootViewController?.presentedViewController
        }

        /// 摘要里的按钮：约定标识或文案，二者有一个即可。
        func button(_ id: String, _ label: String) -> A11yNode? {
            guard let view = presented?.view else { return nil }
            return A11yTree.elements(view).first { $0.id == id || ($0.isButton && $0.label == label) }
        }

        /// 「比价订单」标识、差额行或无返利句。
        var saysCompareOrder: Bool {
            A11yTree.nodes(canvas.root).contains { $0.label.contains("比价订单") }
        }

        var article: A11yNode? {
            button("orderDetail.compare.article", "查看完整说明")
        }
    }

    /// 配置在什么时候变：摘要打开之前，或摘要正开着。
    private enum Moment: String {
        case beforeSummary = "摘要打开前", whileSummaryIsOpen = "摘要开着时"
    }

    private struct Sample {
        let name: String
        let detail: String
        let fields: [String: Any]
    }

    /// 三处入口各自单独成立：① 差额行原因，② 只有「比价订单」标识，③ 比价无返利。
    private static let flagOnly = Sample(name: "② 仅标识", detail: "detail_price_compare_risk",
                                         fields: ["is_price_compare": true])
    private static let compareOrders = [
        Sample(name: "① 差额行", detail: "detail_settled", fields: ["is_price_compare": false]),
        flagOnly,
        Sample(name: "③ 无返利", detail: "detail_price_compare_no_rebate", fields: ["reason": NSNull()]),
    ]
    /// 原用例的订单：比价且无返利。
    private static let noRebate = Sample(name: "比价无返利", detail: "detail_price_compare_no_rebate", fields: [:])
    private static let configured = [PriceCompareEntry.helpLinkKey: VisibleHelpRig.link("article-old")]

    private var canvas: A11yCanvas?

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        addTeardownBlock { @MainActor [weak self] in
            self?.canvas?.close()
            self?.canvas = nil
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: - 操作

    private func open(_ sample: Sample, links: [String: Any]) async throws -> Shown {
        canvas?.close()
        let fixture = OrdersAppFixture.make(
            suiteName: suiteName, defaults: defaults, configuration: WalletStubProtocol.configuration()
        )
        let config = fixture.config
        addTeardownBlock { @MainActor in try? config.cleaner.cleanForEnvironmentSwitch() }
        try await VisibleHelpRig.deliver(links, to: config, script: script)
        // 不带商品图，免得去取样例主机的图片。
        let source = try OrderVisualData.change(OrderVisualData.detail(sample.detail), ["image_url": NSNull()])
        let detail = OrderVisualData.change(source, sample.fields)
        let id = try XCTUnwrap(detail["order_id"] as? String)
        script.ok("GET /v1/orders/\(id)", MeSamples.json(detail))
        let router = fixture.routing.router
        router.open(RouteRequest(route: "OrderDetail", values: ["order_id": .string(id)], from: .inApp))
        let page = try XCTUnwrap(router.path.last)
        let mounted = A11yCanvas(AnyView(OrderDetailRouteView(destination: page).environmentObject(fixture.orders)))
        canvas = mounted
        let ready = await mounted.wait { nodes in nodes.contains { $0.id == "orderDetail.status" } }
        XCTAssertTrue(ready, "前提：\(sample.name) 的详情已显示\n\(A11yTree.dump(A11yTree.nodes(mounted.root)))")
        return Shown(fixture: fixture, page: page, canvas: mounted)
    }

    /// 点「查看说明」，等系统半屏停稳；此时不能已经进了文章。
    private func openSummary(_ shown: Shown) async throws {
        let entry = try XCTUnwrap(shown.entries.first, "没有「查看说明」")
        XCTAssertTrue(A11yTree.activate(entry), "「查看说明」没有接住点按")
        _ = await shown.canvas.wait(3) { _ in shown.presented?.isBeingPresented == false }
        VisibleHelpRig.assertPath(shown.router, page: shown.page, article: nil, "点「查看说明」只出摘要")
        let sheet = try XCTUnwrap(shown.presented, "点「查看说明」没有弹出摘要")
        XCTAssertTrue(sheet.presentationController is UISheetPresentationController, "摘要是系统 .sheet")
        let top = sheet.view.convert(sheet.view.bounds, to: nil).minY / shown.canvas.window.bounds.height
        XCTAssertTrue((0.3...0.7).contains(top), "摘要是中等高度，上沿在窗口的 \(top)")
        let text = A11yTree.nodes(sheet.view).map(\.label).joined(separator: "\n")
        for line in [
            "什么是比价订单",
            "当平台判定这笔订单属于比价订单时，返利会按平台规则降低或不予返利，是否构成比价以平台判定为准。",
        ] {
            XCTAssertTrue(text.contains(line), "摘要缺「\(line)」\n\(text)")
        }
    }

    private func assertSummaryCloses(_ shown: Shown, _ when: String) async {
        let closed = await shown.canvas.wait(3) { _ in shown.presented == nil }
        XCTAssertTrue(closed, "\(when)：摘要没有收起")
    }

    /// `article` 为 nil 时文章已撤下：入口、摘要、按钮可以还在，但点到底也不能导航。
    private func check(_ moment: Moment, article: String?, _ what: String, sample: Sample? = nil,
                       change: @MainActor (AppConfig) async throws -> Void) async throws {
        let when = "\(moment.rawValue)\(what)"
        let shown = try await open(sample ?? Self.noRebate, links: Self.configured)
        if moment == .whileSummaryIsOpen {
            try await openSummary(shown)
        }
        try await change(shown.fixture.config)
        await shown.canvas.pump()
        if moment == .beforeSummary {
            if article != nil {
                try await openSummary(shown)
            } else if let entry = shown.entries.first {
                A11yTree.activate(entry)
                await shown.canvas.pump(1)
            }
        }

        if let button = shown.article {
            let tapped = A11yTree.activate(button)
            XCTAssertTrue(tapped || article == nil, "\(when)：【查看完整说明】没有接住点按")
        } else {
            XCTAssertNil(article, "\(when)：仍有文章，【查看完整说明】不能消失")
        }
        if article != nil {
            _ = await shown.canvas.wait(3) { _ in shown.router.path.count > 1 }
            await assertSummaryCloses(shown, when)
        }
        await shown.canvas.pump(1)
        VisibleHelpRig.assertPath(shown.router, page: shown.page, article: article, when)
        XCTAssertTrue(requests("POST", "/v1/withdrawals").isEmpty, "看说明不能提交提现")
    }

    // MARK: - 撤下、替换、拉取失败

    private func checkRemoved(_ moment: Moment) async throws {
        try await check(moment, article: nil, "文章已撤下") {
            try await VisibleHelpRig.deliver(nil, to: $0, script: script)
        }
    }

    private func checkReplaced(_ moment: Moment) async throws {
        try await check(moment, article: "article-new", "文章已替换") {
            try await VisibleHelpRig.deliver(
                [PriceCompareEntry.helpLinkKey: VisibleHelpRig.link("article-new")], to: $0, script: script
            )
        }
    }

    private func checkFailedFetch(_ moment: Moment) async throws {
        try await check(moment, article: "article-old", "拉取失败") {
            await VisibleHelpRig.failFetch($0, script: script)
        }
    }

    func testRemovedArticleDoesNotOpenFromTheVisiblePage() async throws {
        try await checkRemoved(.beforeSummary)
    }

    func testReplacedArticleOpensTheCurrentOneFromTheVisiblePage() async throws {
        try await checkReplaced(.beforeSummary)
    }

    func testFailedFetchKeepsTheArticleOnTheVisiblePage() async throws {
        try await checkFailedFetch(.beforeSummary)
    }

    func testRemovedArticleDoesNotOpenFromTheOpenSummary() async throws {
        try await checkRemoved(.whileSummaryIsOpen)
    }

    func testReplacedArticleOpensTheCurrentOneFromTheOpenSummary() async throws {
        try await checkReplaced(.whileSummaryIsOpen)
    }

    func testFailedFetchKeepsTheArticleInTheOpenSummary() async throws {
        try await checkFailedFetch(.whileSummaryIsOpen)
    }

    // MARK: - 取消

    func testCoveringTheOrderDismissesSummaryWithoutOpeningTheArticle() async throws {
        let shown = try await open(Self.flagOnly, links: Self.configured)
        try await openSummary(shown)
        shown.router.open(RouteRequest(route: "Help", from: .inApp))
        let cover = try XCTUnwrap(shown.router.path.last)
        XCTAssertEqual(cover.route, "Help")
        XCTAssertTrue(cover.params.isEmpty)
        await assertSummaryCloses(shown, "外部导航已经覆盖这笔订单")
        XCTAssertEqual(shown.router.path.map(\.id), [shown.page.id, cover.id])
        shown.router.close(cover)
        await shown.canvas.pump(0.6)
        XCTAssertNil(shown.presented, "回来后不会自行重开")
        VisibleHelpRig.assertPath(shown.router, page: shown.page, article: nil, "不会补发文章跳转")
    }

    func testClosingTheSummaryStaysOnTheOrder() async throws {
        let shown = try await open(Self.noRebate, links: Self.configured)
        try await openSummary(shown)
        let close = try XCTUnwrap(shown.button("orderDetail.compare.close", "关闭"), "摘要没有关闭按钮")
        XCTAssertTrue(A11yTree.activate(close), "关闭没有接住点按")
        await assertSummaryCloses(shown, "取消")
        await shown.canvas.pump(1)
        VisibleHelpRig.assertPath(shown.router, page: shown.page, article: nil, "取消不导航")
        XCTAssertEqual(shown.entries.count, 1, "取消后还能再点「查看说明」")
    }

    // MARK: - 入口显隐

    func testEveryCompareOrderShowsExactlyOneEntry() async throws {
        for sample in Self.compareOrders {
            let shown = try await open(sample, links: Self.configured)
            XCTAssertEqual(shown.entries.count, 1, sample.name)
            XCTAssertTrue(shown.saysCompareOrder, "\(sample.name)：标明是比价订单")
        }
    }

    func testEntryIsHiddenWithoutAConfiguredArticle() async throws {
        for sample in Self.compareOrders {
            let shown = try await open(sample, links: [:])
            XCTAssertEqual(shown.entries.count, 0, "\(sample.name)：没有配置文章")
            XCTAssertTrue(shown.saysCompareOrder, "\(sample.name)：没有文章时标识照常")
        }
    }

    func testEntryIsHiddenForOtherOrders() async throws {
        for flag in [false, NSNull()] as [Any] {
            let sample = Sample(name: "非比价（\(flag)）", detail: "detail_price_compare_risk",
                                fields: ["is_price_compare": flag])
            let shown = try await open(sample, links: Self.configured)
            XCTAssertEqual(shown.entries.count, 0, sample.name)
        }
    }

    /// ② 没有差额行也没有无返利句：入口挂在「比价订单」标识旁，走同一套摘要。
    func testFlagOnlyOrderOpensTheArticleThroughTheSummary() async throws {
        try await check(.whileSummaryIsOpen, article: "article-old", "配置没变", sample: Self.flagOnly) { _ in }
    }
}
