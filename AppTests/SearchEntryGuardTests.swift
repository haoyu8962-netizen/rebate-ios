import AgentCore
@testable import Couli
import Foundation
import Generated
import Router
import SwiftUI
import XCTest

/// UI-r4 搜索入口：平台、热销榜和 AI 示例何时出现、点了去哪、带了什么。
@MainActor
final class SearchEntryGuardTests: SearchEntryTestCase {
    // MARK: - 平台选择

    func testPlatformChoicesFollowConfigAndChoosingOneSendsNoSearch() async throws {
        let scene = try await openScene()
        XCTAssertEqual(scene.platforms, ["taobao", "jd"], "只列可搜索的平台")
        XCTAssertEqual(scene.selectedPlatforms, ["taobao"])
        try await scene.tap(id: "search.platform.jd")
        XCTAssertEqual(scene.selectedPlatforms, ["jd"])
        await quietWindow(0.5)
        XCTAssertTrue(searches.isEmpty, "还没有关键词，换平台不能发搜索")

        await apply(try Self.config(search: ["taobao", "pdd"]), to: scene)
        await scene.wait("平台没有跟随新配置") { scene.platforms == ["taobao", "pdd"] }
        XCTAssertEqual(scene.selectedPlatforms, ["taobao"], "选中的平台关闭后回落到可用平台")
        XCTAssertTrue(searches.isEmpty, "没有关键词的回落也不能发搜索")
    }

