@testable import Couli
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

/// 从真实金额重试按钮发起，只放行这笔详情请求。覆盖层不能让原卡的播报抢走操作，也不能吞掉有效回包。
@MainActor
final class OrderAmountFilterPresentationTests: OrderAmountRetryCase {
    func testVisibleRetryStillAnnouncesTheUpdateOnceWithoutAmounts() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let tap = try await begin(order)
        let message = try updateMessage()
        A11yPostTap.clear()
        finish(tap, with: try order.repair())
        await waitForAmount(order.card + ".amount.right", value: OrderVisualData.money(450), in: order.card)
        let post = await A11yAudit.waitAnnouncement(containing: message)
        XCTAssertEqual(post?.text, message)
        XCTAssertEqual(post?.queued, true)
        await canvas.pump()
        XCTAssertEqual(A11yPostTap.announcements.filter { $0.text == message }.count, 1)
        XCTAssertEqual(list.snapshot.items.first, order.wanted.summary)
        assertSingle(tap, order: order)
    }

    func testPlatformFilterStaysInFrontOfPaidOrderRepairWithoutSpeakingIt() async throws {
        try await verifyCoveredRepair(.platform, order: RetryOrder(), hidden: false)
    }

    func testMonthFilterStaysInFrontOfHiddenSharedIncomeRepairWithoutSpeakingIt() async throws {
        try await verifyCoveredRepair(.month, order: RetryOrder(.shared), hidden: true)
    }

    private func verifyCoveredRepair(_ kind: OrderFilterSheet, order: RetryOrder, hidden: Bool) async throws {
        let list = try await mountList(order, hidden: hidden)
        let page = try XCTUnwrap(fixture.orders.listConfig)
        let before = list.snapshot
        let tap = try await begin(order)
        let update = try updateMessage()
        let previous = try XCTUnwrap(before.items.first)
        XCTAssertNil(previous.estRebateFen)
        XCTAssertNil(previous.payAmountFen)
        let sheet = try await openFilter(kind, page: page)
        assertSingle(tap, order: order)
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(tap.request.id))
        A11yPostTap.clear()
        finish(tap, with: try order.repair())
        let repaired = await canvas.wait { _ in list.snapshot.items.first == order.wanted.summary }
        XCTAssertTrue(repaired, "筛选只遮挡页面，仍须接收本轮本单的有效金额")
        await canvas.pump()
        assertCovered(kind, page: page, sheet: sheet, order: order, update: update)
        assertSingle(tap, order: order)
        assertOnlyFirstRepaired(list.snapshot, before: before, order: order)

        let close = try enabledButton("orders.filter.close")
        XCTAssertTrue(A11yTree.activate(close))
        let back = await canvas.wait { nodes in
            page.sheet == nil && !nodes.contains { $0.id == "orders.filter.close" && $0.isElement } &&
                nodes.contains { $0.inside(order.card) && $0.id == order.summaryID && $0.isButton }
        }
        XCTAssertTrue(back, A11yTree.dump(elements))
        let value = hidden ? "****" : OrderVisualData.money(450)
        await waitForAmount(order.card + ".amount.right", value: value, in: order.card)
        await canvas.pump()
        assertQuiet(order, update: update)
        assertOnlyFirstRepaired(list.snapshot, before: before, order: order)
        assertSingle(tap, order: order)
        let card = try XCTUnwrap(elements.first { $0.inside(order.card) && $0.id == order.summaryID })
        XCTAssertTrue(stops.contains(card.label))
        XCTAssertTrue(card.label.contains(hidden ? "金额已隐藏" : value))
        XCTAssertFalse(card.label.contains("不得替换原商品资料"))
        if hidden {
            XCTAssertFalse(card.label.contains(OrderVisualData.money(60)))
            XCTAssertTrue(card.label.contains(OrderVisualData.money(2680)))
        }
    }

    private func openFilter(_ kind: OrderFilterSheet, page: OrderListPageConfig) async throws -> UIViewController {
        let trigger = try enabledButton("orders.filter." + kind.rawValue)
        XCTAssertTrue(A11yTree.activate(trigger))
        let ready = await canvas.wait { nodes in
            page.sheet == kind && nodes.contains { $0.id == "orders.filter.close" && $0.isButton } &&
                nodes.contains { $0.id == "orders.option.all" && $0.isButton }
        }
        XCTAssertTrue(ready, A11yTree.dump(elements))
        await canvas.pump()
        let sheet = try XCTUnwrap(canvas.window.rootViewController?.presentedViewController)
        XCTAssertTrue(sheet.view.window === canvas.window)
        _ = try enabledButton("orders.filter.close")
        _ = try enabledButton("orders.option.all")
        return sheet
    }

    private func assertCovered(_ kind: OrderFilterSheet, page: OrderListPageConfig, sheet: UIViewController,
                               order: RetryOrder, update: String) {
        XCTAssertEqual(page.sheet, kind)
        XCTAssertTrue(canvas.window.rootViewController?.presentedViewController === sheet)
        XCTAssertTrue(sheet.view.window === canvas.window)
        XCTAssertFalse(sheet.isBeingDismissed)
        XCTAssertTrue(elements.contains { $0.isButton && $0.id == "orders.option.all" })
        assertQuiet(order, update: update)
    }

    private func enabledButton(_ id: String) throws -> A11yNode {
        let buttons = elements.filter { $0.isButton && ($0.id == id || $0.inside(id)) }
        let button = try XCTUnwrap(buttons.count == 1 ? buttons.first : nil, "\(id) \(A11yTree.dump(elements))")
        XCTAssertFalse(button.traits.contains(.notEnabled))
        XCTAssertTrue(canvas.window.bounds.intersects(button.frame))
        return button
    }

    private func assertOnlyFirstRepaired(_ current: OrderListSnapshot, before: OrderListSnapshot, order: RetryOrder) {
        var expected = before.items
        guard expected.count == 2 else { return XCTFail("应同时保留邻单") }
        expected[0] = order.wanted.summary
        XCTAssertEqual(current.items, expected)
        XCTAssertEqual(current.query, before.query)
        XCTAssertEqual(current.searchText, before.searchText)
        XCTAssertEqual(current.phase, .content)
        XCTAssertFalse(current.loadingMore || current.refreshing)
        XCTAssertNil(current.error)
        XCTAssertNil(current.pageError)
    }

    private func updateMessage() throws -> String {
        let page = try XCTUnwrap(fixture.orders.listConfig)
        let message = page.texts.text("order_amount.updated.a11y")
        XCTAssertFalse(message.isEmpty)
        return message
    }

    private func assertQuiet(_ order: RetryOrder, update: String) {
        let posts = A11yPostTap.announcements
        let values = [order.wanted.summary.estRebateFen, order.wanted.summary.payAmountFen].compactMap(\.self)
        let forbidden = [update, "金额已隐藏", "暂时取不到", "加载失败"] + values.map(OrderVisualData.money)
        XCTAssertFalse(posts.contains { post in
            guard let text = post.text else { return false }
            return forbidden.contains { text.contains($0) }
        }, "筛选弹层前台或关闭后不应补播原卡金额更新 \(posts)")
    }
}
