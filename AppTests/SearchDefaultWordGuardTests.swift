@testable import Couli
import Foundation
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// F-PROD-16 搜索框默认词：只替换搜索默认页空输入框的占位，不成为输入、搜索、历史或跳转。
/// 读真实 UITextField 的占位，不读新字段，实现前也能编译。
@MainActor
final class SearchDefaultWordGuardTests: SearchEntryTestCase {
    private static let hotWordsKey = "GET /v1/search/hot-words"
    private static let word = "防晒衣女夏季薄款"
    private static let nothing = #"{"hot_words":[],"keyword_routes":[]}"#

    private static func reply(
        _ word: String?, hot: [String] = [], routes: [[String: Any]] = []
    ) -> WalletStubProtocol.Reply {
        let data: [String: Any] = [
            "hot_words": hot.map { ["text": $0] }, "keyword_routes": routes, "default_word": word ?? NSNull(),
        ]
        return .envelope(code: 0, data: MeSamples.json(data), headers: [:])
    }

    private func field(_ canvas: A11yCanvas) -> UITextField? {
        func find(_ view: UIView) -> UITextField? {
            (view as? UITextField) ?? view.subviews.lazy.compactMap(find).first
        }
        return find(canvas.window)
    }

    private func hint(_ canvas: A11yCanvas) -> String? {
        field(canvas).flatMap { $0.placeholder ?? $0.attributedPlaceholder?.string }
    }

    private func standard(_ scene: SearchEntryScene) -> String {
        scene.search.texts.text(SearchKeys.placeholder)
    }

    /// 打开搜索默认页，并等默认词真的显示出来。后面的「不再显示」都以此为前提。
    private func openShowingWord(file: StaticString = #filePath, line: UInt = #line) async throws -> SearchEntryScene {
        let scene = try await openScene()
        await scene.wait("空输入框没有显示默认词，现在是「\(hint(scene.canvas) ?? "无")」", file: file, line: line) {
            self.hint(scene.canvas) == Self.word
        }
        return scene
    }

    private func assertStays(
        _ expected: String, _ canvas: A11yCanvas, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) async {
        await canvas.pump(0.6)
        XCTAssertEqual(hint(canvas), expected, message, file: file, line: line)
    }

    // MARK: - 显示

    func testWordShowsWithoutAnyHotWord() async throws {
        script.on(Self.hotWordsKey, Self.reply(Self.word))
        let scene = try await openShowingWord()
        XCTAssertEqual(field(scene.canvas)?.text ?? "", "", "默认词只是占位，不能填进输入框")
        XCTAssertFalse(scene.nodes.contains { $0.id.hasPrefix("search.hotWord.") }, "默认词不是热词")
        XCTAssertNil(scene.button(Self.word), "默认词不能变成可点的词")
    }

    func testHotWordsKeepTheirFilterAndOrderBesideTheWord() async throws {
        script.on(Self.hotWordsKey, Self.reply(Self.word, hot: ["雨伞", "牛奶", "雨伞", "  ", "充电宝"]))
        let scene = try await openShowingWord()
        let labels: Set = ["雨伞", "牛奶", "充电宝", Self.word]
        XCTAssertEqual(scene.nodes.filter { $0.isButton && labels.contains($0.label) }.map(\.label),
                       ["雨伞", "牛奶", "充电宝"])
        try await scene.tap(scene.button("充电宝"), "热词")
        await waitUntil("热词没有发起搜索") { !self.searches.isEmpty }
        XCTAssertEqual(searches.compactMap { queryItem("q", in: $0) }, ["充电宝"])
    }

    /// 未配置与不合契约的值都回到原提示。以同一响应里的热词出现作为「响应已处理」的依据。
    func testMissingOrInvalidWordKeepsTheStandardHint() async throws {
        for word in [nil, "", " \n ", "\u{3000}", String(repeating: "长", count: 21)] as [String?] {
            script.on(Self.hotWordsKey, Self.reply(word, hot: ["牛奶"]))
            let scene = try await openScene()
            await scene.wait("热词没有出现") { scene.button("牛奶") != nil }
            XCTAssertEqual(hint(scene.canvas), standard(scene), "默认词为 \(word.debugDescription)")
            scene.canvas.close()
        }
    }