    func testChosenPlatformIsUsedByTheNextKeyword() async throws {
        script.ok("GET /v1/search/hot-words", #"{"hot_words":[{"text":"牛奶"}]}"#)
        let scene = try await openScene()
        await scene.wait("热词没有出现") { scene.button("牛奶") != nil }
        try await scene.tap(id: "search.platform.jd")
        XCTAssertTrue(searches.isEmpty)
        try await scene.tap(scene.button("牛奶"), "热词")
        await waitUntil("热词没有发起搜索") { !self.searches.isEmpty }
        await scene.wait("没有出空结果") { scene.askAgent != nil }
        XCTAssertEqual(searches.count, 1)
        let request = try XCTUnwrap(searches.first)
        XCTAssertEqual(queryItem("q", in: request), "牛奶")
        XCTAssertEqual(queryItem("platform", in: request), "jd")
    }

    // MARK: - 入口与结果状态

    func testStartOptionsStayHiddenInResultsEvenWhenTheFieldIsCleared() async throws {
        let scene = try await openScene(query: "牛奶")
        await scene.wait("没有出空结果") { scene.askAgent != nil }
        assertNoStartOptions(scene, "结果页")
        try await scene.tap(scene.button(scene.search.texts.text("product.research")), "重新搜索")
        try await scene.tap(id: "search.clear")
        XCTAssertTrue(scene.nodes.contains { $0.id == "search.cancel" }, "前提：正在改词")
        XCTAssertFalse(scene.nodes.contains { $0.id == "search.clear" }, "前提：输入框已清空")
        assertNoStartOptions(scene, "改词时清空输入框")
        XCTAssertNil(scene.askAgent, "改词时底下的空结果入口不可点")
        XCTAssertEqual(searches.count, 1, "清空不能再搜一次")
        try await scene.tap(id: "search.cancel")
        await scene.wait("取消后没有回到原结果") { scene.askAgent != nil }
        XCTAssertEqual(searches.count, 1)
    }

    private func assertNoStartOptions(_ scene: SearchEntryScene, _ when: String,
                                      file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(scene.platforms, [], "\(when)不应有平台入口", file: file, line: line)
        XCTAssertTrue(scene.examples.isEmpty, "\(when)不应有 AI 示例", file: file, line: line)
        XCTAssertNil(scene.rank, "\(when)不应有热销榜", file: file, line: line)
    }

    func testAskAgentAppearsOnlyForAnUnfilteredEmptyResult() async throws {
        let scene = try await openScene(query: "牛奶")
        await scene.wait("没有出空结果") { scene.askAgent != nil }
        try await scene.tap(id: "search.filter.coupon")
        let clear = scene.search.texts.text("filter.clear")
        await scene.wait("没有出筛选后的空结果") { scene.button(clear) != nil }
        XCTAssertNil(scene.askAgent, "筛选造成的空结果应先清筛选")
        script.fail("GET \(Self.searchPath)", 50001)
        try await scene.tap(scene.button(clear), "清除筛选")
        await scene.wait("没有出错误态") { scene.nodes.contains { $0.inside("search.error") || $0.id == "search.error" } }
        XCTAssertNil(scene.askAgent, "请求失败不是没有结果")
    }

    // MARK: - 热销榜

    func testRankIsHiddenWhileItsRouteIsUnreleased() async throws {
        try XCTSkipIf(Routes.all[DiscoveryFeed.ranking]?.sinceIOS != nil, "契约已发布热销榜，此前提不再成立")
        let scene = try await openScene(rankReleased: false)
        XCTAssertFalse(scene.app.me.rankPlatforms.isEmpty, "前提：榜源已配置")
        XCTAssertEqual(scene.platforms, ["taobao", "jd"], "前提：入口页已显示")
        XCTAssertNil(scene.rank)
    }

    func testRankFollowsConfiguredSources() async throws {
        let scene = try await openScene(config: try Self.config(rank: []))
        XCTAssertTrue(scene.app.me.availableRoutes().contains(DiscoveryFeed.ranking), "前提：路由已放行")
        XCTAssertNil(scene.rank, "没有榜源时不显示")
        await apply(try Self.config(rank: ["jd"]), to: scene)
        await scene.wait("有榜源后没有显示") { scene.rank != nil }
    }

    func testRankCarriesTheChosenPlatformOnlyWhenItHasASource() async throws {
        for (platform, expected) in [("jd", "jd"), ("taobao", nil)] as [(String, String?)] {
            let scene = try await openScene(config: try Self.config(rank: ["jd"]))
            if platform != "taobao" {
                try await scene.tap(id: "search.platform.\(platform)")
            }
            XCTAssertEqual(scene.selectedPlatforms, [platform])
            try await scene.tap(scene.rank, "热销榜")
            XCTAssertEqual(scene.router.path.map(\.route), [AppSearchRoutes.search, DiscoveryFeed.ranking])
            let params = try XCTUnwrap(scene.router.path.last).params
            XCTAssertEqual(params["platform"]?.stringValue, expected)
            XCTAssertEqual(params.count, expected == nil ? 0 : 1, "榜单只收平台")
            XCTAssertTrue(searches.isEmpty)
            scene.canvas.close()
        }
    }

    // MARK: - AI 入口

    func testAgentEntriesFollowAvailabilityWhileThePageStaysOpen() async throws {
        let scene = try await openScene(config: try Self.config(agent: false))
        XCTAssertTrue(scene.examples.isEmpty)
        await apply(try Self.config(agent: true), to: scene)
        await scene.wait("AI 开放后没有示例") { !scene.examples.isEmpty }
        XCTAssertEqual(scene.examples.map(\.label), SearchDraftTexts.agentSearchExamples)
        await apply(try Self.config(agent: false), to: scene)
        await scene.wait("AI 关闭后示例还在") { scene.examples.isEmpty }
        XCTAssertEqual(scene.platforms, ["taobao", "jd"], "普通搜索不受影响")
        XCTAssertEqual(agentRequests, [])
    }

    func testEmptyResultHasNoAgentEntryWhenAgentIsClosed() async throws {
        let scene = try await openScene(config: try Self.config(agent: false), query: "牛奶")
        let research = scene.search.texts.text("product.research")
        await scene.wait("没有出空结果") { scene.button(research) != nil }
        XCTAssertNil(scene.askAgent)
    }

    func testRestrictedSessionGetsNeitherRankNorAgent() async throws {
        let scene = try await openScene(scope: "deletion_only")
        XCTAssertEqual(scene.app.client.isolatedSessionScope, "deletion_only", "前提：页面正在使用受限会话")
        XCTAssertTrue(scene.app.me.currentIdentity.member, "前提：受限会话仍是已登录")
        XCTAssertEqual(scene.platforms, ["taobao", "jd"], "前提：入口页已显示")
        XCTAssertNil(scene.rank)
        XCTAssertTrue(scene.examples.isEmpty)
    }

    // MARK: - 示例只填空草稿

    func testExampleFillsTheEmptyDraftWithoutSending() async throws {
        let scene = try await openScene()
        let example = try XCTUnwrap(scene.examples.last)
        try await scene.tap(example, "AI 示例")
        assertAgentOpened(scene)
        let chat = scene.chat(entry: scene.router.tabRoot)
        XCTAssertEqual(chat.draft, example.label)
        await quietWindow(0.5)
        XCTAssertEqual(chat.draft, example.label, "等用户自己发送")
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertFalse(chat.busy || chat.sending)
        XCTAssertEqual(agentRequests, [], "点示例不能发消息或建会话")
        XCTAssertTrue(searches.isEmpty)
    }

    func testExampleKeepsAnUnsentDraft() async throws {
        let scene = try await openScene()
        let chat = scene.chat()
        chat.draft = "没发出的字"
        try await scene.tap(scene.examples.first, "AI 示例")
        assertAgentOpened(scene)
        XCTAssertTrue(scene.chat(entry: scene.router.tabRoot) === chat, "同一身份沿用原对话")
        XCTAssertEqual(chat.draft, "没发出的字")
        XCTAssertEqual(agentRequests, [])
    }

    func testExampleAfterSwitchingAccountNeverTouchesThePreviousDraft() async throws {
        let scene = try await openScene()
        let previous = scene.chat()
        previous.draft = "上一个账号没发出的字"
        script.ok("GET /v1/me", MeSamples.me(account: "user-b"))
        try scene.app.switchAccount(to: "user-b")
        await waitUntil("身份没有切换") { scene.app.me.currentIdentity.account == "user-b" }
        await scene.wait("新账号的 AI 入口没有出现") { !scene.examples.isEmpty }
        let example = try XCTUnwrap(scene.examples.first)
        try await scene.tap(example, "AI 示例")
        assertAgentOpened(scene)
        let current = scene.chat(entry: scene.router.tabRoot)
        XCTAssertFalse(current === previous)
        XCTAssertEqual(current.draft, example.label)
        XCTAssertNotEqual(previous.draft, example.label)
        XCTAssertEqual(agentRequests, [])
    }

    /// 搜索词可能含隐私，空结果入口只打开 AI，不替用户转述。
    func testEmptyResultEntryDoesNotCarryTheKeyword() async throws {
        for unsent in ["", "没发出的字"] {
            let scene = try await openScene(query: "没人卖的东西")
            await scene.wait("没有出空结果") { scene.askAgent != nil }
            let chat = scene.chat()
            chat.draft = unsent
            try await scene.tap(scene.askAgent, "空结果 AI 入口")
            assertAgentOpened(scene)
            let opened = scene.chat(entry: scene.router.tabRoot)
            XCTAssertTrue(opened === chat)
            XCTAssertEqual(opened.draft, unsent)
            XCTAssertNil(opened.context)
            XCTAssertNil(opened.searchTerm)
            XCTAssertEqual(agentRequests, [])
            scene.canvas.close()
        }
    }

    private func assertAgentOpened(_ scene: SearchEntryScene, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(scene.router.tabRoot.route, AppSearchRoutes.agentChat, file: file, line: line)
        XCTAssertTrue(scene.router.path.isEmpty, file: file, line: line)
        XCTAssertTrue(scene.router.tabRoot.params.isEmpty, "入口不能带搜索词或示例", file: file, line: line)
    }
}
