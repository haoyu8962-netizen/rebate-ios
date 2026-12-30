import ClientCore
@testable import Couli
import Foundation
import OrderCore
import Orders
import Router
import SwiftUI
import UIKit
import XCTest

/// app-order-list §6 V-3。逐个核对真实关闭按钮自己的读屏名称，卡的描述含有平台名不能代替按钮读出。
@MainActor
final class OrderHelpCloseReadingTests: OrderVisualTestCase {
    func testThreePlatformsHaveSeparateNamedCloseButtons() async throws {
        let platforms = ["taobao", "jd", "pdd"]
        let page = try await open(platforms, offers: ["jd"])
        try await check(page, platforms)
        XCTAssertFalse(OrderVisualStub.requests.contains { $0.method == "POST" })
    }

    func testAX3MaskedOrderAndSingleCardStillHaveAPlatformSpecificClose() async throws {
        let page = try await open(["pdd"], offers: [], hidden: true, size: .accessibility3)
        try await check(page, ["pdd"])
        XCTAssertTrue(page.orders.mask.hidden)
        XCTAssertFalse(OrderVisualStub.requests.contains { $0.method == "POST" })
    }

    func testClosingNamedSecondCardLeavesFirstNameAttachedToItsOwnButton() async throws {
        let page = try await open(["jd", "taobao"], offers: ["jd", "taobao"])
        let buttons = try await check(page, ["jd", "taobao"])
        let close = try XCTUnwrap(buttons["taobao"])
        XCTAssertTrue(A11yTree.activate(close))
        let pending = try XCTUnwrap(page.orders.listConfig?.pendingTrack)
        await waitUntil("只关闭刚才激活的淘宝同步卡") {
            pending.inFlight == 0 && pending.state.cards.map(\.platform) == ["jd"]
        }
        try await check(page, ["jd"])
        let paths = OrderVisualStub.requests.filter { $0.method == "POST" }.map(\.path)
        XCTAssertEqual(paths, ["/v1/orders/pending-tracks/link-taobao-727/dismiss"])
        XCTAssertTrue(page.fixture.routing.router.path.isEmpty)
    }

    func testReorderingAndMaskingDoNotLeaveOtherPlatformNamesOrOrderDetailsOnButtons() async throws {
        let page = try await open(["taobao", "jd"], offers: [])
        try await check(page, ["taobao", "jd"])
        let reversed = tracks(["jd", "taobao"], offers: ["taobao"])
        OrderVisualStub.update { $0.pendingTracks = reversed }
        page.setHidden(true)
        try XCTUnwrap(page.orders.listConfig?.pendingTrack).refresh()
        try await check(page, ["jd", "taobao"])
        XCTAssertTrue(page.orders.mask.hidden)
        XCTAssertFalse(OrderVisualStub.requests.contains { $0.method == "POST" })
    }

    private func tracks(_ platforms: [String], offers: Set<String>) -> [[String: Any]] {
        platforms.map { platform in
            [
                "link_id": "link-\(platform)-727", "attempt_id": "attempt-\(platform)-615", "platform": platform,
                "jumped_at": "2026-10-12T09:00:00+08:00", "show_claim_entry": offers.contains(platform),
                "dismissed": false,
            ]
        }
    }

    private func open(_ platforms: [String], offers: Set<String>, hidden: Bool = false,
                      size: DynamicTypeSize = .large) async throws -> OrderVisualHost {
        try A11yTree.enable(self)
        let first = try OrderVisualData.change(OrderVisualData.page("list_self"), ["next_cursor": NSNull()])
        let script = OrderVisualStub.Script(
            pages: ["self": .data(first)],
            pendingTracks: tracks(platforms, offers: offers)
        )
        let page = try fresh(script)
        page.setHidden(hidden)
        await page.showList(.init(width: 390, height: 1750, size: size))
        await waitUntil("生产订单列表未完成初次加载") {
            page.orders.listConfig?.controller.snapshot.phase == .content
        }
        return page
    }

