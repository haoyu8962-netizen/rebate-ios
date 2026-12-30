import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// A 的路由入参只能用于 A 的这一次进页。连交给网络层的调用也要检查，假服务不会替页面挡掉换号请求。
@MainActor
final class SharePageOwnershipTests: XCTestCase {
    private let session = ShareEditorSession()
    private let other = RequestOwnership(account: "B", generation: 2, epoch: 0)
    private let api = FakeTradeApi()
    private let source = "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5a70"

    private func makePage(
        files: ShareHandoffFiles = .cachesDefault(),
        fetch: @escaping ShareImageStore.Fetch = { _ in Data([1, 2, 3]) }
    ) -> ShareController {
        ShareController(
            request: .init(platform: "jd", productKey: "jd:milk", itemRef: "ref-A", sourceLinkId: source),
            api: api,
            images: ShareImageStore(fetch: fetch, decode: { _ in NSObject() }),
            ownershipNow: { [session] in session.owner },
            files: files
        )
    }

    private var success: ApiResult {
        TradeFixtures.ok([
            "link_id": "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5a90",
            "share_url": "https://example.invalid/only-A", "tpwd": NSNull(), "poster_url": NSNull(),
            "images": [["url": "https://example.invalid/A.jpg"]],
            "copy": [
                "default_text": "title-A\nhttps://example.invalid/only-A\nbasis",
                "parts": ["title": "title-A", "link_line": "https://example.invalid/only-A"],
                "include_default": ["title", "link_line"],
            ],
            "est_promo": ["rebate_min_fen": 101, "rebate_max_fen": 201, "rebate_basis": "normal"],
            "quoted_at": "2026-10-05T09:30:00+08:00",
        ])
    }

    private func assertClosed(_ page: ShareController, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(page.phase, .sessionChanged, file: file, line: line)
        XCTAssertFalse(page.canAct, file: file, line: line)
        XCTAssertNil(page.materials, file: file, line: line)
        XCTAssertNil(page.copy, file: file, line: line)
        XCTAssertEqual(page.text, "", file: file, line: line)
        XCTAssertEqual(page.code, "", file: file, line: line)
        XCTAssertEqual(page.tailLines, [], file: file, line: line)
        XCTAssertFalse(page.editing, file: file, line: line)
        XCTAssertFalse(page.hasDraft, file: file, line: line)
        XCTAssertEqual(page.editBuffer, "", file: file, line: line)
        XCTAssertNil(page.pendingOverwrite, file: file, line: line)
        XCTAssertNil(page.previewIndex, file: file, line: line)
        XCTAssertNil(page.recipientPreview, file: file, line: line)
        XCTAssertNil(page.recipient, file: file, line: line)
        XCTAssertNil(page.handoff, file: file, line: line)
        XCTAssertEqual(page.selection, ShareSelection(count: 0), file: file, line: line)
        XCTAssertTrue(page.images.states.isEmpty, file: file, line: line)
        XCTAssertNil(page.images.image(0), file: file, line: line)
        XCTAssertNil(page.images.data(0), file: file, line: line)
        XCTAssertFalse(page.startHandoff(), file: file, line: line)
    }

    func testOwnerIsPinnedWhenPageReceivesItsParametersBeforeStart() async {
        let page = makePage()
        defer { page.leave() }
        api.auto = { [success] _ in success }
        session.owner = other
        page.start()
        await settle()
        XCTAssertTrue(api.calls.isEmpty, "B 不能用 A 的商品、item_ref 或来源链接发起第一次生成")
        assertClosed(page)
    }

    func testOwnerChangesBetweenSchedulingAndSendingTheRequest() async {
        let page = makePage()
        defer { page.leave() }
        api.auto = { [success] _ in success }
        page.start()
        session.owner = other
        await settle()
        XCTAssertTrue(api.calls.isEmpty, "Task 真正进入网络层之前也要核对页面账号")
        assertClosed(page)
    }

    func testLeavingInTheSameTurnAsStartSendsNothing() async {
        api.auto = { [success] _ in success }
        let page = makePage()
        page.start()
        page.leave()
        page.start()
        page.retry()
        await settle()
        XCTAssertTrue(api.calls.isEmpty, "出栈时尚未执行的 Task 不得新建分享记录")
        XCTAssertNil(page.materials)
        XCTAssertNil(page.recipient)
    }