    // MARK: - 只是占位

    func testReturnOnTheEmptyFieldNeitherSearchesNorRoutes() async throws {
        let target: [String: Any] = ["route": AppSearchRoutes.agentChat, "params": [String: Any]()]
        script.on(Self.hotWordsKey, Self.reply(Self.word, routes: [["keyword": Self.word, "target": target]]))
        let scene = try await openShowingWord()
        let path = scene.router.path.map(\.id)
        let root = scene.router.tabRoot.id
        XCTAssertFalse(scene.nodes.contains { ["search.submit", "search.clear"].contains($0.id) }, "输入框仍是空的")

        let input = try XCTUnwrap(field(scene.canvas))
        _ = input.delegate?.textFieldShouldReturn?(input)
        input.sendActions(for: .editingDidEndOnExit)
        await scene.canvas.pump(0.6)
        XCTAssertTrue(searches.isEmpty, "空输入按搜索键不能拿默认词去搜")
        XCTAssertEqual(scene.search.history.keywords, [], "默认词不能进历史")
        XCTAssertEqual(scene.router.path.map(\.id), path, "默认词不参与关键词直达")
        XCTAssertEqual(scene.router.tabRoot.id, root, "默认词不参与关键词直达")
        XCTAssertEqual(field(scene.canvas)?.text ?? "", "")
        scene.search.restoration.sceneEnteredBackground()
        let saved = try XCTUnwrap(SearchPageState.decode(scene.search.restoration.pageState(for: scene.destination.id)))
        XCTAssertEqual(saved.input, "", "默认词不能作为草稿保存")
        XCTAssertEqual(saved.conditions.keyword, "")
    }

    func testTypedTextIsSearchedAndResultsUseTheStandardHint() async throws {
        script.on(Self.hotWordsKey, Self.reply(Self.word))
        let scene = try await openShowingWord()
        let input = try XCTUnwrap(field(scene.canvas))
        _ = input.becomeFirstResponder()
        input.insertText("牛奶")
        await scene.wait("输入没有进页面") { scene.nodes.contains { $0.id == "search.submit" } }
        try await scene.tap(id: "search.clear")
        await assertStays(Self.word, scene.canvas, "默认页清空后仍显示默认词")

        input.insertText("牛奶")
        await scene.wait("第二次输入没有进页面") { scene.nodes.contains { $0.id == "search.submit" } }
        try await scene.tap(id: "search.submit")
        await scene.wait("没有出空结果") { scene.askAgent != nil }
        XCTAssertEqual(searches.compactMap { queryItem("q", in: $0) }, ["牛奶"])
        XCTAssertEqual(scene.search.history.keywords, ["牛奶"])

        try await scene.tap(scene.button(scene.search.texts.text("product.research")), "重新搜索")
        try await scene.tap(id: "search.clear")
        XCTAssertEqual(field(scene.canvas)?.text ?? "", "", "前提：结果页改词时已清空")
        await assertStays(standard(scene), scene.canvas, "结果页改词不是搜索默认页")
    }

    // MARK: - 不影响别处

