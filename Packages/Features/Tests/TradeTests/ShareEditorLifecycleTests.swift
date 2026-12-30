import CouliNetwork
import Foundation
@testable import Trade
import XCTest

@MainActor
final class ShareEditorLifecycleTests: XCTestCase {
    func testLeavingClearsDraftAndRejectsLateEditorEvents() async {
        let page = await readyPage()
        page.beginEdit()
        page.editBuffer = "unfinished"
        page.leave()
        XCTAssertFalse(page.editing)
        XCTAssertEqual(page.editBuffer, "")
        XCTAssertNil(page.copy)
        XCTAssertNil(page.materials)
        page.editBuffer = "late input"
        page.finishEdit()
        page.beginEdit()
        XCTAssertFalse(page.editing)
        XCTAssertEqual(page.editBuffer, "")
        XCTAssertEqual(page.text, "")
        XCTAssertFalse(page.canAct)
        XCTAssertNil(page.recipient)
    }

    func testOwnerChangeCannotCommitOrRestorePreviousCopy() async {
        let session = ShareEditorSession()
        let page = await readyPage(session: session)
        page.beginEdit()
        page.editBuffer = "private draft"
        session.owner = RequestOwnership(account: "B", generation: 2, epoch: 0)
        page.finishEdit()
        XCTAssertFalse(page.canAct)
        XCTAssertFalse(page.startHandoff())
        XCTAssertEqual(page.text, "")
        XCTAssertNil(page.copy)
        XCTAssertNil(page.materials)
        page.beginEdit()
        XCTAssertFalse(page.editing)
        XCTAssertEqual(page.editBuffer, "")
    }

    func testCancellingSystemSharePreservesConfirmedTextAndLockedLines() async throws {
        let page = await readyPage()
        page.beginEdit()
        page.editBuffer = "approved"
        page.finishEdit()
        XCTAssertEqual(page.text, "approved\nlink\nbasis")
        XCTAssertTrue(page.startHandoff())
        let request = try XCTUnwrap(page.handoff)
        XCTAssertEqual(request.text, page.text)
        page.finishHandoff(request.id, outcome: .cancelled)
        XCTAssertNil(page.handoff)
        XCTAssertEqual(page.lastHandoffOutcome, .cancelled)
        XCTAssertEqual(page.text, "approved\nlink\nbasis")
        XCTAssertTrue(page.canAct)
    }

    func readyPage(session: ShareEditorSession = ShareEditorSession(),
                   withImage: Bool = false) async -> ShareController {
        let api = FakeTradeApi()
        api.auto = { _ in
            TradeFixtures.ok([
                "link_id": "share-test",
                "share_url": "https://example.invalid/item",
                "images": withImage ? [["url": "https://example.invalid/one"]] : [],
                "copy": [
                    "default_text": "initial\nlink\nbasis",
                    "parts": ["title": "initial", "link_line": "link"],
                    "include_default": ["title", "link_line"],
                ],
            ])
        }
        let page = ShareController(
            request: .init(platform: "jd", productKey: "jd:test"),
            api: api,
            images: ShareImageStore(fetch: { _ in Data([1]) }, decode: { _ in NSObject() }),
            ownershipNow: { session.owner }
        )
        page.start()
        await eventually { page.phase == .ready && (!withImage || page.images.isLoaded(0)) }
        return page
    }
}

@MainActor
final class ShareEditorSession {
    var owner = RequestOwnership(account: "A", generation: 1, epoch: 0)
}
