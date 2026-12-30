import Clipboard
@testable import Couli
import Foundation
import MeCore
import Router
@testable import Search
import SwiftUI
import XCTest

/// 点按排队之后页面被覆盖、身份或授权变化，旧动作不得再导航或写草稿。
@MainActor
final class SearchEntryStaleActionTests: SearchEntryTestCase {
    /// 对照：什么都没变时，同一个动作有效。没有这条，下面的「不生效」说明不了问题。
    func testCapturedActionWorksOnceAndCannotOverwriteLaterEdits() async throws {
        let scene = try await openScene()
        let old = try scene.capture()
        old.example.open()
        XCTAssertEqual(scene.router.tabRoot.route, AppSearchRoutes.agentChat)
        let chat = scene.chat(entry: scene.router.tabRoot)
        XCTAssertEqual(chat.draft, SearchDraftTexts.agentSearchExamples.first)
        for edited in ["改成自己的话", ""] {
            chat.draft = edited
            let root = scene.router.tabRoot.id
            old.example.open()
            XCTAssertEqual(chat.draft, edited, "搜索页已离开，重复触发不能再写草稿")
            XCTAssertEqual(scene.router.tabRoot.id, root)
        }
        XCTAssertEqual(agentRequests, [])
    }

    func testCapturedRankWorksWhileThePageIsVisible() async throws {
        let scene = try await openScene()
        try scene.capture().ranking.open("jd")
        XCTAssertEqual(scene.router.path.last?.route, DiscoveryFeed.ranking)
    }

    func testCoveredByAnotherPage() async throws {
        let scene = try await openScene()
        let old = try scene.capture()
        scene.router.open(RouteRequest(
            route: AppSearchRoutes.productDetail,
            values: ["platform": .string("taobao"), "product_key": .string("tb:milk")], from: .inApp
        ))
        XCTAssertEqual(scene.router.path.count, 2, "前提：详情盖在搜索上")
        scene.assertInert(old, "被详情覆盖")
    }

    func testPagePopped() async throws {
        let scene = try await openScene()
        let old = try scene.capture()
        scene.router.path = []
        scene.assertInert(old, "搜索页已出栈")
    }

    func testCoveredByTheLookupSheet() async throws {
        let scene = try await openScene()
        let old = try scene.capture()
        let clipboard = AppClipboard(
            system: FakeSystemClipboard(), store: MemoryClipboardHashStore(), api: PasteGuardAPI(),
            router: scene.router,
            deps: AppClipboard.Deps(
                privacy: { .consented }, privacyPrompting: { false }, forceUpdate: { false },
                configJson: { "{}" }, guest: { false }, sessionGeneration: { 1 }, networkEpoch: { 1 }
            )
        )
        clipboard.sceneActive()
        scene.app.me.clipboard = clipboard
        clipboard.beginLookup()
        XCTAssertNotNil(clipboard.lookup, "前提：查返利半屏已打开")
        // AppMe 只弱引用剪贴板，检查期间要留住它。
        withExtendedLifetime(clipboard) { scene.assertInert(old, "被查返利半屏覆盖") }
    }

    func testAppInBackground() async throws {
        let scene = try await openScene()
        let old = try scene.capture()
        scene.app.me.sceneActive = false
        scene.assertInert(old, "App 不在前台")
    }

    func testConsentWithdrawn() async throws {
        let scene = try await openScene()
        let old = try scene.capture()
        scene.app.routing.privacy.withdraw()
        scene.assertInert(old, "刚撤回同意")
        await waitUntil("没有进基本模式") { scene.app.me.currentIdentity.level == MeLevel.basic }
        scene.assertInert(old, "撤回同意并进入基本模式")
        await scene.canvas.pump()
        XCTAssertTrue(scene.examples.isEmpty)
        XCTAssertNil(scene.rank)
        XCTAssertEqual(agentRequests, [])
    }

    /// 身份同步是异步的：换号的当下与同步之后都不能执行上一个账号的动作，新账号入口恢复后也不能。
    func testAccountSwitched() async throws {
        let scene = try await openScene()
        let old = try scene.capture()
        try scene.app.switchAccount(to: "user-b")
        scene.assertInert(old, "刚换账号")
        await waitUntil("身份没有切换") { scene.app.me.currentIdentity.account == "user-b" }
        await waitUntil("新账号的 AI 没有确认") { scene.app.config.agentAccess.available }
        scene.assertInert(old, "新账号入口已恢复")
        XCTAssertEqual(agentRequests, [])
    }

