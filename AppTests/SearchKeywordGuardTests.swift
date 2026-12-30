import Clipboard
@testable import Couli
import CouliNetwork
import Foundation
import Router
import Search
import SwiftUI
import XCTest

extension SearchPasteGuardTests {
    /// 同一页已经有淘宝关键词及筛选。不能先切平台查旧词，再改词查第二次。
    func testJDTitleFromAReorderedBatchSearchesOnceOnJDOrTheFirstAvailablePlatform() async throws {
        try A11yTree.enable(self)
        for jdSearch in [true, false] {
            let fixture = try makePage(jdSearch: jdSearch)
            let page = fixture.page
            page.input = "牛奶"
            XCTAssertTrue(page.submitInput())
            await fixture.finish()
            XCTAssertTrue(page.controller.setFilters(hasCoupon: true, minFen: 800, maxFen: nil))
            await fixture.finish()
            XCTAssertEqual(page.controller.snapshot.platform, "taobao")
            XCTAssertTrue(page.controller.snapshot.hasCoupon)
            let round = page.controller.snapshot.queryRound

            fixture.clipboard.beginLookup()
            let draft = try XCTUnwrap(fixture.clipboard.lookup)
            draft.edit("「相邻商品」 \(tbLink)\n\(jdLink) 「蓝牙耳机」")
            try fixture.api.replyWithRows([
                ["hit": ["platform": "jd", "kind": "url", "raw": jdLink], "error_code": 30131],
                ["hit": ["platform": "taobao", "kind": "url", "raw": tbLink], "error_code": 30132],
            ])
            fixture.clipboard.queryLookup(draft)
            await fixture.finish()
            XCTAssertEqual(fixture.api.calls.map(\.operationId), ["searchProducts", "searchProducts", "parseInput"])
            XCTAssertEqual(page.controller.snapshot.queryRound, round)
            let before = fixture.api.calls.count
            let canvas = A11yCanvas(AnyView(RebateLookupView(clipboard: fixture.clipboard, draft: draft)), height: 1400)
            defer { canvas.close() }
            await canvas.pump()
            let button = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == "lookup.byName.0" })
            XCTAssertTrue(A11yTree.activate(button))
            await canvas.pump(0.1)
            await fixture.finish()
            XCTAssertNil(fixture.clipboard.lookup)
            XCTAssertEqual(fixture.routing.router.path.map(\.id), [fixture.id])
            XCTAssertEqual(page.controller.snapshot.queryRound, round + 1)
            XCTAssertEqual(page.history.keywords, ["蓝牙耳机", "牛奶"])
            let expected = jdSearch ? "jd" : "taobao"
            XCTAssertEqual(page.controller.snapshot.conditions, SearchConditions(keyword: "蓝牙耳机", platform: expected))
            XCTAssertEqual(fixture.api.calls.count, before + 1)
            try fixture.api.assertSearch("蓝牙耳机", platform: expected, after: before)
        }
    }

    func testRepeatedSubmitWhileFirstRequestIsHeldKeepsItsRequestAndResult() async throws {
        let fixture = try makePage()
        let page = fixture.page
        fixture.api.holdNextSearch = true
        defer { fixture.api.release() }
        page.input = "牛奶"
        XCTAssertTrue(page.submitInput())
        await waitUntil("第一个请求没有挂起") { fixture.api.held != nil }
        XCTAssertEqual(page.controller.snapshot.phase, .loading)
        let round = page.controller.snapshot.queryRound
        page.input = "  牛奶  "
        _ = page.submitInput()
        _ = page.submitInput()
        XCTAssertEqual(page.controller.snapshot.queryRound, round, "不能先取消再用同一条件重发")
        fixture.api.release()
        await fixture.finish()
        XCTAssertEqual(page.controller.snapshot.phase, .empty, "第一次的正常答复应被接受")
        XCTAssertEqual(page.controller.snapshot.queryRound, round)
        XCTAssertEqual(page.history.keywords, ["牛奶"])
        try fixture.api.assertSearch("牛奶", platform: "taobao")
    }

    func testSuccessfulResubmitPreservesFiltersScrollAnchorAndNextPageCursor() async throws {
        let fixture = try makePage()
        let page = fixture.page
        let firstPage: [String: Any] = [
            "items": [try XCTUnwrap(jdRow()["card"] as? [String: Any])], "has_more": true, "next_cursor": "page-2",
        ]
        fixture.api.searchReply = .success(data: try JSONSerialization.data(withJSONObject: firstPage),
                                           traceId: nil, idempotencyKey: nil)
        XCTAssertTrue(page.controller.selectTab("jd"))
        page.input = "蓝牙 耳机"
        XCTAssertTrue(page.submitInput())
        await fixture.finish()
        XCTAssertTrue(page.controller.selectSort("sales_desc"))
        await fixture.finish()
        XCTAssertTrue(page.controller.setFilters(hasCoupon: true, minFen: 500, maxFen: 5000))
        await fixture.finish()
        page.flushState()
        page.topResultCardChanged(index: 0, offset: -24)
        let before = page.controller.snapshot
        XCTAssertEqual(before.phase, .content)
        XCTAssertEqual(fixture.api.calls.count, 3)
        page.input = "  蓝牙    耳机  "
        _ = page.submitInput()
        await fixture.finish()
        page.flushState()
        XCTAssertEqual(page.controller.snapshot.queryRound, before.queryRound)
        XCTAssertEqual(page.controller.snapshot.shownSeq, before.shownSeq)
        XCTAssertEqual(page.controller.snapshot.conditions, before.conditions)
        XCTAssertEqual(page.scrollAnchor, 0)
        XCTAssertEqual(page.scrollOffset, -24)
        XCTAssertEqual(fixture.api.calls.count, 3)
        XCTAssertTrue(page.controller.loadMore())
        await fixture.finish()
        XCTAssertEqual(fixture.api.calls.count, 4)
        XCTAssertTrue(fixture.api.calls.last?.query?.contains("cursor=page-2") == true)
    }

    func testEmptySuccessIsNotAnErrorButAChangedKeywordStillSearches() async throws {
        let fixture = try makePage()
        let page = fixture.page
        page.input = "找不到的商品"
        XCTAssertTrue(page.submitInput())
        await fixture.finish()
        XCTAssertEqual(page.controller.snapshot.phase, .empty)
        let round = page.controller.snapshot.queryRound
        _ = page.submitInput()
        await fixture.finish()
        XCTAssertEqual(page.controller.snapshot.queryRound, round)
        try fixture.api.assertSearch("找不到的商品", platform: "taobao")
        page.input = "玩偶"
        XCTAssertTrue(page.submitInput())
        await fixture.finish()
        XCTAssertEqual(fixture.api.calls.count, 2)
        try fixture.api.assertSearch("玩偶", platform: "taobao", after: 1)
    }

    func testFailedKeywordCanBeResubmittedOrRetriedOnceWithTheSameConditions() async throws {
        for useRetry in [false, true] {
            let fixture = try makePage()
            let page = fixture.page
            let empty = fixture.api.searchReply
            fixture.api.searchReply = PasteGuardAPI.failure(50001)
            page.input = "牛奶"
            XCTAssertTrue(page.submitInput())
            await fixture.finish()
            XCTAssertEqual(page.controller.snapshot.phase, .error)
            let failed = try XCTUnwrap(fixture.api.calls.first)
            fixture.api.searchReply = empty
            XCTAssertTrue(useRetry ? page.controller.retry() : page.submitInput())
            await fixture.finish()
            XCTAssertEqual(page.controller.snapshot.phase, .empty)
            XCTAssertEqual(fixture.api.calls, [failed, failed])
            XCTAssertEqual(page.history.keywords, ["牛奶"])
            XCTAssertFalse(page.controller.retry())
        }
    }
}
