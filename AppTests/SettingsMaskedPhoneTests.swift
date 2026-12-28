@testable import Couli
import DesignSystem
import Foundation
import MeCore
import SwiftUI
import UIKit
import XCTest

/// 第 4 批界面（R4 my-settings.js「手机号」行、规划 design/specs/app-settings.md §1「getMe · 200（nickname、手机号脱敏）」）：
/// 已绑定且服务端给了合规的 `masked_phone` 时，设置页原样显示这一串；其余情况一位号码也不出现。
/// 只改显示值：行能不能点、去哪、有没有箭头都照旧。旧服务端不带这个字段时仍是「已绑定」（`SettingsVisualLayoutTests`）。
/// 页面是真实 App 组装后挂进窗口的生产 `SettingsScreen`；看两处：组件上报的测量（画了什么）、无障碍树（读屏听到什么）。
@MainActor
final class SettingsMaskedPhoneTests: SettingsVisualTestCase {
    private static let meRead = "GET /v1/me"
    private static let masked = "138****8000"
    private static let raw = "13800008000"
    private let rowID = "settings.row.phone"
    private let valueID = "settings.row.phone.value"

    override func setUp() async throws {
        try await super.setUp()
        // 必须在页面挂上之前打开，否则 SwiftUI 不建无障碍树
        try A11yTree.enable(self)
    }

    // MARK: - 数据

    /// GET /v1/me 的回答；`phone` 为 nil 时不带 `masked_phone` 字段。
    private func me(_ phone: Any?, bound: Bool = true, account: String = "settings-visual-a") throws
        -> WalletStubProtocol.Reply {
        var object = try SettingsVisualData.profile(bound ? "settings_member" : "settings_unbound")
        object["user_id"] = account
        if let phone {
            object["masked_phone"] = phone
        }
        return try .envelope(code: 0, data: WalletVisualData.json(object), headers: [:])
    }

    private func setup(_ phone: Any?, bound: Bool = true,
                       canvas: SettingsVisualHost.Canvas = .init()) throws -> Setup {
        try Setup(canvas: canvas, reply: me(phone, bound: bound))
    }

    // MARK: - 判据

    private func window(file: StaticString = #filePath, line: UInt = #line) throws -> UIWindow {
        try XCTUnwrap(page?.window, "页面没有挂上", file: file, line: line)
    }

