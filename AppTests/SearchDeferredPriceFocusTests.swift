@testable import Couli
import DesignSystem
import ProductSearch
import Search
import SwiftUI
import UIKit
import XCTest

/// app-search §6 V-3。记录应用请求，不推断真机 VoiceOver 当前停留处。确认前清一次探针，此后跨回包连续核对。
extension SearchStableFilterRowTests {
    func testDeferredAX3PriceReturnsOnceAfterContentAndNeverWhilePending() async throws {
        try await delayedPriceSuccess(.accessibility3, content: true)
    }

    func testDeferredAX5PriceReturnsOnceAfterEmptyAndNeverWhilePending() async throws {
        try await delayedPriceSuccess(.accessibility5, content: false)
    }

    func testDeferredAX5FailureAndItsSuccessfulRetryCannotRestoreOldPriceFocus() async throws {
        let host = try await open(.accessibility5)
        defer { host.close() }
        let retry = try await finishDeferredFailure(host)
        let query = try XCTUnwrap(host.requests.last?.query)
        script.on("GET " + SearchStableFilterHost.path, SearchStableFilterHost.reply(content: true))
        XCTAssertTrue(A11yTree.activate(retry))
        try await host.settle(.content, count: 3)
        await host.canvas.pump()
        XCTAssertEqual(host.requests.last?.query, query)
        XCTAssertEqual(host.snapshot.queryRound, 3)
        XCTAssertTrue(try host.button(SearchStableFilterHost.price).traits.contains(.selected))
        XCTAssertTrue(host.priceRequests.isEmpty, "重试成功不属于先前那次确定价格")
    }

    func testDeferredFailureThenCancellingANewDraftOnSameErrorRestoresPriceOnce() async throws {
        let host = try await open(.accessibility3)
        defer { host.close() }
        _ = try await finishDeferredFailure(host)
        let shown = try XCTUnwrap(host.snapshot.shownSeq)
        let failure = try XCTUnwrap(host.snapshot.error)
        let text = SearchErrorText.text(failure, texts: host.page.texts, currentPlatform: host.snapshot.platform)
        A11yPostTap.clear()
        try await host.reopenDraft()
        try await host.cancelNewDraft()
        try await host.settle(.error, count: 2)
        XCTAssertEqual(host.snapshot.shownSeq, shown)
        XCTAssertEqual(host.snapshot.queryRound, 2)
        XCTAssertEqual(host.priceRequests, [SearchStableFilterHost.price])
        XCTAssertFalse(A11yPostTap.announcements.contains { $0.text?.contains(text) == true })
        _ = try host.activeErrorRetry()
    }

    func testDeferredSuccessDuringEditingKeepsDraftAndNeverReclaimsPrice() async throws {
        try await replyAroundEditing(endBeforeReply: false)
    }

    func testEditingEvenWhenEndedBeforeDeferredReplyRetiresOldPriceFocus() async throws {
        try await replyAroundEditing(endBeforeReply: true)
    }

