@testable import Couli
import Foundation
@testable import Product
import Router
import Trade
import UIKit
import Update
import XCTest

/// F-SHARE-08/10。两次绘制之间，冲突操作可能已开始又结束。期间不读取确认状态，也不代替页面作废旧确认。
@MainActor
final class ShareCopyLifetimeTests: MeTestCase {
    private func mounted(image: Bool = false) async throws -> ShareCopyScene {
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let app = make(update: checker)
        _ = await loadedTab(app)
        let scene = try ShareCopyScene(app: app, checker: checker, directory: MeAppFixture.localDirectory(suiteName))
        let token = "￥本地样例￥"
        let line = "复制 \(token) 打开淘宝"
        let copy: [String: Any] = [
            "default_text": "小样\n\(line)\n以平台为准", "include_default": ["title", "tpwd_line"],
            "parts": ["title": "小样", "tpwd_line": line],
        ]
        var data: [String: Any] = [
            "link_id": "local", "share_url": "https://s.example.invalid/local", "tpwd": token, "copy": copy,
        ]
        if image {
            let bytes = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { _ in }
            scene.share.fetchImage = { _ in bytes }
            data["images"] = [["url": "https://s.example.invalid/local.png"]]
        }
        script.ok("POST /v1/shares", MeSamples.json(data))
        return scene
    }

    private func openWithImage(_ scene: ShareCopyScene) async throws -> ProductSharePageConfig {
        let page = try await scene.open()
        let controller = page.controller
        await waitUntil("内存图片未完成解码") { controller.images.state(0) != .loading }
        XCTAssertTrue(controller.images.isLoaded(0))
        XCTAssertEqual(controller.selection.order, [0])
        return page
    }

    private func issue(_ page: ProductSharePageConfig) throws -> ShareCopyReceipt {
        page.copy(fullText: true)
        let receipt = try XCTUnwrap(page.visibleCopy)
        XCTAssertTrue(receipt.offersWechat)
        return receipt
    }

    /// 原文和操作条件都已经恢复。先交付旧按钮回调，确认它不再查安装状态或拉起应用，再以新的主动复制为对照。
    private func assertRetired(_ old: ShareCopyReceipt, page: ProductSharePageConfig, scene: ShareCopyScene,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let board = scene.board
        XCTAssertEqual(page.controller.text, old.text, file: file, line: line)
        page.openWechat(old.id)
        XCTAssertEqual(board.opens, 0, file: file, line: line)
        XCTAssertEqual(board.statusChecks, 1, file: file, line: line)
        XCTAssertEqual(board.values, [old.text], file: file, line: line)
        XCTAssertTrue(page.canCopy, file: file, line: line)
        let fresh = try issue(page)
        XCTAssertNotEqual(fresh.id, old.id, file: file, line: line)
        page.openWechat(fresh.id)
        XCTAssertEqual(board.opens, 1, file: file, line: line)
        XCTAssertEqual(board.values, [old.text, old.text], file: file, line: line)
    }

    func testBeginThenCancelEditRetiresUnclickedConfirmation() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let old = try issue(page)
        page.controller.beginEdit()
        XCTAssertTrue(page.controller.editing)
        page.controller.editBuffer = "尚未提交"
        page.controller.cancelEdit()
        XCTAssertFalse(page.controller.editing)
        try assertRetired(old, page: page, scene: scene)
    }

    func testTogglingTitleBackToSameTextDoesNotReviveOldConfirmation() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let old = try issue(page)
        page.controller.requestToggle(.title)
        XCTAssertNotEqual(page.controller.text, old.text)
        page.controller.requestToggle(.title)
        try assertRetired(old, page: page, scene: scene)
    }

    func testCancellingOverwriteKeepsEditedTextButRetiresOldConfirmation() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let controller = page.controller
        controller.beginEdit()
        controller.editBuffer = "手动文案"
        controller.finishEdit()
        let old = try issue(page)
        controller.requestToggle(.title)
        XCTAssertEqual(controller.pendingOverwrite, .title)
        controller.cancelOverwrite()
        XCTAssertNil(controller.pendingOverwrite)
        try assertRetired(old, page: page, scene: scene)
    }

    func testOpeningAndClosingImagePreviewRetiresOldConfirmation() async throws {
        let scene = try await mounted(image: true)
        defer { scene.close() }
        let page = try await openWithImage(scene)
        let old = try issue(page)
        page.controller.openPreview(0)
        XCTAssertEqual(page.controller.previewIndex, 0)
        page.controller.closePreview()
        XCTAssertNil(page.controller.previewIndex)
        try assertRetired(old, page: page, scene: scene)
    }

    func testCancellingTextOnlySystemHandoffDoesNotRevivePreviousCopy() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let old = try issue(page)
        let controller = page.controller
        XCTAssertTrue(controller.selection.isEmpty)
        XCTAssertTrue(controller.startHandoff())
        let handoff = try XCTUnwrap(controller.handoff)
        XCTAssertTrue(handoff.files.isEmpty)
        controller.finishHandoff(handoff.id, outcome: .cancelled)
        XCTAssertNil(controller.handoff)
        try assertRetired(old, page: page, scene: scene)
    }

    func testCompletedAlbumSaveRetiresEarlierConfirmationWithoutAViewUpdate() async throws {
        let scene = try await mounted(image: true)
        defer { scene.close() }
        let page = try await openWithImage(scene)
        let controller = page.controller
        let album = controller.album
        let bytes = try XCTUnwrap(controller.images.data(0))
        let old = try issue(page)
        var result: String?
        album.save = { images, valid in
            XCTAssertTrue(valid())
            XCTAssertEqual(images, [bytes])
            return ShareImageReport([.saved])
        }
        album.start([bytes], single: false, isCurrent: { controller.sessionCurrent }, notify: { key, _ in
            result = key
        })
        XCTAssertTrue(album.saving)
        await waitUntil("等待本地相册替身完成") { !album.saving }
        XCTAssertEqual(result, "share.saved")
        try assertRetired(old, page: page, scene: scene)
    }

    func testTemporaryHelpRouteRetiresOldConfirmationWithoutDestroyingSharePage() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let origin = try XCTUnwrap(scene.app.router.path.last)
        let old = try issue(page)
        let result = scene.router.open(RouteRequest(route: "Help", from: .push))
        XCTAssertEqual(result.kind, .open)
        XCTAssertEqual(scene.app.router.path.last?.route, "Help")
        XCTAssertTrue(scene.app.router.path.contains(where: { $0.id == origin.id }))
        scene.router.path.removeLast()
        XCTAssertEqual(scene.app.router.path.last?.id, origin.id)
        XCTAssertTrue(page.controller.sessionCurrent)
        try assertRetired(old, page: page, scene: scene)
    }
}