    func testLeavingInTheSameTurnAsRetrySendsNothingElse() async {
        api.auto = { _ in TradeFixtures.fail(50303) }
        let page = makePage()
        page.start()
        await eventually { page.phase != .generating }
        XCTAssertEqual(page.phase, .failed(.unavailable(code: 50303, reason: nil)))
        page.retry()
        page.leave()
        await settle()
        XCTAssertEqual(api.calls.count, 1)
        XCTAssertNil(page.materials)
    }

    func testOwnerNotificationInvalidatesAnInFlightGenerationBeforeItAnswers() async throws {
        let page = makePage()
        defer { page.leave() }
        let original = session.owner
        page.start()
        await eventually { self.api.pendingCount() == 1 }
        let index = try XCTUnwrap(api.index(of: ShareOperations.createShare))
        XCTAssertEqual(api.expected(ShareOperations.createShare), [original])
        XCTAssertTrue(api.isValid(index))
        session.owner = other
        page.checkEditorOwner()
        XCTAssertFalse(api.isValid(index), "换号要当场作废请求，不能等回包后再处理")
        assertClosed(page)
        api.reply(index, success)
        await settle()
        page.retry()
        await settle()
        XCTAssertEqual(api.calls.count, 1)
        assertClosed(page)
    }

    func testLateResponseBeforeSessionNotificationCannotOfferRetryUnderB() async throws {
        let page = makePage()
        defer { page.leave() }
        let original = session.owner
        page.start()
        await eventually { self.api.pendingCount() == 1 }
        let index = try XCTUnwrap(api.index(of: ShareOperations.createShare))
        session.owner = other
        api.reply(index, success)
        await eventually { page.phase != .generating }
        assertClosed(page)
        page.retry()
        page.start()
        await settle()
        XCTAssertEqual(api.expected(ShareOperations.createShare), [original])
        XCTAssertEqual(api.calls.count, 1)
        assertClosed(page)
    }

    func testRetryItselfChecksOwnerAfterFailureEvenWithoutSessionNotification() async throws {
        let original = session.owner
        for failure in [TradeFixtures.fail(50303), TradeFixtures.fail(30121)] {
            let page = makePage()
            defer { page.leave() }
            let before = api.calls.count
            api.auto = { _ in failure }
            page.start()
            await eventually { page.phase != .generating }
            guard case .failed = page.phase else { return XCTFail("前提是 A 生成失败") }
            let first = try XCTUnwrap(api.calls.last)
            XCTAssertEqual(TradeFixtures.body(first) as? [String: String], [
                "platform": "jd", "product_key": "jd:milk", "item_ref": "ref-A", "source_link_id": source,
            ])
            session.owner = other
            page.retry()
            await settle()
            XCTAssertEqual(api.calls.count, before + 1, "原键重试和换键重试都不能替 B 发 A 的参数")
            assertClosed(page)
            session.owner = original
            page.retry()
            await settle()
            XCTAssertEqual(api.calls.count, before + 1, "旧页面一经作废不可复活")
            assertClosed(page)
        }
    }

    func testFailureScreenAlsoClosesOnReloginOrPrivacyEpochChange() async {
        let original = session.owner
        api.auto = { _ in TradeFixtures.fail(50303) }
        for changed in [
            RequestOwnership(account: "A", generation: 2, epoch: 0),
            RequestOwnership(account: "A", generation: 1, epoch: 1),
            RequestOwnership(account: nil, generation: 2, epoch: 0),
        ] {
            session.owner = original
            let page = makePage()
            defer { page.leave() }
            page.start()
            await eventually { page.phase != .generating }
            XCTAssertEqual(page.phase, .failed(.unavailable(code: 50303, reason: nil)))
            let count = api.calls.count
            session.owner = changed
            page.checkEditorOwner()
            assertClosed(page)
            page.retry()
            await settle()
            XCTAssertEqual(api.calls.count, count)
        }
    }

    func testEditorBindingCannotReadOrReplaceOldDraftBeforeNotification() async {
        api.auto = { [success] _ in success }
        let page = makePage()
        defer { page.leave() }
        page.start()
        await eventually { page.phase == .ready && page.images.isLoaded(0) }
        page.beginEdit()
        page.editBuffer = "private-A"
        XCTAssertEqual(page.editBuffer, "private-A")
        session.owner = other
        XCTAssertEqual(page.editBuffer, "", "换号后的第一帧不可读旧草稿")
        XCTAssertEqual(page.text, "")
        XCTAssertEqual(page.code, "")
        XCTAssertEqual(page.tailLines, [])
        page.editBuffer = "stale callback"
        XCTAssertEqual(page.editBuffer, "")
        page.checkEditorOwner()
        page.finishEdit()
        page.beginEdit()
        assertClosed(page)
    }
}

