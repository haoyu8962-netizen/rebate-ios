import ClientCore
import Clipboard
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import Privacy
@testable import Product
import Router
import Trade
import Update
import XCTest

@MainActor
final class AppShareCopyWiringTests: MeTestCase {
    private let token = "￥样例￥"

    private func mounted() async throws -> ShareCopyScene {
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let app = make(update: checker)
        _ = await loadedTab(app)
        XCTAssertTrue(app.me.canPromote)
        let line = "复制 \(token) 打开淘宝"
        let copy: [String: Any] = [
            "default_text": "小样\n\(line)\n以平台为准", "include_default": ["title", "tpwd_line"],
            "parts": ["title": "小样", "tpwd_line": line],
        ]
        script.ok("POST /v1/shares", MeSamples.json([
            "link_id": "generated", "share_url": "https://s.example.invalid/generated",
            "tpwd": token, "copy": copy,
        ]))
        return try ShareCopyScene(app: app, checker: checker, directory: MeAppFixture.localDirectory(suiteName))
    }

    func testClipboardLedgerMustSucceedBeforeOneWriteAndWechatProbe() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let board = scene.board
        scene.app.ledgerStore.failWrites = true
        page.copy(fullText: false)
        XCTAssertTrue(board.values.isEmpty)
        XCTAssertEqual(board.statusChecks, 0)
        XCTAssertNil(page.copyReceipt)
        XCTAssertEqual(page.toast?.text, AppShareTexts().text("share.copy.failed"))
        XCTAssertEqual(board.events, [.generated(success: true)])
        scene.app.ledgerStore.failWrites = false
        board.onWrite = { [weak page, weak clipboard = scene.clipboard] in
            XCTAssertTrue(clipboard?.ledger.contains(self.token) == true)
            XCTAssertNil(page?.visibleCopy)
            page?.copy(fullText: true)
        }
        page.copy(fullText: false)
        XCTAssertNil(page.toast)
        XCTAssertEqual(page.visibleCopy?.text, token)
        XCTAssertEqual(board.values, [token])
        XCTAssertTrue(scene.clipboard.ledger.containsChangeCount(1))
        XCTAssertEqual(board.statusChecks, 1)
        XCTAssertEqual(board.opens, 0)
        XCTAssertEqual(board.events, [.generated(success: true), .copied(.tpwdOnly)])
        XCTAssertEqual(requests("POST", "/v1/shares").count, 1)
    }

    func testBackDuringWriterDoesNotProbeOrShowContentAfterReturningToSameProduct() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        scene.board.onWrite = { [weak page] in page?.onBack() }
        page.copy(fullText: false)
        XCTAssertFalse(page.controller.sessionCurrent)
        XCTAssertNil(page.copyReceipt)
        XCTAssertNil(page.toast)
        XCTAssertEqual(scene.board.statusChecks, 0)
        scene.board.onWrite = nil
        let next = try await scene.open()
        next.copy(fullText: false)
        let receipt = try XCTUnwrap(next.visibleCopy)
        page.copy(fullText: true)
        page.openWechat(receipt.id)
        XCTAssertEqual(next.visibleCopy?.id, receipt.id)
        XCTAssertEqual(scene.board.values, [token, token])
        XCTAssertEqual(scene.board.opens, 0)
        XCTAssertEqual(requests("POST", "/v1/shares").count, 2)
    }

    func testBackClearsCopyFailureButInvalidationDoesNotClearNewAlbumFeedback() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        scene.app.ledgerStore.failWrites = true
        page.copy(fullText: true)
        XCTAssertEqual(page.toast?.text, AppShareTexts().text("share.copy.failed"))
        page.onBack()
        XCTAssertNil(page.toast)
        let next = try await scene.open()
        next.copy(fullText: false)
        XCTAssertEqual(next.toast?.text, AppShareTexts().text("share.copy.failed"))
        let album = CouliToastMessage("相册结果")
        next.toast = album
        next.invalidateCopy()
        XCTAssertEqual(next.toast, album)
    }

    func testOpenFailureCannotSurvivePrivacyLossAndReconsent() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        page.copy(fullText: false)
        let receipt = try XCTUnwrap(page.visibleCopy)
        page.onOpenWechat = { false }
        page.openWechat(receipt.id)
        XCTAssertEqual(page.toast?.text, AppShareTexts().text("share.wechat_open_failed"))
        let privacy = scene.app.routing.privacy
        privacy.declineRenewal()
        XCTAssertEqual(privacy.routerPrivacy, .basicMode)
        XCTAssertFalse(page.canCopy)
        XCTAssertTrue(scene.app.router.path.isEmpty)
        XCTAssertNil(page.toast)
        privacy.requestFullFunction()
        privacy.agree()
        XCTAssertEqual(privacy.routerPrivacy, .consented)
        page.copy(fullText: true)
        XCTAssertNil(page.toast)
        XCTAssertNil(page.copyReceipt)
        XCTAssertEqual(scene.board.values, [token])
    }

    func testRecheckSuccessCannotRestoreOldReceiptEvenWithoutInterveningUIRead() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        page.copy(fullText: false)
        let old = try XCTUnwrap(page.visibleCopy)
        scene.recheck()
        scene.checker.deliver(.success(UpdateFixtures.ok))
        XCTAssertTrue(page.canCopy)
        XCTAssertNil(page.visibleCopy)
        page.openWechat(old.id)
        XCTAssertEqual(scene.board.opens, 0)
        page.copy(fullText: false)
        let fresh = try XCTUnwrap(page.visibleCopy)
        XCTAssertNotEqual(fresh.id, old.id)
        page.openWechat(fresh.id)
        XCTAssertEqual(scene.board.opens, 1)
        XCTAssertEqual(scene.board.values, [token, token])
    }

    func testRecheckFailureDoesNotUseCachedOKOrReviveOldReceiptWhenNextCheckPasses() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        page.copy(fullText: false)
        let old = try XCTUnwrap(page.visibleCopy)
        scene.recheck()
        XCTAssertFalse(page.canCopy)
        XCTAssertNil(page.visibleCopy)
        scene.checker.deliver(.failure)
        XCTAssertEqual(scene.app.routing.guardState.update, .unknown)
        XCTAssertEqual(scene.app.update.ui.status, .ok)
        XCTAssertFalse(page.canCopy)
        XCTAssertNil(page.visibleCopy)
        scene.checker.outcome = .success(UpdateFixtures.ok)
        scene.app.routing.sceneEnteredBackground()
        scene.app.routing.sceneBecameActive()
        XCTAssertTrue(page.canCopy)
        XCTAssertNil(page.visibleCopy)
        page.openWechat(old.id)
        XCTAssertEqual(scene.board.opens, 0)
        XCTAssertEqual(scene.board.statusChecks, 1)
        XCTAssertEqual(scene.board.values, [token])
    }

    func testFailedOpenWarningIsRetiredByRecheckWithoutClearingAlbumResult() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        page.copy(fullText: false)
        let old = try XCTUnwrap(page.visibleCopy)
        page.onOpenWechat = { false }
        page.openWechat(old.id)
        XCTAssertEqual(page.toast?.text, AppShareTexts().text("share.wechat_open_failed"))
        scene.recheck()
        XCTAssertNil(page.toast)
        scene.checker.deliver(.success(UpdateFixtures.ok))
        XCTAssertNil(page.toast)
        let album = CouliToastMessage("相册结果")
        page.toast = album
        page.dismissCopy(old.id)
        XCTAssertEqual(page.toast, album)
    }
}

