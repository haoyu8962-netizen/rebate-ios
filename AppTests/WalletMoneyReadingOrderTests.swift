@testable import Couli
import DesignSystem
import Foundation
import Router
import SwiftUI
import UIKit
import WalletCore
import XCTest

/// 与 WalletVisualUITests.testReadingOrder 核对同一条路径。这里取应用内 UIKit 实际停靠点，
/// 不钻进已合并元素，也不按坐标或期望顺序重新排。与 XCUI 快照、真机 VoiceOver 分开留证。
@MainActor
final class WalletMoneyReadingOrderTests: WalletVisualTestCase {
    func testRiskW390VisibleThenHiddenInSameWindow() async throws {
        try await checkWallet(risk: true, width: 390, size: .large)
    }

    func testNormalW390VisibleThenHiddenInSameWindow() async throws {
        try await checkWallet(risk: false, width: 390, size: .large)
    }

    func testRiskAX3W320VisibleThenHiddenInSameWindow() async throws {
        try await checkWallet(risk: true, width: 320, size: .accessibility3)
    }

    func testNormalAX3W320VisibleThenHiddenInSameWindow() async throws {
        try await checkWallet(risk: false, width: 320, size: .accessibility3)
    }

    private func checkWallet(risk: Bool, width: CGFloat, size: DynamicTypeSize) async throws {
        try A11yTree.enable(self)
        let summary = risk ? "risk" : "normal"
        let canvas = WalletVisualHost.Canvas(width: width, height: size.isAccessibilitySize ? 2600 : 1400, size: size)
        let (page, _) = try await openWallet(summary, canvas: canvas, waitFor: "wallet.entries")
        defer { assertReadOnly(page) }
        let window = try XCTUnwrap(page.window)
        let tag = "wallet-\(summary)-w\(Int(width))-" + (size.isAccessibilitySize ? "AX3" : "standard")
        let sample = try record("wallet.estimate.left.label")
        if size.isAccessibilitySize {
            XCTAssertGreaterThan(sample.fontSize, sample.baseFontSize * 1.3)
        }
        XCTAssertEqual(page.probes["wallet.risk"] != nil, risk)
        XCTAssertFalse(page.wallet.mask.hidden)
        XCTAssertEqual(try text("wallet.hero.amount"), CouliFormat.money(fen: 1234))
        XCTAssertEqual(try text("wallet.estimate.left.value"), CouliFormat.money(fen: 5678))
        let requests = WalletStubProtocol.requests.map(\.id)
        assertReading(window, risk: risk, hidden: false, tag: tag + "-visible")

        // 只切换本用例独享的金额偏好。没有激活任何钱包按钮。
        page.setHidden(true)
        _ = await page.stable { host in
            host.probes["wallet.hero.amount"]?.text == MaskableAmount.mask
                && host.probes["wallet.estimate.left.value"]?.text == MaskableAmount.mask
        }
        XCTAssertTrue(page.window === window)
        XCTAssertTrue(page.wallet.mask.hidden)
        XCTAssertEqual(page.probes["wallet.risk"] != nil, risk)
        assertReading(window, risk: risk, hidden: true, tag: tag + "-hidden")
        XCTAssertEqual(WalletStubProtocol.requests.map(\.id), requests, "隐藏金额不新增请求")
    }

    private func assertReading(_ window: UIWindow, risk: Bool, hidden: Bool, tag: String) {
        let stops = A11yTree.stops(window).map { Stop($0) }
        let trace = stops.enumerated().map { index, stop in
            "\(index) \(stop.fields) traits=\(stop.traits.rawValue) frame=\(stop.frame)"
        }
        let attachment = XCTAttachment(string: trace.joined(separator: "\n"))
        attachment.name = tag + "-app-stops"
        attachment.lifetime = .keepAlways
        add(attachment)

        // 投影只忽略与九项无关的停靠点。保留所有重复项，少一项、多一项、记录或问号抢先都失败。
        let expected = (risk ? ["提现已暂停"] : []) + [
            "可提现余额", "提现", "提现记录", "冻结中", "已提现", "预估收益", "预估收益说明", "订单",
        ]
        let order = stops.compactMap { target($0.label) }
        XCTAssertEqual(order, expected, "\(tag) 原始停靠点 \(stops.map(\.label))")
        let buttons = (risk ? ["提现已暂停"] : []) + ["提现", "提现记录", "预估收益说明", "订单"]
        for name in buttons {
            let hits = stops.filter { target($0.label) == name && $0.traits.contains(.button) }
            XCTAssertEqual(hits.count, 1, "\(tag) \(name) 要独立聚焦为按钮")
        }
        let eye = hidden ? "显示金额" : "隐藏金额"
        XCTAssertEqual(stops.filter { $0.label == eye && $0.traits.contains(.button) }.count, 1)
        XCTAssertFalse(stops.contains { $0.label == (hidden ? "隐藏金额" : "显示金额") })
        assertMoney(stops, hidden: hidden, tag: tag)
    }

