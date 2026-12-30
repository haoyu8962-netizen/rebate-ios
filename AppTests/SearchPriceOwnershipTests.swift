@testable import Couli
import DesignSystem
import Foundation
import ProductSearch
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// 搜索 V-3。只核对应用实际发出的播报和移焦请求，不将探针当成真机 VoiceOver 的当前位置。
@MainActor
final class SearchPriceOwnershipTests: MeTestCase {
    let retryID = "search.error.retry"
    let applied = SearchConditions(keyword: "旅行杯", platform: "taobao", priceMinFen: 2000, priceMaxFen: 5000)

    func testRestoredDraftEscapeReturnsToSelectedPriceAfterLoadedContent() async throws {
        try await restoredResult(content: true)
    }

    func testRestoredDraftCloseButtonReturnsToSelectedPriceAfterEmptyResult() async throws {
        try await restoredResult(content: false)
    }

    func testRestoredDraftCancelledDuringInitialLoadReturnsOnlyForItsOwnDismissal() async throws {
        let host = try await screen(restoring: true)
        defer { host.close() }
        let request = try await waiting(host, restoring: true)
        try await dismissDraft(host)
        XCTAssertEqual(host.snapshot.phase, .loading)
        assertFocus(host, [Host.price])
        XCTAssertEqual(WalletStubProtocol.heldIds, [request])
        WalletStubProtocol.release(request, with: Host.reply(content: true))
        try await host.settle(.content, count: 1)
        await host.canvas.pump()
        assertFocus(host, [Host.price])
        try assertRestoredConditions(host)
    }

    func testRestoredDraftDelaysNewFailureUntilItIsActuallyVisible() async throws {
        let host = try await screen(restoring: true, size: .accessibility3)
        defer { host.close() }
        let request = try await waiting(host, restoring: true)
        try await failBehindSheet(host, request: request, count: 1)
    }

    /// 正向校准。若整页错误没有可观察的实际移焦请求，阴性样例就不能作为正确性证据。
    func testUncoveredFailureAnnouncesThenFocusesEnabledRetryExactlyOnce() async throws {
        let host = try await screen(size: .accessibility5)
        defer { host.close() }
        let request = try await waiting(host)
        let text = try await failHeld(request, on: host)
        try await finishAndRetry(host, text: text, count: 2)
    }

    func testFailureBehindNewPriceDraftIsSilentUntilFirstRevealThenFocusesRetry() async throws {
        let host = try await screen(size: .accessibility3)
        defer { host.close() }
        let request = try await waiting(host)
        try await openNewDraft(host)
        try await failBehindSheet(host, request: request, count: 2)
    }

    func testFailureDuringNativeEditingWaitsForUserCancellationBeforeSpeaking() async throws {
        let host = try await screen()
        defer { host.close() }
        let request = try await waiting(host)
        let draft = "本机新词草稿"
        let history = host.page.history.keywords
        let search = try await edit(host, draft: draft)
        let text = try await failHeld(request, on: host)
        let shown = try XCTUnwrap(host.snapshot.shownSeq)
        assertSpoken(text, count: 0)
        assertFocus(host, [])
        A11yAudit.finishAnnouncement(text)
        await host.canvas.pump()
        XCTAssertTrue(search.isActive)
        XCTAssertTrue(search.searchBar.searchTextField.isFirstResponder)
        XCTAssertEqual(search.searchBar.searchTextField.text, draft)
        XCTAssertEqual(host.page.input, draft)
        XCTAssertEqual(host.page.history.keywords, history)
        XCTAssertEqual(host.requests.count, 2)
        assertSpoken(text, count: 0)
        assertFocus(host, [])
        try await cancelEditing(search, host: host)
        XCTAssertEqual(host.page.history.keywords, history)
        XCTAssertEqual(host.snapshot.shownSeq, shown)
        try await finishAndRetry(host, text: text, count: 2)
    }

    func testOlderCompletionWhilePriceIsOpenCannotTakeFocusFromNewDraft() async throws {
        try await coverAnnouncedError(.completionWhileOpen)
    }

    func testOlderCompletionAfterClosingCannotOverridePriceReturn() async throws {
        try await coverAnnouncedError(.completionAfterClosing)
    }

    func testOlderFallbackWhilePriceIsOpenCannotTakeFocusFromNewDraft() async throws {
        try await coverAnnouncedError(.fallbackWhileOpen)
    }

