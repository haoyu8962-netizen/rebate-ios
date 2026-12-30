import CouliNetwork
import Trade
import XCTest

extension ShareEditorLifecycleTests {
    func testPassiveDismissalKeepsDraftAndShowsOnlyConfirmedPreviewUntilDone() async {
        let page = await readyPage(withImage: true)
        let initial = page.text
        let key = page.idempotencyKey
        page.beginEdit()
        page.editBuffer = "unapplied 🍊\nsecond line"
        page.pauseEdit()
        XCTAssertFalse(page.editing)
        XCTAssertTrue(page.hasDraft)
        XCTAssertEqual(page.recipientPreview?.text, initial)
        XCTAssertEqual(page.text, initial)
        XCTAssertFalse(page.canAct)
        XCTAssertNil(page.recipient)
        XCTAssertFalse(page.startHandoff())
        page.openPreview(0)
        XCTAssertEqual(page.previewIndex, 0)
        page.toggleImage(0)
        page.closePreview()
        XCTAssertEqual(page.recipientPreview?.order, [])
        page.beginEdit()
        XCTAssertEqual(page.editBuffer, "unapplied 🍊\nsecond line")
        page.finishEdit()
        page.pauseEdit()
        XCTAssertFalse(page.hasDraft)
        XCTAssertTrue(page.canAct)
        XCTAssertEqual(page.recipient?.text, "unapplied 🍊\nsecond line\nlink\nbasis")
        XCTAssertEqual(page.idempotencyKey, key)
    }

    func testEmptyDraftAndExplicitDiscardRestoreLastConfirmation() async {
        let page = await readyPage()
        page.beginEdit()
        page.editBuffer = "previous"
        page.finishEdit()
        page.beginEdit()
        page.editBuffer = ""
        page.pauseEdit()
        XCTAssertTrue(page.hasDraft)
        XCTAssertFalse(page.canAct)
        page.beginEdit()
        XCTAssertEqual(page.editBuffer, "")
        page.cancelEdit()
        XCTAssertFalse(page.hasDraft)
        XCTAssertEqual(page.text, "previous\nlink\nbasis")
        page.beginEdit()
        page.editBuffer = "temporary"
        page.editBuffer = "previous"
        page.pauseEdit()
        XCTAssertFalse(page.hasDraft)
        XCTAssertTrue(page.canAct)
    }

    func testRegenerationMustConfirmBeforeDiscardingAPausedDraft() async {
        let page = await readyPage()
        page.beginEdit()
        page.editBuffer = "unsaved"
        page.pauseEdit()
        page.requestToggle(.linkLine)
        XCTAssertNil(page.pendingOverwrite)
        page.requestToggle(.title)
        XCTAssertEqual(page.pendingOverwrite, .title)
        page.cancelOverwrite()
        page.beginEdit()
        XCTAssertEqual(page.editBuffer, "unsaved")
        page.pauseEdit()
        page.requestToggle(.title)
        page.confirmOverwrite()
        XCTAssertNil(page.pendingOverwrite)
        XCTAssertFalse(page.hasDraft)
        XCTAssertEqual(page.text, "link\nbasis")
    }

    func testRouteAndSessionChangesClearOnlyTheirOwnDraftAndMedia() async {
        let session = ShareEditorSession()
        let first = await readyPage(session: session, withImage: true)
        first.beginEdit()
        first.editBuffer = "session draft"
        first.pauseEdit()
        let second = await readyPage(session: session)
        XCTAssertFalse(second.hasDraft)
        XCTAssertTrue(first.hasDraft)
        first.openPreview(0)
        session.owner = RequestOwnership(account: "A", generation: 2, epoch: 0)
        first.checkEditorOwner()
        XCTAssertFalse(first.hasDraft)
        XCTAssertNil(first.previewIndex)
        XCTAssertNil(first.recipientPreview)
        XCTAssertNil(first.images.data(0))
        XCTAssertEqual(first.selection.order, [])
        XCTAssertFalse(first.canAct)
        XCTAssertEqual(first.phase, .sessionChanged)
    }
}
