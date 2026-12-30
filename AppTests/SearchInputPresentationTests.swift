@testable import Couli
import CouliNetwork
import Foundation
import Search
import SwiftUI
import XCTest

/// 用真实搜索页和同一套无障碍树核对输入状态，不触碰系统剪贴板或真实网络。
@MainActor
final class SearchInputPresentationTests: XCTestCase {
    func testBlankInputAndClearingKeepSubmitHidden() async throws {
        try A11yTree.enable(self)
        let page = Self.page()
        let canvas = A11yCanvas(AnyView(SearchView(config: page)), width: 320, height: 568)
        defer { canvas.close() }
        await canvas.pump()
        XCTAssertTrue(A11yTree.elements(canvas.root).contains { $0.id == "search.back" })
        XCTAssertFalse(A11yTree.elements(canvas.root).contains { $0.id == "search.submit" })
        page.input = "milk"
        let showsActions = await canvas.wait { nodes in
            nodes.contains { $0.id == "search.submit" } && nodes.contains { $0.id == "search.clear" }
        }
        XCTAssertTrue(showsActions)
        let clear = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == "search.clear" })
        XCTAssertTrue(A11yTree.activate(clear))
        await canvas.pump()
        XCTAssertEqual(page.input, "")
        XCTAssertFalse(A11yTree.elements(canvas.root).contains { $0.id == "search.submit" })
    }

    func testAllSearchPlatformsOffOnlyShowsTheStandaloneLookup() async throws {
        try A11yTree.enable(self)
        let page = Self.page(available: false)
        page.pasteEntry = AnyView(Button("Lookup") {}.accessibilityIdentifier("test.lookup"))
        let canvas = A11yCanvas(AnyView(SearchView(config: page)), width: 320, height: 568, size: .accessibility2)
        defer { canvas.close() }
        await canvas.pump()
        XCTAssertEqual(page.controller.snapshot.phase, .unavailable)
        let ids = Set(A11yTree.elements(canvas.root).map(\.id))
        XCTAssertTrue(ids.contains("test.lookup"))
        XCTAssertTrue(ids.contains("search.back"))
        XCTAssertTrue(ids.isDisjoint(with: ["search.submit", "search.field", "search.error", "search.loadMoreRetry"]))
    }

    func testRawLinksAreNotRestorationStateOrKeywordFallbacks() {
        let page = Self.page()
        page.start()
        let copied = "https://e.tb.cn/h.Sample"
        page.input = copied
        XCTAssertEqual(page.state().input, "")
        page.searchByName(copied)
        XCTAssertEqual(page.controller.snapshot.keyword, "")
        XCTAssertTrue(page.history.keywords.isEmpty)
    }

    static func page(available: Bool = true) -> SearchPageConfig {
        let value = available ? "on" : "off"
        let controller = SearchController(api: NoKeywordRequests(), config: nil, layers: {
            ["current": ["taobao": value, "jd": value, "pdd": value]]
        })
        return SearchPageConfig(
            controller: controller, history: SearchHistory(), texts: AppSearchTexts(),
            initialQuery: nil, initialPlatform: nil
        )
    }
}

private final class NoKeywordRequests: SearchApi {
    func send(_: ApiCall, isValid _: @escaping @Sendable () -> Bool) async -> ApiResult {
        XCTFail("不应将粘贴原文提交为普通搜索词")
        return .localReject(reason: LocalRejectReason.callCancelled)
    }

    func send(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, expected _: RequestOwnership?
    ) async -> ApiResult {
        await send(call, isValid: isValid)
    }
}
