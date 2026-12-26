import ProductSearch
@testable import Search
import UIKit
import XCTest

@MainActor
final class SearchDraftTests: XCTestCase {
    let api = ManualSearchApi()
    let config = FakeSearchConfig()

    private func make(restored: SearchPageState? = nil, initial: String? = nil) -> SearchPageConfig {
        let page = SearchPageConfig(controller: SearchController(api: api, config: config), history: SearchHistory(),
                                    texts: TestTexts(), initialQuery: initial, initialPlatform: nil, restored: restored)
        page.allowsKeyword = { !$0.contains("://") }
        page.start()
        return page
    }

    func testCompositionFollowsLiveMarkedRangeAndDropsRemovedTextField() {
        let composition = SearchComposition()
        var field: UITextField? = UITextField()
        composition.field = field
        XCTAssertFalse(composition.isComposing)
        field?.setMarkedText("ping", selectedRange: NSRange(location: 4, length: 0))
        XCTAssertTrue(composition.isComposing)
        field?.unmarkText()
        XCTAssertFalse(composition.isComposing)
        field?.setMarkedText("guo", selectedRange: NSRange(location: 3, length: 0))
        XCTAssertTrue(composition.isComposing)
        field = nil
        XCTAssertNil(composition.field)
        XCTAssertFalse(composition.isComposing)
    }

    func testPasteOnlyFillsAndDoesNotPersistEvenForOrdinaryText() {
        let page = make()
        page.acceptPaste("milk tea", revision: page.fieldRevision)
        XCTAssertEqual(page.input, "milk tea")
        XCTAssertEqual(page.state().input, "")
        XCTAssertTrue(page.history.keywords.isEmpty)
        XCTAssertEqual(api.count, 0)
        page.input = ""
        page.input = "hand typed"
        XCTAssertEqual(page.state().input, "hand typed")
        page.input = "https://invalid.test/a"
        XCTAssertEqual(page.state().input, "")
    }

    func testLatePasteCannotOverwriteEvenIfUserClearsOrLeaves() {
        let page = make()
        let ticket = page.fieldRevision
        page.input = "tea"
        page.acceptPaste("stale", revision: ticket)
        XCTAssertEqual(page.input, "tea")
        page.input = ""
        page.acceptPaste("stale", revision: ticket)
        XCTAssertTrue(page.input.isEmpty)
        let next = page.fieldRevision
        page.leave()
        page.acceptPaste("stale", revision: next)
        XCTAssertTrue(page.input.isEmpty)
        XCTAssertEqual(api.count, 0)
    }

    func testExternalTextNeverReplaysFromSceneOrRoute() {
        let url = "https://invalid.test/sample"
        var scene = SearchPageState(input: url)
        let first = make(restored: scene)
        scene.conditions.keyword = url
        for page in [first, make(restored: scene), make(initial: url)] {
            XCTAssertTrue(page.input.isEmpty)
            XCTAssertTrue(page.state().conditions.keyword.isEmpty)
            XCTAssertTrue(page.history.keywords.isEmpty)
        }
        XCTAssertEqual(api.count, 0)
    }
}