    func testEntriesClosedByConfig() async throws {
        let scene = try await openScene()
        let old = try scene.capture()
        await apply(try Self.config(rank: [], agent: false), to: scene)
        XCTAssertEqual(scene.router.path.map(\.id), [scene.destination.id], "前提：仍停在搜索页")
        scene.assertInert(old, "配置已关闭入口")
    }
}

/// 只看搜索页自己的把关：交给它的动作用记录器代替。夹具的接口一收到请求就判失败，所以同时证明空词不发请求。
@MainActor
final class SearchEntryPageStateTests: XCTestCase {
    private final class Calls {
        var ranks: [String] = []
        var examples = 0
        var visible = true
    }

    private let calls = Calls()

    private func mount(_ page: SearchPageConfig) async throws -> A11yCanvas {
        try A11yTree.enable(self)
        let calls = calls
        let entries = SearchEntryActions(
            platformsTitle: "平台", ranking: .init("榜单") { calls.ranks.append($0) }, examplesTitle: "示例",
            examples: [.init("例一") { calls.examples += 1 }], isVisible: { calls.visible }
        )
        let canvas = A11yCanvas(AnyView(SearchView(config: page, entries: entries)), height: 1200)
        addTeardownBlock { @MainActor in canvas.close() }
        await canvas.pump()
        return canvas
    }

    /// 换平台、榜单、示例三个按钮。
    private func startButtons(_ canvas: A11yCanvas, file: StaticString = #filePath,
                              line: UInt = #line) throws -> [A11yNode] {
        let nodes = A11yTree.elements(canvas.root)
        let buttons = [
            nodes.first { $0.id == "search.platform.jd" }, nodes.first { $0.isButton && $0.label == "榜单" },
            nodes.first { $0.isButton && $0.label == "例一" },
        ].compactMap(\.self)
        XCTAssertEqual(buttons.count, 3, A11yTree.dump(nodes), file: file, line: line)
        return buttons
    }

    private func assertUntouched(_ page: SearchPageConfig, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(calls.ranks, [], file: file, line: line)
        XCTAssertEqual(calls.examples, 0, file: file, line: line)
        XCTAssertEqual(page.controller.snapshot.platform, "taobao", file: file, line: line)
    }

    func testRankUsesTheCurrentPlatformAndNothingSearches() async throws {
        let page = SearchInputPresentationTests.page()
        let canvas = try await mount(page)
        for index in 0..<3 {
            // 每步重新取按钮：换平台后旧按钮应当作废。
            let button = try startButtons(canvas)[index]
            XCTAssertTrue(A11yTree.activate(button))
            await canvas.pump()
        }
        XCTAssertEqual(calls.ranks, ["jd"], "先换到京东，再进榜单")
        XCTAssertEqual(calls.examples, 1)
        XCTAssertEqual(page.controller.snapshot.phase, .idle)
        XCTAssertFalse(page.submitInput(), "空词不能提交")
        XCTAssertTrue(page.history.keywords.isEmpty)
    }

    func testOldStartButtonsDoNothingOnceTypingBegins() async throws {
        let page = SearchInputPresentationTests.page()
        let canvas = try await mount(page)
        let old = try startButtons(canvas)
        page.input = "牛奶"
        old.forEach { A11yTree.activate($0) }
        assertUntouched(page)
        XCTAssertEqual(page.input, "牛奶")
        await canvas.pump()
        XCTAssertFalse(A11yTree.elements(canvas.root).contains { $0.id.hasPrefix("search.platform.") })
    }

    func testStartButtonsDoNothingWhenCoveredOrDeparted() async throws {
        for leave in [false, true] {
            let page = SearchInputPresentationTests.page()
            let canvas = try await mount(page)
            let old = try startButtons(canvas)
            if leave {
                page.leave()
            }
            calls.visible = leave
            old.forEach { A11yTree.activate($0) }
            assertUntouched(page)
            canvas.close()
        }
    }

    func testNoStartOptionsWithoutASearchablePlatform() async throws {
        let canvas = try await mount(SearchInputPresentationTests.page(available: false))
        let nodes = A11yTree.elements(canvas.root)
        XCTAssertTrue(nodes.contains { $0.id == "search.back" }, "前提：页面已显示")
        XCTAssertFalse(nodes.contains { $0.id.hasPrefix("search.platform.") || $0.label == "榜单" || $0.label == "例一" })
    }
}
