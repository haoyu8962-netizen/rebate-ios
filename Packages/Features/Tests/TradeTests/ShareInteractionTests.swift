import CouliNetwork
import Foundation
@testable import Trade
import XCTest

@MainActor
final class ShareInteractionTests: XCTestCase {
    private let api = FakeTradeApi()
    private var owner = RequestOwnership(account: "user-a", generation: 1, epoch: 0)
    private var events: [ShareInteraction] = []
    private let input = "https://s.example.invalid/abc"
    private let code = "sample-code"
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func subject() -> ShareController {
        let images = ShareImageStore(fetch: { _ in Data([1, 2]) }, decode: { _ in NSObject() })
        let controller = ShareController(
            request: .init(platform: "taobao", productKey: "tb:123"), api: api, images: images,
            ownershipNow: { self.owner }, files: ShareHandoffFiles(root: root)
        )
        controller.onInteraction = { self.events.append($0) }
        return controller
    }

    private func ready(tpwd: Bool = false) async -> ShareController {
        var result: TradeObject = [
            "link_id": "id-1", "share_url": input,
            "images": [["url": "https://s.example.invalid/image.png"]],
            "copy": ["default_text": "fixture", "parts": ["title": "fixture"], "include_default": ["title"]],
        ]
        if tpwd {
            result["tpwd"] = code
        }
        let controller = subject()
        api.auto = { _ in TradeFixtures.ok(result) }
        controller.start()
        await eventually { controller.canAct && controller.selection.order == [0] }
        return controller
    }

    func testCopyReportsOnlyTheSuccessfulKindAndNoDuplicateGeneration() async {
        let controller = await ready(tpwd: true)
        defer { controller.leave() }
        controller.start()
        XCTAssertFalse(controller.copyToClipboard(fullText: true) { _ in false })
        XCTAssertTrue(controller.copyToClipboard(fullText: false) { $0 == self.code })
        controller.beginEdit()
        controller.editBuffer = "new"
        XCTAssertFalse(controller.copyToClipboard(fullText: true) { _ in true })
        controller.finishEdit()
        XCTAssertTrue(controller.copyToClipboard(fullText: true) { $0 == "new" })
        XCTAssertEqual(events, [.generated(success: true), .copied(.tpwdOnly), .copied(.fullText)])
        XCTAssertEqual(api.calls.count, 1)
    }