    func testDeferredReplyCannotFocusBehindSecondSheetOrDiscardItsDraft() async throws {
        let host = try await open(.accessibility3)
        defer { host.close() }
        let held = try await applyAndWait(host)
        try await host.reopenDraft()
        let sheet = try XCTUnwrap(host.canvas.window.rootViewController?.presentedViewController)
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(held))
        WalletStubProtocol.release(held, with: SearchStableFilterHost.reply(content: true))
        await waitUntil("底层同轮结果需正常落地") { host.snapshot.phase == .content }
        await host.canvas.pump()
        XCTAssertTrue(sheet.view.window === host.canvas.window)
        XCTAssertTrue(host.canvas.window.rootViewController?.presentedViewController === sheet)
        XCTAssertTrue(host.page.showsPriceSheet)
        XCTAssertEqual(host.page.priceDraftMin, "50")
        XCTAssertEqual(host.page.priceDraftMax, "100")
        XCTAssertTrue(host.priceRequests.isEmpty)
        try await host.cancelNewDraft()
        try await host.settle(.content, count: 2)
        XCTAssertEqual(host.priceRequests, [SearchStableFilterHost.price])
    }

    func testCancellingSecondSheetBeforeReplyCannotReviveFirstPriceFocus() async throws {
        let host = try await open(.accessibility5)
        defer { host.close() }
        let held = try await applyAndWait(host)
        try await host.reopenDraft()
        try await host.cancelNewDraft()
        XCTAssertEqual(host.snapshot.phase, .loading)
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(held))
        WalletStubProtocol.release(held, with: SearchStableFilterHost.reply(content: false))
        try await host.settle(.empty, count: 2)
        await host.canvas.pump()
        XCTAssertEqual(host.priceRequests, [SearchStableFilterHost.price], "仅第二层取消有权归还焦点")
    }

    func testChangingSortWhilePriceIsHeldCannotTransferFocusToANewerRound() async throws {
        let host = try await open(.accessibility3)
        defer { host.close() }
        let old = try await applyAndWait(host)
        _ = try host.button(SearchStableFilterHost.sort)
        XCTAssertTrue(host.page.controller.selectSort("sales_desc"))
        await waitUntil("等待排序轮次") {
            guard let latest = host.requests.last, host.requests.count == 3 else { return false }
            return latest.id != old && WalletStubProtocol.heldIds.contains(latest.id)
        }
        let current = try XCTUnwrap(host.requests.last)
        XCTAssertTrue(current.query.contains("sort=sales_desc"))
        XCTAssertEqual(host.snapshot.queryRound, 3)
        WalletStubProtocol.release(old, with: SearchStableFilterHost.reply(content: false))
        await host.canvas.pump()
        XCTAssertEqual(host.snapshot.phase, .loading)
        XCTAssertTrue(host.priceRequests.isEmpty)
        WalletStubProtocol.release(current.id, with: SearchStableFilterHost.reply(content: true))
        try await host.settle(.content, count: 3)
        await host.canvas.pump()
        XCTAssertEqual(host.snapshot.sort, "sales_desc")
        XCTAssertTrue(host.priceRequests.isEmpty, "新的排序结果不应接管旧价格半屏的移焦")
    }

    private func applyAndWait(_ host: SearchStableFilterHost, seconds: Double = 0.6) async throws -> Int {
        A11yAudit.installTap(self, voiceOver: true)
        let held = try await host.applyPrice()
        try await host.waitForDismissal()
        await host.canvas.pump(seconds)
        XCTAssertEqual(WalletStubProtocol.heldIds, [held])
        XCTAssertEqual(host.snapshot.phase, .loading)
        XCTAssertEqual(host.snapshot.queryRound, 2)
        XCTAssertTrue(try host.button(SearchStableFilterHost.price).traits.contains(.selected))
        XCTAssertTrue(host.priceRequests.isEmpty, "价格轮次仍在等待，先归还会与错误态和后续操作争焦")
        return held
    }

    private func delayedPriceSuccess(_ size: DynamicTypeSize, content: Bool) async throws {
        let host = try await open(size)
        defer { host.close() }
        let held = try await applyAndWait(host, seconds: 2)
        WalletStubProtocol.release(held, with: SearchStableFilterHost.reply(content: content))
        try await host.settle(content ? .content : .empty, count: 2)
        let returned = await host.canvas.wait { _ in !host.priceRequests.isEmpty }
        XCTAssertTrue(returned, "原轮次有效时应在成功后归还焦点")
        await host.canvas.pump()
        XCTAssertEqual(host.snapshot.queryRound, 2)
        XCTAssertEqual(host.priceRequests, [SearchStableFilterHost.price])
        XCTAssertTrue(try host.button(SearchStableFilterHost.price).traits.contains(.selected))
    }

    private func finishDeferredFailure(_ host: SearchStableFilterHost) async throws -> A11yNode {
        let held = try await applyAndWait(host)
        A11yPostTap.clear()
        WalletStubProtocol.release(held, with: .envelope(code: 50401, data: "{}", headers: [:]))
        try await host.settle(.error, count: 2)
        let failure = try XCTUnwrap(host.snapshot.error)
        XCTAssertEqual(failure.code, 50401)
        let text = SearchErrorText.text(failure, texts: host.page.texts, currentPlatform: host.snapshot.platform)
        XCTAssertFalse(text.isEmpty)
        let announcement = await A11yAudit.waitAnnouncement(containing: text)
        XCTAssertEqual(announcement?.queued, false)
        XCTAssertTrue(host.priceRequests.isEmpty)
        A11yAudit.finishAnnouncement(try XCTUnwrap(announcement?.text))
        await host.canvas.pump()
        XCTAssertTrue(host.priceRequests.isEmpty)
        XCTAssertEqual(A11yPostTap.announcements.filter { $0.text?.contains(text) == true }.count, 1)
        return try host.activeErrorRetry()
    }

    private func replyAroundEditing(endBeforeReply: Bool) async throws {
        let host = try await open(.large)
        defer { host.close() }
        let held = try await applyAndWait(host)
        let conditions = host.snapshot.conditions
        let history = host.page.history.keywords
        let draft = "收纳袋新草稿"
        let search = try XCTUnwrap(host.searchController(in: host.canvas.window.rootViewController))
        let field = search.searchBar.searchTextField
        XCTAssertEqual(field.text, conditions.keyword)
        XCTAssertTrue(field.becomeFirstResponder())
        let editing = await host.canvas.wait { nodes in
            search.isActive && field.isFirstResponder && nodes.contains { $0.id == "search.submit" && $0.isElement } &&
                !nodes.contains { $0.id == SearchStableFilterHost.price && $0.isElement }
        }
        XCTAssertTrue(editing, A11yTree.dump(A11yTree.nodes(host.canvas.root)))
        host.page.input = draft
        let visible = await host.canvas.wait { _ in field.text == draft && field.isFirstResponder }
        XCTAssertTrue(visible)
        XCTAssertEqual(host.page.input, draft)
        XCTAssertEqual(host.requests.count, 2)
        if endBeforeReply {
            try await host.cancelSystemSearch(search)
        }
        XCTAssertEqual(host.snapshot.phase, .loading)
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(held))
        WalletStubProtocol.release(held, with: SearchStableFilterHost.reply(content: true))
        await waitUntil("旧轮次结果仍然有效") { host.snapshot.phase == .content }
        await host.canvas.pump()
        XCTAssertTrue(host.priceRequests.isEmpty)
        if !endBeforeReply {
            XCTAssertTrue(search.isActive)
            XCTAssertTrue(field.isFirstResponder)
            XCTAssertEqual(field.text, draft)
            XCTAssertEqual(host.page.input, draft)
            try await host.cancelSystemSearch(search)
        }
        try await host.settle(.content, count: 2)
        await host.canvas.pump()
        XCTAssertFalse(search.isActive)
        XCTAssertFalse(field.isFirstResponder)
        XCTAssertEqual(field.text, conditions.keyword)
        XCTAssertEqual(host.page.input, conditions.keyword)
        XCTAssertEqual(host.page.history.keywords, history)
        XCTAssertEqual(host.snapshot.queryRound, 2)
        XCTAssertEqual(host.snapshot.conditions, conditions)
        XCTAssertFalse(host.page.history.keywords.contains(draft))
        XCTAssertTrue(host.priceRequests.isEmpty, "编辑已接管焦点，原轮次不得再归还价格焦点")
    }
}