    /// 画面与读屏里像号码的片段：带遮挡的号码，或连续 7 位以上数字。
    private func numbers(file: StaticString = #filePath, line: UInt = #line) throws -> [String] {
        let nodes = try A11yTree.nodes(window(file: file, line: line))
        let texts = allTexts + nodes.flatMap { [$0.label, $0.value, $0.object.accessibilityHint ?? ""] }
        return texts.filter { $0.range(of: #"[0-9]+\*+|\*+[0-9]+|[0-9]{7,}"#, options: .regularExpression) != nil }
    }

    private func assertNoNumber(_ message: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try numbers(file: file, line: line), [], "\(message)：不出现任何号码", file: file, line: line)
    }

    /// 读屏在手机号行恰好停一次；返回那一处。
    private func spokenRow(_ message: String, file: StaticString = #filePath,
                           line: UInt = #line) async throws -> NSObject {
        let window = try window(file: file, line: line)
        func hits() -> [NSObject] {
            A11yTree.stops(window).filter { $0.accessibilityLabel?.contains("手机号") == true }
        }
        await waitUntil("\(message)：读屏听不到手机号行", file: file, line: line) { !hits().isEmpty }
        let found = hits()
        XCTAssertEqual(found.count, 1, "\(message)：手机号恰好停一次", file: file, line: line)
        return try XCTUnwrap(found.first, "\(message)：读屏听不到手机号行", file: file, line: line)
    }

    /// 已绑定、换号入口没开（本页现状）：不可点、没有箭头、读屏不是按钮，执行回调也不走。
    private func assertInert(_ message: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let model = try row(SettingsItems.idPhone, file: file, line: line)
        XCTAssertFalse(model.clickable, "\(message)：不可点", file: file, line: line)
        XCTAssertNil(model.route, "\(message)：没有去向", file: file, line: line)
        XCTAssertFalse(has(rowID + ".chevron"), "\(message)：不画箭头", file: file, line: line)
        let spoken = try await spokenRow(message, file: file, line: line)
        XCTAssertFalse(spoken.accessibilityTraits.contains(.button), "\(message)：读屏不是按钮", file: file, line: line)
        let before = page?.fixture.router.path.map(\.route)
        try tapRow(SettingsItems.idPhone, file: file, line: line)
        await settle()
        XCTAssertEqual(page?.fixture.router.path.map(\.route), before, "\(message)：点了不跳页", file: file, line: line)
        XCTAssertNil(try settings.phoneChange, "\(message)：没有换号子页", file: file, line: line)
        XCTAssertEqual(try settings.state.sub, .none, "\(message)：仍在设置主页", file: file, line: line)
    }

    // MARK: - 显示

    /// 已绑定 + 合规：原样显示服务端给的串，全页只在这一行；行仍不可点。
    func testBoundShowsServerMaskedPhone() async throws {
        try await open(setup(Self.masked), waitFor: valueID)
        XCTAssertEqual(try text(valueID), Self.masked)
        XCTAssertEqual(allTexts.filter { $0.contains("*") }, [Self.masked], "只在手机号行出现一次")
        XCTAssertFalse(allTexts.contains("已绑定"), "号码与「已绑定」不同时出现")
        try assertInside(rect(valueID), rect(rowID), "值在行内")
        try await assertInert("已绑定")
    }

    /// 读屏听得到是哪个号：行名、前三后四都在同一处，听不到更多位。
    func testBoundPhoneIsSpokenOnce() async throws {
        try await open(setup(Self.masked), waitFor: valueID)
        let spoken = try await spokenRow("已绑定")
        let heard = (spoken.accessibilityLabel ?? "") + " " + (spoken.accessibilityValue ?? "")
        XCTAssertTrue(heard.contains("138") && heard.contains("8000"), "读出前三后四，实际「\(heard)」")
        XCTAssertFalse(heard.contains("已绑定"), "不再读「已绑定」，实际「\(heard)」")
        XCTAssertEqual(heard.filter(\.isNumber), "1388000", "不多读一位，实际「\(heard)」")
    }

    /// 大字（AX3 ≈ 200%）× 390 / 320：号码整串一行、放大、不截断；行名不被挤窄，两者不重叠。
    func testBoundPhoneLargeTextNarrow() async throws {
        for width in [390, 320] as [CGFloat] {
            let canvas = SettingsVisualHost.Canvas(width: width, height: 3000, size: .accessibility3)
            try await open(setup(Self.masked, canvas: canvas), waitFor: valueID)
            let item = try record(valueID)
            let title = try record(rowID + ".title")
            XCTAssertEqual(item.text, Self.masked, "\(width)")
            try assertWhole(valueID, inside: rect("settings.group.account"), "\(width) 号码")
            XCTAssertGreaterThan(item.fontSize, item.baseFontSize * 1.3, "\(width) 号码真放大")
            XCTAssertGreaterThanOrEqual(item.rect.width + 0.5, item.naturalWidth, "\(width) 号码不折行")
            XCTAssertGreaterThanOrEqual(title.rect.width + 0.5, title.naturalWidth, "\(width) 行名不被挤窄")
            assertDisjoint(title.rect, item.rect, "\(width) 行名 / 号码")
        }
    }

    // MARK: - 不泄露

    /// 已绑定但字段缺失、为 null、是完整号码或形状不对：退回「已绑定」，不显示、不自己遮、不读出来。
    func testBoundWithoutUsableMaskFallsBack() async throws {
        let cases: [(name: String, phone: Any?)] = [
            ("缺失", nil), ("null", NSNull()), ("完整号码", Self.raw), ("数字类型", 13_800_008_000),
            ("带国家码", "+86138****8000"), ("少遮一位", "1380***8000"), ("末尾换行", Self.masked + "\n"),
        ]
        for item in cases {
            try await open(setup(item.phone), waitFor: valueID)
            XCTAssertEqual(try text(valueID), "已绑定", item.name)
            _ = try await spokenRow(item.name)
            try assertNoNumber(item.name)
            try await assertInert(item.name)
        }
    }

    /// 未绑定：服务端误带号码也只显示「未绑定」；原动作照旧——有箭头、读屏是按钮、双击去绑定手机号。
    func testUnboundKeepsActionAndHidesNumber() async throws {
        for phone in [nil, Self.masked, Self.raw] as [String?] {
            let name = "未绑定 masked_phone=\(phone ?? "缺失")"
            let (host, _) = try await open(setup(phone, bound: false), waitFor: rowID + ".chevron")
            XCTAssertEqual(try text(valueID), "未绑定", name)
            let spoken = try await spokenRow(name)
            try assertNoNumber(name)
            XCTAssertTrue(spoken.accessibilityTraits.contains(.button), "\(name)：读屏是按钮")
            XCTAssertTrue(spoken.accessibilityActivate(), "\(name)：双击没有响应")
            await waitUntil("\(name)：没有去绑定手机号") { host.fixture.router.path.last?.route == "BindPhone" }
        }
    }

    /// 换账号：新账号的资料没回来之前不留上一个账号的号码；回来后只显示新账号的。
    func testAccountSwitchDropsPreviousNumber() async throws {
        let (host, _) = try await open(setup(Self.masked), waitFor: valueID)
        XCTAssertEqual(try text(valueID), Self.masked, "前提：甲的号码在页面上")
        host.script.on(Self.meRead, .hold)
        let before = meReads
        try host.fixture.switchAccount(to: "settings-visual-b")
        await waitUntil("乙没有读取资料") { self.meReads > before && !WalletStubProtocol.heldIds.isEmpty }
        _ = try await frame { $0.probes[self.valueID] == nil }
        _ = try await spokenRow("乙加载中")
        try assertNoNumber("乙加载中")
        for id in WalletStubProtocol.heldIds {
            try WalletStubProtocol.release(id, with: me("139****1234", account: "settings-visual-b"))
        }
        _ = try await frame { $0.probes[self.valueID]?.text == "139****1234" }
        XCTAssertEqual(allTexts.filter { $0.contains("*") }, ["139****1234"], "只有乙的号码")
        XCTAssertFalse(try numbers().contains { $0.contains(Self.masked) }, "画面与读屏都没有甲的号码")
    }

    /// 甲的资料还在路上就换成乙：甲的回答晚到也不显示。
    func testLateAnswerOfPreviousAccountIsIgnored() async throws {
        let (host, _) = try await open(Setup(reply: .hold), waitFor: rowID)
        let late = try XCTUnwrap(WalletStubProtocol.heldIds.first, "甲的读取没有挂起")
        try host.script.on(Self.meRead, me(nil, account: "settings-visual-b"))
        try host.fixture.switchAccount(to: "settings-visual-b")
        _ = try await frame { $0.probes[self.valueID]?.text == "已绑定" }
        try WalletStubProtocol.release(late, with: me(Self.masked))
        await quietWindow(0.8)
        _ = try await frame()
        XCTAssertEqual(try text(valueID), "已绑定", "仍是乙的资料")
        try assertNoNumber("甲的回答晚到")
    }
}