    func testOlderFallbackAfterClosingCannotOverridePriceReturn() async throws {
        try await coverAnnouncedError(.fallbackAfterClosing)
    }

    private func restoredResult(content: Bool) async throws {
        let host = try await screen(restoring: true, size: content ? .accessibility3 : .accessibility5)
        defer { host.close() }
        let request = try await waiting(host, restoring: true)
        WalletStubProtocol.release(request, with: Host.reply(content: content))
        let phase: SearchPhase = content ? .content : .empty
        await waitUntil("恢复页应继续加载已提交条件") { host.snapshot.phase == phase }
        try await expectDraft(host)
        assertFocus(host, [])
        try await dismissDraft(host, closeButton: !content)
        try await host.settle(phase, count: 1)
        await host.canvas.pump()
        assertFocus(host, [Host.price])
        try assertRestoredConditions(host)
    }

    private func assertRestoredConditions(_ host: Host) throws {
        XCTAssertEqual(host.snapshot.conditions, applied)
        XCTAssertEqual(host.snapshot.queryRound, 1)
        XCTAssertEqual(host.page.input, applied.keyword)
        XCTAssertEqual(host.requests.count, 1)
        let id = try XCTUnwrap(host.app.router.path.last?.id)
        let stored = try XCTUnwrap(SearchPageState.decode(host.search.restoration.pageState(for: id)))
        XCTAssertEqual(stored.conditions, applied)
        XCTAssertFalse(stored.priceSheetOpen)
        XCTAssertNil(stored.priceDraftMin)
        XCTAssertNil(stored.priceDraftMax)
        XCTAssertTrue(try host.button(Host.price).traits.contains(.selected))
    }

    private func failBehindSheet(_ host: Host, request: Int, count: Int) async throws {
        let sheet = try XCTUnwrap(host.canvas.window.rootViewController?.presentedViewController)
        let text = try await failHeld(request, on: host)
        let shown = try XCTUnwrap(host.snapshot.shownSeq)
        XCTAssertTrue(host.canvas.window.rootViewController?.presentedViewController === sheet)
        try await expectDraft(host)
        assertSpoken(text, count: 0)
        assertFocus(host, [])
        // 别处播过相同内容，不能让当前仍被遮挡的错误提前移焦或失去首次可见时的播报。
        A11yAudit.finishAnnouncement(text)
        await host.canvas.pump()
        try await expectDraft(host)
        assertSpoken(text, count: 0)
        assertFocus(host, [])
        try await dismissDraft(host)
        XCTAssertEqual(host.snapshot.shownSeq, shown)
        XCTAssertEqual(host.snapshot.queryRound, count)
        try await finishAndRetry(host, text: text, count: count)
    }

    private enum Retired {
        case completionWhileOpen, completionAfterClosing, fallbackWhileOpen, fallbackAfterClosing
    }

    private func coverAnnouncedError(_ arrival: Retired) async throws {
        let host = try await screen()
        defer { host.close() }
        let request = try await waiting(host)
        let text = try await failHeld(request, on: host)
        try await visibleFailure(host, text: text, count: 2)
        let shown = try XCTUnwrap(host.snapshot.shownSeq)
        // 已经发过错误播报，完成信号仍未送达。打开新草稿应使这次等待失效。
        try await openNewDraft(host)
        assertFocus(host, [])
        switch arrival {
        case .completionWhileOpen:
            A11yAudit.finishAnnouncement(text)
        case .fallbackWhileOpen:
            await quietWindow(8.5)
        case .completionAfterClosing, .fallbackAfterClosing:
            break
        }
        await host.canvas.pump()
        try await expectDraft(host)
        assertSpoken(text, count: 1)
        assertFocus(host, [])
        try await dismissDraft(host)
        assertFocus(host, [Host.price])
        if arrival == .fallbackAfterClosing {
            await quietWindow(8.5)
        }
        A11yAudit.finishAnnouncement(text)
        await host.canvas.pump()
        XCTAssertEqual(host.snapshot.shownSeq, shown)
        XCTAssertEqual(host.snapshot.queryRound, 2)
        assertFocus(host, [Host.price])
        assertSpoken(text, count: 1)
        try await retrySameQuery(host, count: 2)
        assertFocus(host, [Host.price])
    }
}
