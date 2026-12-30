@testable import Couli
import DesignSystem
import ProductSearch
import Search
import SwiftUI
import UIKit
import XCTest

/// app-search §6 V-3。旧错误已读完后才打开半屏，分清放弃草稿与提交后新错误的归属。
extension SearchStableFilterRowTests {
    func testAX5ClosingPriceOnAnAlreadyAnnouncedErrorRestoresPriceFocus() async throws {
        let host = try await open(.accessibility5)
        defer { host.close() }
        try await reopenPriceOnFinishedError(host)
        let modal = try XCTUnwrap(host.canvas.window.rootViewController?.presentedViewController)
        let label = host.page.texts.text(SearchKeys.sheetClose)
        let close = A11yTree.elements(modal.view).filter { $0.isButton && $0.label == label }
        XCTAssertEqual(close.count, 1, A11yTree.dump(A11yTree.elements(modal.view)))
        let button = try XCTUnwrap(close.first)
        XCTAssertFalse(button.traits.contains(.notEnabled))
        XCTAssertTrue(A11yTree.activate(button))
        try await verifyUnchangedErrorAfterClosing(host)
    }

    func testAX3EscapingPriceOnAnAlreadyAnnouncedErrorRestoresPriceFocus() async throws {
        let host = try await open(.accessibility3)
        defer { host.close() }
        try await reopenPriceOnFinishedError(host)
        let field = try XCTUnwrap(A11yTree.node("search.price.min", in: host.canvas.root))
        XCTAssertTrue(A11yTree.escape(from: field.object))
        try await verifyUnchangedErrorAfterClosing(host)
    }

    /// 模拟系统交互式下滑完成通知。手势本身仍由 SearchFilterControlsTests 的原生拖动覆盖。
    func testSystemDismissalOfPriceOnAnAlreadyAnnouncedErrorRestoresPriceFocus() async throws {
        let host = try await open(.large)
        defer { host.close() }
        try await reopenPriceOnFinishedError(host)
        let modal = try XCTUnwrap(host.canvas.window.rootViewController?.presentedViewController)
        let presentation = try XCTUnwrap(modal.presentationController)
        let delegate = try XCTUnwrap(presentation.delegate)
        XCTAssertFalse(modal.isModalInPresentation)
        XCTAssertTrue(delegate.presentationControllerShouldDismiss?(presentation) ?? true)
        delegate.presentationControllerWillDismiss?(presentation)
        modal.dismiss(animated: false)
        delegate.presentationControllerDidDismiss?(presentation)
        try await verifyUnchangedErrorAfterClosing(host)
    }

    func testAX5ConfirmingPriceOnAnOldErrorStillLetsTheNewFailureTakePriority() async throws {
        let host = try await open(.accessibility5)
        defer { host.close() }
        try await reopenPriceOnFinishedError(host)
        let round = host.snapshot.queryRound
        let shown = try XCTUnwrap(host.snapshot.shownSeq)
        let confirm = try XCTUnwrap(A11yTree.node("search.price.confirm", in: host.canvas.root))
        XCTAssertTrue(A11yTree.activate(confirm))
        let waiting = await host.canvas.wait { _ in
            guard let request = host.requests.last, host.requests.count == 3 else { return false }
            return host.snapshot.phase == .loading && WalletStubProtocol.heldIds.contains(request.id)
        }
        XCTAssertTrue(waiting)
        let current = try XCTUnwrap(host.requests.last)
        XCTAssertEqual(host.requests.count, 3)
        XCTAssertEqual(host.snapshot.queryRound, round + 1)
        XCTAssertTrue(current.query.contains("price_min_fen=5000"))
        XCTAssertTrue(current.query.contains("price_max_fen=10000"))
        host.probes.clearFocus()
        A11yPostTap.clear()
        WalletStubProtocol.release(current.id, with: .envelope(code: 50401, data: "{}", headers: [:]))
        try await finishPriceFailure(host, count: 3)
        XCTAssertNotEqual(host.snapshot.shownSeq, shown)
        XCTAssertEqual(host.snapshot.priceMinFen, 5000)
        XCTAssertEqual(host.snapshot.priceMaxFen, 10000)
        XCTAssertFalse(host.probes.focused.contains(SearchStableFilterHost.price), "新错页完成播报后不能再还焦价格")
        let retry = try enabledRetryOnPriceError(host)
        script.on("GET " + SearchStableFilterHost.path, SearchStableFilterHost.reply(content: true))
        XCTAssertTrue(A11yTree.activate(retry))
        try await host.settle(.content, count: 4)
        XCTAssertEqual(host.requests.last?.query, current.query)
    }