    private func target(_ label: String) -> String? {
        if label.contains("提现已暂停") {
            return "提现已暂停"
        }
        if label == "提现" || label.hasPrefix("提现，") || label.hasPrefix("提现,") {
            return "提现"
        }
        if label.hasPrefix("提现记录") {
            return "提现记录"
        }
        if label == "预估收益说明" || label == "订单" {
            return label
        }
        guard !label.contains("说明") else { return nil }
        return ["可提现余额", "冻结中", "已提现", "预估收益"].first { label.hasPrefix($0) }
    }

    private func assertMoney(_ stops: [Stop], hidden: Bool, tag: String) {
        func amount(_ fen: Int64) -> String {
            hidden ? PriceTerms.spokenAmountHidden : CouliFormat.moneySpoken(fen: fen)
        }
        // 两份 visualWallet 样例的六个服务端值相同。零元也要单独读出，隐藏后不能把星号读给用户。
        let labels = stops.map(\.label)
        let expected = [
            "可提现余额，" + amount(1234), "冻结中，" + amount(0), "已提现，" + amount(500),
            "预估收益，" + amount(5678), "其中已收货 " + amount(3456), "其中 " + amount(456) + " 暂缓入账",
        ]
        for label in expected {
            XCTAssertEqual(labels.filter { $0 == label }.count, 1, "\(tag) 每项名称和金额要合在同一停靠点 \(label)")
        }
        XCTAssertTrue(labels.contains { $0.replacingOccurrences(of: " ", with: "").contains("10月结算") })
        let fields = stops.flatMap(\.fields)
        if hidden {
            let digits = [1234, 0, 500, 5678, 3456, 456, 2222].map {
                CouliFormat.money(fen: Int64($0)).filter { $0.isNumber || $0 == "." }
            }
            for field in fields {
                let tokens = field.split { !$0.isNumber && $0 != "." }.map(String.init)
                XCTAssertFalse(tokens.contains { digits.contains($0) }, "\(tag) 名称、值、提示或操作名仍含金额 \(field)")
                XCTAssertFalse(["¥", "￥", "元", MaskableAmount.mask].contains { field.contains($0) }, field)
            }
        } else {
            XCTAssertFalse(fields.contains { $0.contains(PriceTerms.spokenAmountHidden) })
        }
    }

    private func assertReadOnly(_ page: WalletVisualHost) {
        XCTAssertEqual(WalletStubProtocol.requests("GET", "/v1/wallet/summary").count, 1)
        XCTAssertTrue(WalletStubProtocol.requests.allSatisfy { $0.method == "GET" })
        XCTAssertFalse(WalletStubProtocol.requests.contains { $0.path.hasPrefix("/v1/withdrawals") })
        XCTAssertEqual(page.fixture.router.path.map(\.route), [WalletRoutes.wallet])
        XCTAssertEqual(page.fixture.system.changeCount, 0)
        XCTAssertNil(page.fixture.system.last)
    }

    private struct Stop {
        let label: String
        let fields: [String]
        let traits: UIAccessibilityTraits
        let frame: CGRect

        @MainActor
        init(_ element: NSObject) {
            label = element.accessibilityLabel ?? ""
            let actions = element.accessibilityCustomActions?.map(\.name) ?? []
            fields = [label, element.accessibilityValue ?? "", element.accessibilityHint ?? ""] + actions
            traits = element.accessibilityTraits
            frame = element.accessibilityFrame
        }
    }
}
