@testable import Couli
import DesignSystem
import ProductSearch
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// app-search §6 V-3、共性 17。以真实 UIKit 滚动和读屏项判定位置，不比较 SwiftUI 私有视图或 AX 内部编号。
@MainActor
final class SearchStableFilterRowTests: MeTestCase {
    private typealias Host = SearchStableFilterHost

    func testAX3EmptySortLoadingEmptyKeepsControlsAndReturnsToTop() async throws {
        try await changeSort(.accessibility3, content: false)
    }

    func testAX5EmptySortLoadingContentKeepsControlsAndReturnsToTop() async throws {
        try await changeSort(.accessibility5, content: true)
    }

    func testAX3PriceSheetLoadingContentKeepsBothControls() async throws {
        try await applyPrice(.accessibility3, content: true)
    }

    func testAX5PriceSheetLoadingEmptyKeepsBothControls() async throws {
        try await applyPrice(.accessibility5, content: false)
    }

    func testStandardSizeKeepsFilterControlsAboveList() async throws {
        try await changeSort(.large, content: true)
    }

    func testAX2StillKeepsFilterControlsAboveList() async throws {
        try await changeSort(.accessibility2, content: false)
    }

    private func changeSort(_ size: DynamicTypeSize, content: Bool) async throws {
        let host = try await open(size)
        defer { host.close() }
        let list = try await host.checkRow()
        let round = host.snapshot.queryRound
        list.contentOffset.y += 72
        await host.canvas.pump(0.15)
        XCTAssertGreaterThan(list.contentOffset.y + list.adjustedContentInset.top, 44, "先实际离开顶部")
        XCTAssertTrue(host.page.controller.selectSort("sales_desc"))
        let request = try await host.held(after: round)
        XCTAssertTrue(host.requests.last?.query.contains("sort=sales_desc") == true)
        try await host.checkRow(original: list)
        WalletStubProtocol.release(request, with: Host.reply(content: content))
        try await host.settle(content ? .content : .empty, count: 2)
        try await host.checkRow(original: list)
        XCTAssertEqual(host.snapshot.sort, "sales_desc")
        XCTAssertEqual(host.snapshot.queryRound, round + 1)
    }

    private func applyPrice(_ size: DynamicTypeSize, content: Bool) async throws {
        let host = try await open(size)
        defer { host.close() }
        let list = try await host.checkRow()
        let request = try await host.applyPrice()
        try await host.checkRow(original: list)
        WalletStubProtocol.release(request, with: Host.reply(content: content))
        try await host.settle(content ? .content : .empty, count: 2)
        try await host.checkRow(original: list)
        XCTAssertEqual(host.snapshot.priceMinFen, 2000)
        XCTAssertEqual(host.snapshot.priceMaxFen, 5000)
        XCTAssertTrue(try host.button(Host.price).traits.contains(.selected))
    }

    /// 记录应用发出的恢复请求。未启用辅助技术时不能把这个记录当作真机 VoiceOver 当前位置。
    func testAX5ClosingPriceWithEscapeRequestsFocusAtTheSameAvailableButton() async throws {
        let host = try await open(.accessibility5)
        defer { host.close() }
        let list = try await host.checkRow()
        let before = try host.button(Host.price).frame
        let round = host.snapshot.queryRound
        try await host.presentPrice()
        host.probes.clearFocus()
        let field = try XCTUnwrap(A11yTree.node("search.price.min", in: host.canvas.root))
        XCTAssertTrue(A11yTree.escape(from: field.object))
        let closed = await host.canvas.wait { nodes in
            !host.page.showsPriceSheet && !nodes.contains { $0.id == "search.price.confirm" }
                && host.probes.focused.contains(Host.price)
        }
        XCTAssertTrue(closed, "关闭后应请求移焦到价格按钮 \(host.probes.focused)")
        try await host.checkRow(original: list)
        let after = try host.button(Host.price).frame
        XCTAssertEqual(after.midX, before.midX, accuracy: 2)
        XCTAssertEqual(after.midY, before.midY, accuracy: 2)
        XCTAssertEqual(host.probes.focused.filter { $0 == Host.price }, [Host.price])
        XCTAssertEqual(host.snapshot.queryRound, round)
        XCTAssertEqual(host.requests.count, 1)
        XCTAssertEqual(host.app.router.path.last?.route, "Search")
    }

    func testAX3PriceConfirmationRequestsFocusOnceAcrossHeldResponse() async throws {
        let host = try await open(.accessibility3)
        defer { host.close() }
        let request = try await host.applyPrice()
        WalletStubProtocol.release(request, with: Host.reply(content: false))
        try await host.settle(.empty, count: 2)
        let requested = await host.canvas.wait { _ in host.probes.focused.contains(Host.price) }
        XCTAssertTrue(requested, "确定收起价格面板后要向有效价格按钮发起恢复请求")
        _ = try host.button(Host.price)
        await host.canvas.pump()
        XCTAssertEqual(host.probes.focused.filter { $0 == Host.price }, [Host.price])
        XCTAssertEqual(host.requests.count, 2)
    }

    /// 出错时由 ErrorState 播报及移焦。这里只观察播报、唯一重试项、可激活性与价格控件不再抢焦。
    func testAX5PriceErrorAnnouncesAndLeavesEnabledRetryWithoutLatePriceFocus() async throws {
        let host = try await open(.accessibility5)
        defer { host.close() }
        A11yAudit.installTap(self, voiceOver: true)
        let request = try await host.applyPrice()
        host.probes.clearFocus()
        A11yPostTap.clear()
        WalletStubProtocol.release(request, with: .envelope(code: 50401, data: "{}", headers: [:]))
        try await host.settle(.error, count: 2)
        let failure = try XCTUnwrap(host.snapshot.error)
        let message = SearchErrorText.text(failure, texts: host.page.texts, currentPlatform: host.snapshot.platform)
        XCTAssertFalse(message.isEmpty)
        let announcement = await A11yAudit.waitAnnouncement(containing: message)
        XCTAssertEqual(announcement?.queued, false)
        A11yAudit.finishAnnouncement(try XCTUnwrap(announcement?.text))
        await host.canvas.pump()
        XCTAssertFalse(host.probes.focused.contains(Host.price), "错误态不应再把焦点移回价格")
        let label = host.page.texts.text(SearchKeys.retry)
        let buttons = A11yTree.elements(host.canvas.root).filter { $0.isButton && $0.label == label }
        XCTAssertEqual(buttons.count, 1)
        let retry = try XCTUnwrap(buttons.first)
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        XCTAssertTrue(host.canvas.window.bounds.intersects(retry.frame))
        let failedQuery = try XCTUnwrap(host.requests.last?.query)
        script.on("GET " + Host.path, Host.reply(content: true))
        XCTAssertTrue(A11yTree.activate(retry))
        try await host.settle(.content, count: 3)
        XCTAssertEqual(failedQuery, host.requests.last?.query)
    }
}
