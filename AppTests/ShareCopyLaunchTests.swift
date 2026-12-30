@testable import Couli
import DesignSystem
import Foundation
@testable import Product
import Trade
import Update
import XCTest

/// 分享页只在处理当前确认的打开动作时给出一次许可。执行端在真正打开应用之前还要核对同一份确认。
@MainActor
final class ShareCopyLaunchTests: MeTestCase {
    private func mounted() async throws -> ShareCopyScene {
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let app = make(update: checker)
        _ = await loadedTab(app)
        let token = "￥本地样例￥"
        let line = "复制 \(token) 打开淘宝"
        let copy: [String: Any] = [
            "default_text": "小样\n\(line)\n以平台为准", "include_default": ["title", "tpwd_line"],
            "parts": ["title": "小样", "tpwd_line": line],
        ]
        script.ok("POST /v1/shares", MeSamples.json([
            "link_id": "local", "share_url": "https://s.example.invalid/local", "tpwd": token, "copy": copy,
        ]))
        return try ShareCopyScene(app: app, checker: checker, directory: MeAppFixture.localDirectory(suiteName))
    }

    private func denied(_ page: ProductSharePageConfig, file: StaticString = #filePath, line: UInt = #line) {
        var calls = 0
        let result = page.performWechatLaunch { _ in
            calls += 1
            return true
        }
        XCTAssertFalse(result, file: file, line: line)
        XCTAssertEqual(calls, 0, "不允许进入安装探测或打开应用的闭包", file: file, line: line)
    }

    private func copy(_ page: ProductSharePageConfig) throws -> ShareCopyReceipt {
        page.copy(fullText: false)
        let receipt = try XCTUnwrap(page.visibleCopy)
        XCTAssertTrue(receipt.offersWechat)
        return receipt
    }

    func testOnlyExplicitTapCanEnterBodyEvenDuringWriteAndBothInstallationChecks() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let board = scene.board
        let launch = page.onOpenWechat
        denied(page)
        board.onWrite = { [weak page] in
            if let page {
                self.denied(page)
            }
        }
        page.wechatStatus = { [weak page] in
            board.statusChecks += 1
            if let page, board.statusChecks <= 2 {
                self.denied(page)
            }
            return .installed
        }
        page.onOpenWechat = { [weak page] in
            guard let page else { return false }
            return page.performWechatLaunch { current in
                XCTAssertTrue(current())
                return launch()
            }
        }
        let receipt = try copy(page)
        denied(page)
        page.openWechat(UUID())
        XCTAssertEqual(board.statusChecks, 1)
        XCTAssertEqual(board.opens, 0)
        XCTAssertEqual(page.visibleCopy?.id, receipt.id)
        page.openWechat(receipt.id)
        page.openWechat(receipt.id)
        denied(page)
        XCTAssertEqual(board.statusChecks, 2)
        XCTAssertEqual(board.opens, 1)
        XCTAssertEqual(board.values, [receipt.text])
        XCTAssertEqual(board.events, [.generated(success: true), .copied(.tpwdOnly)])
        XCTAssertNil(page.copyReceipt)
        XCTAssertNil(page.toast)
    }

    func testCrossPageNestedAndSecondClaimsAreRejectedEvenWhenFirstBodyReturnsFailure() async throws {
        let otherScene = try await mounted()
        defer { otherScene.close() }
        let other = try await otherScene.open()
        let otherReceipt = try copy(other)
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let receipt = try copy(page)
        var entries = 0
        page.onOpenWechat = { [weak page] in
            guard let page else { return false }
            XCTAssertTrue(other.canCopy)
            self.denied(other)
            let result = page.performWechatLaunch { current in
                entries += 1
                XCTAssertTrue(current())
                self.denied(page)
                self.denied(other)
                XCTAssertTrue(current())
                return false
            }
            self.denied(page)
            XCTAssertFalse(result)
            return result
        }
        page.openWechat(receipt.id)
        XCTAssertEqual(entries, 1)
        XCTAssertEqual(page.toast?.text, AppShareTexts().text("share.wechat_open_failed"))
        XCTAssertEqual(other.visibleCopy?.id, otherReceipt.id)
        XCTAssertNil(other.toast)
        let launch = other.onOpenWechat
        other.onOpenWechat = { [weak other] in
            guard let other else { return false }
            return other.performWechatLaunch { $0() && launch() }
        }
        other.openWechat(otherReceipt.id)
        XCTAssertEqual(otherScene.board.opens, 1)
        XCTAssertEqual(scene.board.opens, 0)
    }

    func testInvalidatedBeforeClaimCannotEnterBodyOrPublishFailure() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let receipt = try copy(page)
        var callbacks = 0
        page.onOpenWechat = { [weak page] in
            guard let page else { return false }
            callbacks += 1
            page.invalidateCopy()
            self.denied(page)
            return false
        }
        page.openWechat(receipt.id)
        XCTAssertEqual(callbacks, 1)
        XCTAssertNil(page.copyReceipt)
        XCTAssertNil(page.toast)
        XCTAssertEqual(scene.board.opens, 0)
    }

    func testInvalidationDuringRecheckRevokesCurrentAndOnlyAFreshCopyCanOpen() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let old = try copy(page)
        let launch = page.onOpenWechat
        var entries = 0
        page.onOpenWechat = { [weak page] in
            guard let page else { return false }
            return page.performWechatLaunch { current in
                entries += 1
                XCTAssertTrue(current())
                if entries == 1 {
                    page.invalidateCopy()
                    XCTAssertFalse(current())
                    self.denied(page)
                }
                return current() && launch()
            }
        }
        page.openWechat(old.id)
        XCTAssertEqual(entries, 1)
        XCTAssertTrue(page.canCopy)
        XCTAssertNil(page.copyReceipt)
        XCTAssertNil(page.toast)
        XCTAssertEqual(scene.board.opens, 0)
        denied(page)
        let next = try copy(page)
        XCTAssertNotEqual(old.id, next.id)
        page.openWechat(old.id)
        page.dismissCopy(old.id)
        XCTAssertEqual(page.visibleCopy?.id, next.id)
        XCTAssertNil(page.toast)
        page.openWechat(next.id)
        XCTAssertEqual(entries, 2)
        XCTAssertEqual(scene.board.opens, 1)
        XCTAssertEqual(scene.board.values, [old.text, next.text])
        XCTAssertNil(page.copyReceipt)
        XCTAssertNil(page.toast)
    }

    func testUnclaimedLaunchExpiresWhenCallbackReturns() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let receipt = try copy(page)
        var callbacks = 0
        page.onOpenWechat = {
            callbacks += 1
            return false
        }
        page.openWechat(receipt.id)
        XCTAssertEqual(callbacks, 1)
        let warning = try XCTUnwrap(page.toast)
        denied(page)
        page.openWechat(receipt.id)
        XCTAssertEqual(page.toast, warning)
        XCTAssertEqual(callbacks, 1)
        XCTAssertEqual(scene.board.opens, 0)
    }
}