private extension SearchStableFilterHost {
    var priceRequests: [String] {
        probes.focused.filter { $0 == Self.price }
    }

    func waitForDismissal() async throws {
        let root = try XCTUnwrap(canvas.window.rootViewController)
        let done = await canvas.wait { nodes in
            !page.showsPriceSheet && root.presentedViewController == nil &&
                !nodes.contains { $0.id == "search.price.confirm" } &&
                nodes.contains { $0.isElement && $0.id == Self.price }
        }
        XCTAssertTrue(done, A11yTree.dump(A11yTree.nodes(canvas.root)))
    }

    func reopenDraft() async throws {
        XCTAssertTrue(A11yTree.activate(try button(Self.price)))
        let shown = await canvas.wait { nodes in
            page.showsPriceSheet && page.priceDraftMin == "20" && page.priceDraftMax == "50" &&
                nodes.contains { $0.id == "search.price.confirm" }
        }
        XCTAssertTrue(shown)
        let preset = try XCTUnwrap(A11yTree.node("search.price.preset.50_100", in: canvas.root))
        XCTAssertTrue(A11yTree.activate(preset))
        let changed = await canvas.wait { _ in page.priceDraftMin == "50" && page.priceDraftMax == "100" }
        XCTAssertTrue(changed)
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(priceRequests.isEmpty)
    }

    func cancelNewDraft() async throws {
        let field = try XCTUnwrap(A11yTree.node("search.price.min", in: canvas.root))
        XCTAssertTrue(A11yTree.escape(from: field.object))
        try await waitForDismissal()
        await canvas.pump()
        XCTAssertNil(page.priceDraftMin)
        XCTAssertNil(page.priceDraftMax)
        XCTAssertEqual(snapshot.priceMinFen, 2000)
        XCTAssertEqual(snapshot.priceMaxFen, 5000)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(priceRequests, [Self.price], "取消新草稿只归还一次焦点")
        XCTAssertTrue(try button(Self.price).traits.contains(.selected))
    }

