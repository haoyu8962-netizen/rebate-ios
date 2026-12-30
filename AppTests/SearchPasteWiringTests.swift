import Clipboard
@testable import Couli
import Foundation
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// 测试系统粘贴的交付边界，仍使用原有假剪贴板和真实 AppClipboard，绝不读取设备剪贴板。
extension ClipboardWiringTests {
    private func searchInput(_ fixture: Fixture, available: Bool = true) throws -> (SearchPageConfig, UUID) {
        fixture.clipboard.sceneActive()
        fixture.routing.router.open(RouteRequest(route: "Search", from: .inApp))
        let id = try XCTUnwrap(fixture.routing.router.path.last?.id)
        let page = SearchInputPresentationTests.page(available: available)
        fixture.clipboard.installSearchPaste(page, id: id)
        page.start()
        return (page, id)
    }

    func testSearchPasteUsesOneInlineSystemControlUntilTypingAtNarrowLargeText() async throws {
        try A11yTree.enable(self)
        let fixture = make()
        let (page, _) = try searchInput(fixture)
        let canvas = A11yCanvas(AnyView(SearchView(config: page)), width: 320, height: 568, size: .accessibility2)
        defer { canvas.close() }
        await canvas.pump()

        func controls(_ view: UIView) -> [UIPasteControl] {
            if let paste = view as? UIPasteControl {
                return [paste]
            }
            return view.subviews.flatMap { controls($0) }
        }

        let pasted = controls(canvas.window)
        XCTAssertEqual(pasted.count, 1)
        let paste = try XCTUnwrap(pasted.first)
        XCTAssertEqual(paste.accessibilityIdentifier, "clipboard.searchPaste")
        let frame = paste.convert(paste.bounds, to: canvas.window)
        let back = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == "search.back" })
        XCTAssertGreaterThanOrEqual(frame.width, 44)
        XCTAssertGreaterThanOrEqual(frame.height, 44)
        XCTAssertLessThanOrEqual(frame.maxX, canvas.window.bounds.maxX)
        XCTAssertLessThanOrEqual(frame.minY, back.frame.midY)
        XCTAssertGreaterThanOrEqual(frame.maxY, back.frame.midY)

        page.input = "milk"
        await canvas.pump()
        XCTAssertTrue(controls(canvas.window).isEmpty)
        XCTAssertTrue(A11yTree.elements(canvas.root).contains { $0.id == "search.clear" })
        XCTAssertEqual(fixture.clipboard.readCount, 0)
        XCTAssertEqual(fixture.clipboard.parseCount, 0)
    }

    func testSearchPasteStagesWithoutUploadingAndOnlyRecognizesTheConfirmedEditOnce() async throws {
        let fixture = make()
        let (page, id) = try searchInput(fixture)
        let clipboard = fixture.clipboard
        let delivery = try XCTUnwrap(clipboard.beginSearchPaste(page, id: id))
        XCTAssertNil(clipboard.beginSearchPaste(page, id: id))
        XCTAssertTrue(page.pasteBusy)
        delivery(link)
        delivery("https://e.tb.cn/h.Duplicate")
        XCTAssertEqual(page.input, link)
        XCTAssertFalse(page.pasteBusy)
        XCTAssertEqual(clipboard.readCount, 1)
        XCTAssertEqual(clipboard.parseCount, 0)
        XCTAssertEqual(fixture.api.bodies, [])
        XCTAssertEqual(page.state().input, "")
        var saved: [SearchPageState] = []
        page.onStateChange = { saved.append($0) }
        page.input = "https://e.tb.cn/h.Edited 「新商品」 这段内容不能上传"
        page.flushState()
        XCTAssertFalse(saved.contains { $0.input.contains("Edited") })
        XCTAssertTrue(page.submitInput())
        XCTAssertFalse(page.submitInput())
        await clipboard.waitForParse()
        XCTAssertEqual(fixture.api.bodies.count, 1)
        let body = try XCTUnwrap(fixture.api.bodies.first)
        XCTAssertTrue(body.contains("Edited"))
        XCTAssertFalse(body.contains("Demo01"))
        XCTAssertFalse(body.contains("这段内容不能上传"))
        XCTAssertEqual(fixture.routing.router.path.last?.route, "ProductDetail")
        XCTAssertEqual(page.input, "")
        XCTAssertEqual(page.state().conditions.keyword, "")
        XCTAssertEqual(page.history.keywords, [])
    }

    func testSearchPasteAfterAChangedOrCancelledInputDoesNotResurrectRawText() throws {
        let fixture = make()
        let (page, id) = try searchInput(fixture)
        let clipboard = fixture.clipboard
        let delayed = try XCTUnwrap(clipboard.beginSearchPaste(page, id: id))
        page.input = "milk"
        page.input = ""
        delayed(link)
        XCTAssertEqual(page.input, "")
        let cancelled = try XCTUnwrap(clipboard.beginSearchPaste(page, id: id))
        page.cancelEditing()
        cancelled(link)
        XCTAssertEqual(page.input, "")
        try XCTUnwrap(clipboard.beginSearchPaste(page, id: id))(link)
        page.cancelEditing()
        XCTAssertEqual(page.input, "")
        XCTAssertFalse(page.submitInput())
        XCTAssertEqual(clipboard.parseCount, 0)
        XCTAssertNil(clipboard.result)
    }

    func testSearchPasteDraftIsClearedOnScreenAccountPrivacyEnvironmentAndSceneChanges() throws {
        let invalidations: [(Fixture) -> Void] = [
            { $0.clipboard.sceneBackground() },
            { $0.routing.router.path = [] },
            { $0.clipboard.sensitiveOverlayShown() },
            { $0.clipboard.sessionChanged() },
            { $0.clipboard.environmentSwitched() },
            { $0.state.privacy = .basicMode
                $0.clipboard.privacyChanged(.basicMode)
            },
        ]
        for (index, invalidate) in invalidations.enumerated() {
            let fixture = make()
            let (page, id) = try searchInput(fixture)
            try XCTUnwrap(fixture.clipboard.beginSearchPaste(page, id: id))(link)
            XCTAssertEqual(page.input, link)
            invalidate(fixture)
            XCTAssertEqual(page.input, "", "第 \(index) 个作废出口")
            XCTAssertFalse(page.submitInput())
            XCTAssertEqual(fixture.clipboard.parseCount, 0)
            XCTAssertTrue(page.history.keywords.isEmpty)
        }
    }

    func testSearchPasteSubmissionRechecksOwnerWhenInvalidationHasNotBeenPublishedYet() throws {
        let fixture = make()
        let (page, id) = try searchInput(fixture)
        try XCTUnwrap(fixture.clipboard.beginSearchPaste(page, id: id))(link)
        fixture.state.session += 1
        XCTAssertFalse(page.submitInput())
        XCTAssertEqual(page.input, "")
        XCTAssertEqual(fixture.clipboard.parseCount, 0)
        page.input = "https://e.tb.cn/h.Second"
        fixture.state.epoch += 1
        XCTAssertFalse(page.submitInput())
        XCTAssertEqual(page.input, "")
        XCTAssertTrue(page.history.keywords.isEmpty)
    }

    func testSearchPastedMultipleLinksUseEditableLookupSheetAndKeepOriginalContent() async throws {
        let fixture = make()
        let (page, id) = try searchInput(fixture)
        let text = link + "\nhttps://item.jd.com/123.html"
        try XCTUnwrap(fixture.clipboard.beginSearchPaste(page, id: id))(text)
        XCTAssertNil(fixture.clipboard.lookup)
        XCTAssertTrue(page.submitInput())
        await fixture.clipboard.waitForParse()
        let draft = try XCTUnwrap(fixture.clipboard.lookup)
        XCTAssertEqual(draft.input, text)
        XCTAssertTrue(draft.allowsNameSearch())
        XCTAssertEqual(fixture.api.bodies.count, 1)
        XCTAssertTrue(page.history.keywords.isEmpty)
        XCTAssertEqual(page.state().input, "")
        XCTAssertEqual(page.controller.snapshot.keyword, "")
    }

    func testSearchPasteBlocksPrivateDataInBasicModeAndKeepsStandaloneFallbackWhenClosed() async throws {
        let fixture = make()
        let (page, id) = try searchInput(fixture, available: false)
        XCTAssertNil(fixture.clipboard.beginSearchPaste(page, id: id))
        XCTAssertNotNil(page.pasteEntry)
        let deliver = try XCTUnwrap(fixture.clipboard.beginSearchLookup(page, id: id))
        deliver(link)
        deliver(link)
        await fixture.clipboard.waitForParse()
        let lookup = try XCTUnwrap(fixture.clipboard.lookup)
        XCTAssertEqual(lookup.input, link)
        XCTAssertEqual(lookup.rows.count, 1)
        XCTAssertFalse(lookup.allowsNameSearch())
        fixture.clipboard.lookupSearch(lookup)
        XCTAssertTrue(fixture.clipboard.lookup === lookup)
        XCTAssertEqual(fixture.api.bodies.count, 1)
        XCTAssertEqual(fixture.routing.router.path.last?.id, id)
        XCTAssertEqual(page.state().input, "")
        XCTAssertTrue(page.history.keywords.isEmpty)
        fixture.clipboard.closeLookup(lookup)
        let delayed = try XCTUnwrap(fixture.clipboard.beginSearchLookup(page, id: id))
        fixture.clipboard.sceneBackground()
        delayed(link)
        XCTAssertNil(fixture.clipboard.lookup)
        XCTAssertEqual(fixture.api.bodies.count, 1)

        let basic = make()
        let (other, otherId) = try searchInput(basic)
        basic.state.privacy = .basicMode
        basic.clipboard.privacyChanged(.basicMode)
        XCTAssertFalse(other.allowsPaste)
        XCTAssertNil(basic.clipboard.beginSearchPaste(other, id: otherId))
        other.input = "￥abcXYZ123￥"
        XCTAssertFalse(other.submitInput())
        XCTAssertTrue(other.history.keywords.isEmpty)
        XCTAssertEqual(other.state().input, "")
        XCTAssertEqual(basic.clipboard.readCount, 0)
    }
}