    @discardableResult
    private func check(_ page: OrderVisualHost, _ platforms: [String]) async throws -> [String: A11yNode] {
        let config = try XCTUnwrap(page.orders.listConfig)
        let pending = try XCTUnwrap(config.pendingTrack)
        _ = await page.stable { _, _ in
            pending.inFlight == 0 && pending.state.cards.map(\.platform) == platforms
        }
        let window = try XCTUnwrap(page.window)
        let close = config.texts.text("pending_track_card.close")
        XCTAssertFalse(close.isEmpty)
        let buttons = A11yTree.elements(window).filter { $0.id == "pendingTrack.close" && $0.isButton }
        XCTAssertEqual(buttons.count, platforms.count, "每个平台的同步卡要有独立关闭按钮")
        XCTAssertEqual(Set(buttons.map(\.label)).count, platforms.count, "同屏关闭按钮要能区分")
        var result: [String: A11yNode] = [:]
        for platform in platforms {
            let inside = buttons.filter { $0.inside("pendingTrack.card." + platform) }
            let button = try XCTUnwrap(inside.count == 1 ? inside.first : nil, "关闭按钮未归入对应平台 \(platform)")
            let name = config.texts.text("platform." + platform)
            XCTAssertFalse(name.isEmpty)
            XCTAssertEqual(button.label.components(separatedBy: name).count, 2, "关闭按钮必须只读一次自己的平台名")
            let rest = button.label.replacingOccurrences(of: name, with: "")
            XCTAssertEqual(words(rest), words(close), "关闭动作应沿用现有文案，不能混入别的平台或商品信息")
            XCTAssertFalse(button.traits.contains(.notEnabled))
            XCTAssertTrue(window.bounds.intersects(button.frame))
            try checkFields(button, name: name)
            result[platform] = button
        }
        return result
    }

    private func words(_ value: String) -> String {
        value.filter { !$0.isWhitespace && !$0.isPunctuation }
    }

    /// Swift 把「京」也归在数字中。只扣除关闭标签内已核对的平台名一次，其他读屏字段逐字检查。
    private func readsNumber(_ label: String, name: String, metadata: [String]) -> Bool {
        var action = label
        if name == "京东", let range = action.range(of: name, options: .literal) {
            action.removeSubrange(range)
        }
        return action.contains(where: \.isNumber) || metadata.contains { $0.contains(where: \.isNumber) }
    }

    func testCloseReadingNumberCheckAcceptsThePlatformButRejectsAddedNumbers() {
        let close = "关闭订单同步提示"
        for name in ["京东", "淘宝", "拼多多"] {
            let label = name + "，" + close
            XCTAssertFalse(readsNumber(label, name: name, metadata: ["", "", "关闭"]))
            XCTAssertFalse(readsNumber(close + "，" + name, name: name, metadata: []))
            for number in ["727", "５", "١٢", "三", "9.90", "⑦"] {
                XCTAssertTrue(readsNumber(number + label, name: name, metadata: []))
                XCTAssertTrue(readsNumber(label + number, name: name, metadata: []))
                for index in 0..<3 {
                    var fields = ["", "", "关闭"]
                    fields[index] += number
                    XCTAssertTrue(readsNumber(label, name: name, metadata: fields))
                }
            }
        }
    }

    private func checkFields(_ button: A11yNode, name: String) throws {
        let actions = (button.object.accessibilityCustomActions ?? []).map(\.name)
        let metadata = [button.value, button.object.accessibilityHint ?? ""] + actions
        let fields = [button.label] + metadata
        let text = fields.joined(separator: " ")
        XCTAssertFalse(readsNumber(button.label, name: name, metadata: metadata),
                       "关闭动作不应读出单号、金额、时间或尝试编号")
        for token in ["¥", "￥", "元", "****", "link-", "attempt-", "taobao", "jd", "pdd"] {
            XCTAssertFalse(text.contains(token), "关闭动作不应附带金额、掩码、内部编号或平台编码")
        }
        let items = try OrderVisualData.items(OrderVisualData.page("list_self"))
        for item in items {
            for key in ["title", "order_no", "masked_order_no"] {
                if let value = item[key] as? String, !value.isEmpty {
                    XCTAssertFalse(text.contains(value), "关闭动作不得串读本地样例订单字段 \(key)")
                }
            }
        }
    }
}