    func searchController(in controller: UIViewController?) -> UISearchController? {
        guard let controller else { return nil }
        if let search = controller.navigationItem.searchController, search.searchBar.window === canvas.window {
            return search
        }
        for child in controller.children {
            if let search = searchController(in: child) {
                return search
            }
        }
        return nil
    }

    /// 辞去第一响应者只收键盘。沿用 SearchEditConditionsTests 的系统取消按钮，核对呈现结束且已提交词恢复。
    func cancelSystemSearch(_ search: UISearchController) async throws {
        let field = search.searchBar.searchTextField
        let conditions = snapshot.conditions
        XCTAssertTrue(field.isFirstResponder)
        let ready = await canvas.wait { _ in
            search.isActive && field.isFirstResponder && !search.isBeingPresented &&
                search.transitionCoordinator == nil && !cancelButtons.isEmpty
        }
        XCTAssertTrue(ready, A11yTree.dump(A11yTree.elements(canvas.root)))
        let buttons = cancelButtons
        XCTAssertEqual(buttons.count, 1, A11yTree.dump(buttons))
        let cancel = try XCTUnwrap(buttons.count == 1 ? buttons.first : nil)
        XCTAssertFalse(cancel.traits.contains(.notEnabled))
        let control = try cancelControl(cancel)
        XCTAssertTrue(control.isEnabled && control.isUserInteractionEnabled)
        XCTAssertTrue(control.window === canvas.window)
        let events = control.allControlEvents
        let primaryOnly = !events.contains(.touchUpInside) && events.contains(.primaryActionTriggered)
        control.sendActions(for: primaryOnly ? .primaryActionTriggered : .touchUpInside)
        // 输入和结果共用 search.submit。结果页有原词时它与平台分段、排序和价格同时可用。
        let returned = await canvas.wait { nodes in
            !search.isActive && !field.isFirstResponder &&
                field.text == conditions.keyword && page.input == conditions.keyword &&
                nodes.contains { $0.isElement && $0.id == "search.submit" && $0.isButton } &&
                nodes.contains { $0.id == "search.tabs" } &&
                nodes.contains { $0.isElement && $0.id == Self.sort } &&
                nodes.contains { $0.isElement && $0.id == Self.price }
        }
        XCTAssertTrue(returned, A11yTree.dump(A11yTree.nodes(canvas.root)))
        await canvas.pump()
        XCTAssertFalse(search.isActive)
        XCTAssertFalse(field.isFirstResponder)
        XCTAssertEqual(field.text, conditions.keyword)
        XCTAssertEqual(page.input, conditions.keyword)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(snapshot.queryRound, 2)
        XCTAssertEqual(snapshot.conditions, conditions)
        _ = try button("search.submit")
        _ = try button(Self.sort)
        XCTAssertTrue(try button(Self.price).traits.contains(.selected))
        XCTAssertTrue(priceRequests.isEmpty)
    }

    var cancelButtons: [A11yNode] {
        A11yTree.elements(canvas.root).filter {
            $0.isButton && ["关闭", "取消"].contains($0.label) && canvas.window.bounds.intersects($0.frame)
        }
    }

    func cancelControl(_ button: A11yNode) throws -> UIControl {
        let window = canvas.window
        let center = CGPoint(x: button.frame.midX, y: button.frame.midY)
        let point = window.convert(center, from: nil as UIWindow?)
        let hit = try XCTUnwrap(window.hitTest(point, with: nil), "系统取消键未命中 \(point)")
        var target: UIView? = hit
        while let view = target {
            if let control = view as? UIControl {
                XCTAssertTrue(control.point(inside: control.convert(point, from: window), with: nil))
                return control
            }
            target = view.superview
        }
        return try XCTUnwrap(nil as UIControl?, "系统取消键的命中链没有控件 \(point)")
    }

    func activeErrorRetry() throws -> A11yNode {
        let label = page.texts.text(SearchKeys.retry)
        let buttons = A11yTree.elements(canvas.root).filter { $0.isButton && $0.label == label }
        XCTAssertEqual(buttons.count, 1)
        let retry = try XCTUnwrap(buttons.first)
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        XCTAssertTrue(canvas.window.bounds.intersects(retry.frame))
        return retry
    }
}