// MARK: - 素材加载与系统交接

extension SharePageOwnershipTests {
    func testChangingOwnerRemovesPendingHandoffFilesAndIgnoresLateCompletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        api.auto = { [success] _ in success }
        let page = makePage(files: ShareHandoffFiles(root: root))
        defer { page.leave() }
        page.start()
        await eventually { page.phase == .ready && page.images.isLoaded(0) }
        page.beginEdit()
        page.editBuffer = "confirmed-A"
        page.finishEdit()
        XCTAssertTrue(page.startHandoff())
        let transfer = try XCTUnwrap(page.handoff)
        XCTAssertEqual(transfer.text, "confirmed-A\nhttps://example.invalid/only-A\nbasis")
        XCTAssertEqual(transfer.files.count, 1)
        let url = try XCTUnwrap(transfer.files.first)
        XCTAssertEqual(try Data(contentsOf: url), Data([1, 2, 3]))
        session.owner = other
        page.checkEditorOwner()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        page.finishHandoff(transfer.id, outcome: .completed)
        XCTAssertNil(page.lastHandoffOutcome)
        assertClosed(page)
        XCTAssertEqual(api.calls.count, 1)
    }

    func testFailedImageCannotBeRetriedByTheNextAccountBeforeNotification() async {
        let downloads = FailedShareDownloads()
        api.auto = { [success] _ in success }
        let page = makePage { url in await downloads.fetch(url) }
        defer { page.leave() }
        page.start()
        await eventually { page.phase == .ready && page.images.state(0) == .failed }
        XCTAssertEqual(downloads.urls, ["https://example.invalid/A.jpg"])
        page.images.retry(0)
        await eventually { downloads.urls.count == 2 && page.images.state(0) == .failed }
        session.owner = other
        page.images.retry(0)
        await settle()
        XCTAssertEqual(downloads.urls.count, 2, "B 不得重新请求 A 的带归属素材地址")
        page.checkEditorOwner()
        assertClosed(page)
    }

    func testImageCompletingBeforeSessionNotificationCannotPopulateTheNewAccount() async {
        let download = PausedShareDownload()
        api.auto = { [success] _ in success }
        let page = makePage { _ in await download.fetch() }
        defer { page.leave() }
        page.start()
        await eventually { page.phase == .ready && download.pending != nil }
        XCTAssertTrue(page.selection.isEmpty)
        page.beginEdit()
        page.editBuffer = "paused-A"
        page.pauseEdit()
        session.owner = other
        download.finish()
        await settle()
        XCTAssertNil(page.images.data(0), "图到达时归属已变，不能等到用户下一次点击才清理")
        XCTAssertNil(page.images.image(0))
        XCTAssertTrue(page.selection.isEmpty)
        assertClosed(page)
        XCTAssertEqual(download.count, 1)
    }

    func testDelayedImageAfterSwitchCannotRestorePausedDraftPreviewOrSelection() async {
        let download = PausedShareDownload()
        api.auto = { [success] _ in success }
        let page = makePage { _ in await download.fetch() }
        defer { page.leave() }
        page.start()
        await eventually { page.phase == .ready && download.pending != nil }
        page.beginEdit()
        page.editBuffer = "paused-A"
        page.pauseEdit()
        page.requestToggle(.title)
        XCTAssertTrue(page.hasDraft)
        XCTAssertEqual(page.pendingOverwrite, .title)
        session.owner = other
        page.checkEditorOwner()
        download.finish()
        page.confirmOverwrite()
        page.images.retry(0)
        page.selectAll()
        await settle()
        assertClosed(page)
        XCTAssertEqual(download.count, 1)
        XCTAssertEqual(api.calls.count, 1)
    }
}

@MainActor
private final class FailedShareDownloads {
    private(set) var urls: [String] = []

    func fetch(_ url: URL) -> Data {
        urls.append(url.absoluteString)
        return Data()
    }
}

/// 故意在取消后仍交回字节，覆盖网络已完成但主线程尚未接收的情况。
@MainActor
private final class PausedShareDownload {
    var pending: CheckedContinuation<Data, Never>?
    private(set) var count = 0

    func fetch() async -> Data {
        count += 1
        return await withCheckedContinuation { pending = $0 }
    }

    func finish() {
        pending?.resume(returning: Data([7, 8, 9]))
        pending = nil
    }
}