    func testExplicitPlatformSearchAndHomeKeepTheirHints() async throws {
        script.on(Self.hotWordsKey, Self.reply(Self.word, hot: ["牛奶"]))
        let scene = try await openShowingWord()
        scene.router.open(RouteRequest(
            route: AppSearchRoutes.search, values: ["platform": .string("jd")], from: .inApp
        ))
        let destination = try XCTUnwrap(scene.router.path.last)
        XCTAssertNotEqual(destination.id, scene.destination.id, "前提：打开了新的搜索页")
        let page = A11yCanvas(AnyView(
            SearchRouteView(destination: destination)
                .environmentObject(scene.search).environmentObject(scene.app.me).environmentObject(scene.agent)
                .environmentObject(scene.app.config).environmentObject(scene.app.routing.privacy)
        ), height: 1400)
        let loaded = await page.wait { nodes in nodes.contains { $0.isButton && $0.label == "牛奶" } }
        XCTAssertTrue(loaded, "前提：这一页也收到了同一份响应")
        XCTAssertTrue(A11yTree.elements(page.root).contains {
            $0.id == "search.platform.jd" && $0.traits.contains(.selected)
        }, "前提：已指定京东")
        await assertStays(standard(scene), page, "明确平台的搜索沿用原提示")
        page.close()

        let home = A11yCanvas(AnyView(HomeSearchEntry(identifier: "home.search", onSearch: {})))
        defer { home.close() }
        await home.pump()
        XCTAssertEqual(A11yTree.node("home.search", in: home.root)?.label,
                       HomeDraftTexts.text("home.search.placeholder", [:]))
        XCTAssertFalse(A11yTree.nodes(home.root).contains { $0.label.contains(Self.word) })
    }

    // MARK: - 失效后不沿用

    func testSwitchingAccountDropsTheWord() async throws {
        script.on(Self.hotWordsKey, Self.reply(Self.word), .envelope(code: 0, data: Self.nothing, headers: [:]))
        let scene = try await openShowingWord()
        script.ok("GET /v1/me", MeSamples.me(account: "user-b"))
        try scene.app.switchAccount(to: "user-b")
        await waitUntil("身份没有切换") { scene.app.me.currentIdentity.account == "user-b" }
        await assertStays(standard(scene), scene.canvas, "上一个身份的默认词不能留给新身份")
    }

    func testReplyArrivingAfterAccountSwitchIsIgnored() async throws {
        script.on(Self.hotWordsKey, .hold, .envelope(code: 0, data: Self.nothing, headers: [:]))
        let scene = try await openScene()
        await waitUntil("热词请求没有挂起") { !WalletStubProtocol.heldIds.isEmpty }
        let late = try XCTUnwrap(WalletStubProtocol.heldIds.first)
        script.ok("GET /v1/me", MeSamples.me(account: "user-b"))
        try scene.app.switchAccount(to: "user-b")
        await waitUntil("身份没有切换") { scene.app.me.currentIdentity.account == "user-b" }
        WalletStubProtocol.release(late, with: Self.reply(Self.word))
        await assertStays(standard(scene), scene.canvas, "上一个身份的迟到响应不能显示")
    }

    func testWithdrawingConsentDropsTheWord() async throws {
        script.on(Self.hotWordsKey, Self.reply(Self.word), .envelope(code: 0, data: Self.nothing, headers: [:]))
        let scene = try await openShowingWord()
        scene.app.routing.privacy.withdraw()
        await scene.canvas.pump(0.6)
        let now = try XCTUnwrap(hint(scene.canvas), "前提：搜索页还在")
        let allowed = [SearchKeys.placeholder, SearchKeys.basicPlaceholder].map(scene.search.texts.text)
        XCTAssertTrue(allowed.contains(now), "撤回同意后仍显示「\(now)」")
    }

    /// 全部平台关闭再开放：新响应到达前不能先亮出关闭前的旧词，到达后用新词。
    func testWordFromBeforeSearchWasClosedIsNotReused() async throws {
        script.on(Self.hotWordsKey, Self.reply(Self.word), .hold)
        let scene = try await openShowingWord()
        await apply(try Self.config(search: []), to: scene)
        await scene.wait("搜索关闭后输入框还在") { self.field(scene.canvas) == nil }
        await apply(try Self.config(), to: scene)
        await scene.wait("搜索重新开放后没有输入框") { self.field(scene.canvas) != nil }
        await waitUntil("重新开放后没有再取默认词") { !WalletStubProtocol.heldIds.isEmpty }
        await assertStays(standard(scene), scene.canvas, "关闭前的默认词不能沿用")
        let next = try XCTUnwrap(WalletStubProtocol.heldIds.first)
        WalletStubProtocol.release(next, with: Self.reply("保温杯"))
        await scene.wait("没有换成新的默认词") { self.hint(scene.canvas) == "保温杯" }
    }
}