    func testCancelledHandoffCleansTemporaryFilesKeepsSelectionAndHasOneOutcome() async throws {
        let controller = await ready()
        defer { controller.leave(); try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(controller.copyToClipboard(fullText: false) { $0 == self.input })
        controller.beginEdit()
        controller.cancelEdit()
        XCTAssertTrue(controller.startHandoff())
        XCTAssertFalse(controller.startHandoff())
        let sheet = try XCTUnwrap(controller.handoff)
        let file = try XCTUnwrap(sheet.files.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        controller.finishHandoff(sheet.id, outcome: .cancelled)
        controller.finishHandoff(sheet.id, outcome: .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(controller.selection.order, [0])
        XCTAssertEqual(events, [.generated(success: true), .copied(.linkOnly), .cancelled(.edit),
                                .handoff(.cancelled), .cancelled(.handoff)])
        XCTAssertTrue(controller.startHandoff())
        let next = try XCTUnwrap(controller.handoff)
        controller.finishHandoff(next.id, outcome: .completed)
        XCTAssertEqual(events.last, .handoff(.completed))
    }

    func testFailedWriteDoesNotOpenSheetOrMarkUserCancellation() async throws {
        let controller = await ready()
        defer { controller.leave(); try? FileManager.default.removeItem(at: root) }
        try Data([1]).write(to: root)
        XCTAssertFalse(controller.startHandoff())
        XCTAssertNil(controller.handoff)
        XCTAssertEqual(events.last, .handoff(.failed))
    }

    func testCancelGenerationCancelsRequestExactlyOnce() async {
        let controller = subject()
        controller.start()
        await eventually { self.api.pendingCount() == 1 }
        controller.cancelGeneration()
        controller.cancelGeneration()
        await eventually { self.api.pendingCount() == 0 }
        XCTAssertEqual(events, [.cancelled(.generate)])
    }

    func testRetryPreservesIdempotencyAfterMalformedSuccess() async {
        let controller = subject()
        defer { controller.leave() }
        api.auto = { _ in TradeFixtures.ok([:]) }
        controller.start()
        await eventually { self.events.count == 1 }
        controller.retry()
        await eventually { self.events.count == 2 }
        XCTAssertEqual(events, [.generated(success: false), .generated(success: false)])
        XCTAssertEqual(api.calls.count, 2)
        XCTAssertEqual(api.calls.first?.idempotencyKey, api.calls.last?.idempotencyKey)
    }

    func testLateCompletionAndCopyDoNotCrossAccounts() async throws {
        let controller = await ready()
        defer { controller.leave(); try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(controller.startHandoff())
        let sheet = try XCTUnwrap(controller.handoff)
        owner = RequestOwnership(account: "user-b", generation: 2, epoch: 0)
        controller.finishHandoff(sheet.id, outcome: .completed)
        XCTAssertFalse(controller.copyToClipboard(fullText: true) { _ in
            XCTFail("账号已变化，不写入剪贴板")
            return true
        })
        XCTAssertEqual(events, [.generated(success: true)])
        XCTAssertFalse(controller.startHandoff())
    }
}

extension ShareInteractionTests {
    func testStopWhileGeneratingCancelsAndPreventsRetry() async {
        let controller = subject()
        controller.start()
        await eventually { self.api.pendingCount() == 1 }
        controller.stopSharing(code: 30141)
        await eventually { self.api.pendingCount() == 0 }
        XCTAssertFalse(api.isValid(0))
        controller.retry()
        XCTAssertEqual(controller.phase, .failed(.refused(code: 30141, reason: nil)))
        XCTAssertEqual(api.calls.count, 1)
        XCTAssertFalse(controller.canAct)
        XCTAssertNil(controller.materials)
        XCTAssertTrue(events.isEmpty)
    }

    func testStopClearsPreviewEditsPromotionalMaterialsAndFiles() async throws {
        let controller = await ready(tpwd: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(controller.startHandoff())
        let file = try XCTUnwrap(controller.handoff?.files.first)
        controller.openPreview(0)
        controller.beginEdit()
        controller.editBuffer = "unfinished"
        controller.stopSharing(code: 30148)
        XCTAssertNil(controller.handoff)
        XCTAssertNil(controller.previewIndex)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(controller.editing)
        XCTAssertTrue(controller.editBuffer.isEmpty)
        XCTAssertTrue(controller.text.isEmpty)
        XCTAssertTrue(controller.code.isEmpty)
        XCTAssertNil(controller.images.data(0))
        XCTAssertNil(controller.recipient)
        XCTAssertFalse(controller.startHandoff())
        XCTAssertFalse(controller.copyToClipboard(fullText: false) { _ in
            XCTFail("仍尝试写剪贴板")
            return true
        })
        XCTAssertEqual(events, [.generated(success: true)])
    }

    func testQueuedGenerationChecksAccessBeforeRequest() async {
        let controller = subject()
        controller.start()
        controller.accessFailure = { .refused(code: 30141, reason: nil) }
        await eventually { controller.phase == .failed(.refused(code: 30141, reason: nil)) }
        controller.retry()
        XCTAssertTrue(api.calls.isEmpty)
        XCTAssertTrue(events.isEmpty)
    }

    func testAccessLossRejectsLateReplyAndRevokesCopyImmediately() async {
        let controller = subject()
        var refused: [Int] = []
        controller.onRefusal = { refused.append($0) }
        controller.start()
        await eventually { self.api.pendingCount() == 1 }
        controller.accessFailure = { .unavailable(code: nil, reason: "stale") }
        api.reply(0, TradeFixtures.fail(30141))
        await eventually { controller.phase == .failed(.unavailable(code: nil, reason: "stale")) }
        XCTAssertTrue(refused.isEmpty)
        XCTAssertTrue(events.isEmpty)
        let active = await ready()
        defer { active.leave() }
        active.accessFailure = { .unavailable(code: nil, reason: "stale") }
        XCTAssertFalse(active.sessionCurrent)
        XCTAssertFalse(active.startHandoff())
        XCTAssertFalse(active.copyToClipboard(fullText: true) { _ in
            XCTFail("失去推广权限不再复制")
            return true
        })
    }

    func testOnlyCurrentServerRefusalReachesProductSession() async {
        let controller = subject()
        var refusals: [Int] = []
        controller.onRefusal = { refusals.append($0) }
        controller.start()
        await eventually { self.api.pendingCount() == 1 }
        api.reply(0, TradeFixtures.fail(30141))
        await eventually { refusals == [30141] }
        XCTAssertEqual(controller.phase, .failed(.refused(code: 30141, reason: nil)))
        XCTAssertEqual(events, [.generated(success: false)])
    }
}