    private func reopenPriceOnFinishedError(_ host: SearchStableFilterHost) async throws {
        A11yAudit.installTap(self, voiceOver: true)
        let held = try await host.applyPrice()
        A11yPostTap.clear()
        WalletStubProtocol.release(held, with: .envelope(code: 50401, data: "{}", headers: [:]))
        try await finishPriceFailure(host, count: 2)
        _ = try enabledRetryOnPriceError(host)
        let price = try host.button(SearchStableFilterHost.price)
        XCTAssertTrue(price.traits.contains(.selected))
        XCTAssertTrue(A11yTree.activate(price))
        let ready = await host.canvas.wait { nodes in
            host.page.showsPriceSheet && host.page.priceDraftMin == "20" && host.page.priceDraftMax == "50"
                && nodes.contains { $0.id == "search.price.confirm" }
        }
        XCTAssertTrue(ready, A11yTree.dump(A11yTree.nodes(host.canvas.root)))
        let other = try XCTUnwrap(A11yTree.node("search.price.preset.50_100", in: host.canvas.root))
        XCTAssertTrue(A11yTree.activate(other))
        let changed = await host.canvas.wait { _ in
            host.page.priceDraftMin == "50" && host.page.priceDraftMax == "100"
        }
        XCTAssertTrue(changed)
        XCTAssertEqual(host.snapshot.priceMinFen, 2000)
        XCTAssertEqual(host.snapshot.priceMaxFen, 5000)
        XCTAssertEqual(host.requests.count, 2)
        host.probes.clearFocus()
        A11yPostTap.clear()
    }

    private func finishPriceFailure(_ host: SearchStableFilterHost, count: Int) async throws {
        try await host.settle(.error, count: count)
        XCTAssertFalse(host.snapshot.blocked)
        let failure = try XCTUnwrap(host.snapshot.error)
        let text = SearchErrorText.text(failure, texts: host.page.texts, currentPlatform: host.snapshot.platform)
        XCTAssertFalse(text.isEmpty)
        let post = await A11yAudit.waitAnnouncement(containing: text)
        XCTAssertEqual(post?.queued, false)
        A11yAudit.finishAnnouncement(try XCTUnwrap(post?.text))
        await host.canvas.pump()
        XCTAssertEqual(A11yPostTap.announcements.filter { $0.text?.contains(text) == true }.count, 1)
    }

    private func enabledRetryOnPriceError(_ host: SearchStableFilterHost) throws -> A11yNode {
        let label = host.page.texts.text(SearchKeys.retry)
        let buttons = A11yTree.elements(host.canvas.root).filter { $0.isButton && $0.label == label }
        XCTAssertEqual(buttons.count, 1)
        let retry = try XCTUnwrap(buttons.first)
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        XCTAssertTrue(host.canvas.window.bounds.intersects(retry.frame))
        return retry
    }

    private func verifyUnchangedErrorAfterClosing(_ host: SearchStableFilterHost) async throws {
        let closed = await host.canvas.wait { nodes in
            !host.page.showsPriceSheet && !nodes.contains { $0.id == "search.price.confirm" }
                && nodes.contains { $0.id == SearchStableFilterHost.price }
        }
        XCTAssertTrue(closed, A11yTree.dump(A11yTree.nodes(host.canvas.root)))
        await host.canvas.pump()
        XCTAssertNil(host.page.priceDraftMin)
        XCTAssertNil(host.page.priceDraftMax)
        XCTAssertEqual(host.requests.count, 2)
        XCTAssertEqual(host.snapshot.queryRound, 2)
        XCTAssertEqual(host.snapshot.phase, .error)
        XCTAssertEqual(host.snapshot.priceMinFen, 2000)
        XCTAssertEqual(host.snapshot.priceMaxFen, 5000)
        let failure = try XCTUnwrap(host.snapshot.error)
        let text = SearchErrorText.text(failure, texts: host.page.texts, currentPlatform: host.snapshot.platform)
        XCTAssertFalse(A11yPostTap.announcements.contains { $0.text?.contains(text) == true })
        _ = try enabledRetryOnPriceError(host)
        let price = try host.button(SearchStableFilterHost.price)
        XCTAssertTrue(price.traits.contains(.selected))
        let target = SearchStableFilterHost.price
        XCTAssertEqual(host.probes.focused.filter { $0 == target }, [target], "原错误已读完，取消不应吞掉价格还焦")
    }
}