extension AppShareCopyWiringTests {
    func testRecheckStartsAndFinishesInsideWriterCannotPublishTheOldWrite() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        scene.board.onWrite = { [weak scene] in
            scene?.recheck()
            scene?.checker.deliver(.success(UpdateFixtures.ok))
        }
        page.copy(fullText: false)
        XCTAssertTrue(page.canCopy)
        XCTAssertNil(page.visibleCopy)
        XCTAssertNil(page.toast)
        XCTAssertEqual(scene.board.values, [token])
        XCTAssertEqual(scene.board.statusChecks, 0)
        XCTAssertEqual(scene.board.events, [.generated(success: true), .copied(.tpwdOnly)])
    }

    func testStatusProbeCannotOpenAfterRouteRemovalOrOverrideFreshCopy() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        page.copy(fullText: false)
        let receipt = try XCTUnwrap(page.visibleCopy)
        page.wechatStatus = { [weak page] in
            page?.copy(fullText: true)
            page?.onBack()
            return .installed
        }
        page.openWechat(receipt.id)
        XCTAssertFalse(page.controller.sessionCurrent)
        XCTAssertNil(page.copyReceipt)
        XCTAssertNil(page.toast)
        XCTAssertEqual(scene.board.opens, 0)
        XCTAssertEqual(scene.board.values, [token])
        let next = try await scene.open()
        next.copy(fullText: false)
        let fresh = try XCTUnwrap(next.visibleCopy)
        page.dismissCopy(receipt.id)
        page.openWechat(receipt.id)
        XCTAssertEqual(next.visibleCopy?.id, fresh.id)
        XCTAssertEqual(scene.board.values, [token, token])
    }

    func testSameIDReentryFromInstallationProbeAndOpenOnlyConsumesOnce() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        page.copy(fullText: false)
        let receipt = try XCTUnwrap(page.visibleCopy)
        let board = scene.board
        page.wechatStatus = { [weak page] in
            board.statusChecks += 1
            if board.statusChecks == 2 {
                page?.openWechat(receipt.id)
                page?.copy(fullText: true)
            }
            return .installed
        }
        page.onOpenWechat = { [weak page] in
            board.opens += 1
            if board.opens == 1 {
                page?.openWechat(receipt.id)
                page?.copy(fullText: true)
            }
            return true
        }
        page.openWechat(receipt.id)
        page.dismissCopy(receipt.id)
        page.openWechat(receipt.id)
        XCTAssertNil(page.copyReceipt)
        XCTAssertNil(page.toast)
        XCTAssertEqual(board.opens, 1)
        XCTAssertEqual(board.statusChecks, 2)
        XCTAssertEqual(board.values, [token])
        XCTAssertEqual(board.events, [.generated(success: true), .copied(.tpwdOnly)])
    }

    func testDismissalDuringStatusRecheckCannotOpenOrWarnForCancelledID() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        page.copy(fullText: false)
        let receipt = try XCTUnwrap(page.visibleCopy)
        page.wechatStatus = { [weak page] in
            page?.dismissCopy(receipt.id)
            return .installed
        }
        page.openWechat(receipt.id)
        page.openWechat(receipt.id)
        XCTAssertNil(page.copyReceipt)
        XCTAssertNil(page.toast)
        XCTAssertEqual(scene.board.opens, 0)
        XCTAssertEqual(scene.board.values, [token])
    }

    func testSameAccountNewSessionDuringStatusProbeCannotInheritWrite() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let app = scene.app
        let before = app.client.sessionGeneration
        page.wechatStatus = {
            do {
                try app.switchAccount(to: "user-a")
            } catch {
                XCTFail("切换会话失败 \(error)")
            }
            return .installed
        }
        page.copy(fullText: false)
        XCTAssertNotEqual(before, app.client.sessionGeneration)
        XCTAssertFalse(page.canCopy)
        XCTAssertNil(page.copyReceipt)
        XCTAssertNil(page.toast)
        XCTAssertEqual(scene.board.values, [token])
        XCTAssertEqual(scene.board.opens, 0)
    }

    func testDifferentAccountCannotSeePreviousOpenErrorOrRetry() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        page.copy(fullText: false)
        let old = try XCTUnwrap(page.visibleCopy)
        page.onOpenWechat = { false }
        page.openWechat(old.id)
        XCTAssertEqual(page.toast?.text, AppShareTexts().text("share.wechat_open_failed"))
        try scene.app.switchAccount(to: "user-b")
        XCTAssertFalse(page.canCopy)
        XCTAssertNil(page.toast)
        page.openWechat(old.id)
        page.copy(fullText: false)
        XCTAssertNil(page.visibleCopy)
        XCTAssertEqual(scene.board.values, [token])
        XCTAssertEqual(scene.board.statusChecks, 2)
    }

    func testAlbumSaveDisablesCopyUntilItsLocalCompletion() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let album = page.controller.album
        var saved = 0
        album.save = { images, valid in
            XCTAssertTrue(valid())
            saved += images.count
            return ShareImageReport([.saved])
        }
        album.start([Data([1])], single: true, isCurrent: { true }, notify: { _, _ in })
        XCTAssertTrue(album.saving)
        XCTAssertFalse(page.canCopy)
        page.copy(fullText: false)
        XCTAssertTrue(scene.board.values.isEmpty)
        XCTAssertEqual(scene.board.statusChecks, 0)
        await waitUntil("内存保存未完成") { !album.saving }
        XCTAssertEqual(saved, 1)
        XCTAssertTrue(page.canCopy)
        page.copy(fullText: false)
        XCTAssertEqual(page.visibleCopy?.text, token)
        XCTAssertEqual(scene.board.values, [token])
        XCTAssertEqual(scene.board.statusChecks, 1)
    }
}

extension AppShareCopyWiringTests {
    func testForceUpdateReplacesSharePageBeforeOldCallbackCanRun() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        page.copy(fullText: false)
        let old = try XCTUnwrap(page.visibleCopy)
        scene.recheck()
        scene.checker.deliver(.success(UpdateFixtures.force))
        XCTAssertEqual(scene.app.router.path.first?.route, RoutePolicy.forceUpdate)
        XCTAssertFalse(page.controller.sessionCurrent)
        XCTAssertFalse(page.canCopy)
        XCTAssertNil(page.copyReceipt)
        page.openWechat(old.id)
        page.copy(fullText: true)
        XCTAssertEqual(scene.board.opens, 0)
        XCTAssertEqual(scene.board.statusChecks, 1)
        XCTAssertEqual(scene.board.values, [token])
    }
}
