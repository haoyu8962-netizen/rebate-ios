import Foundation
import XCTest

/// 在原钱包 XCUI 顺序验收上补眼睛。保留整棵树的深度优先次序，不按坐标重排。
/// XCUI 会列出按钮内的静态标题和装饰图，故用按钮角色区分同名子项。实际 VoiceOver 仍需单独核对。
@MainActor
final class WalletMaskReadingOrderUITests: XCTestCase, WalletVisualUITest {
    func testRiskWalletMaskPrecedesBalanceAndWithdraw() throws {
        try checkWallet(risk: true, ax3: false)
    }

    func testNormalWalletMaskPrecedesBalanceAndWithdraw() throws {
        try checkWallet(risk: false, ax3: false)
    }

    func testRiskWalletMaskPrecedesBalanceAndWithdrawAtAX3() throws {
        try checkWallet(risk: true, ax3: true)
    }

    func testNormalWalletMaskPrecedesBalanceAndWithdrawAtAX3() throws {
        try checkWallet(risk: false, ax3: true)
    }

    private func checkWallet(risk: Bool, ax3: Bool) throws {
        continueAfterFailure = true
        let summary = risk ? "risk" : "normal"
        let options = ax3 ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"] : []
        let tag = summary + (ax3 ? "-AX3" : "-standard")
        let app = try launchWallet(summary, expect: "12.34", extra: options)
        defer { app.terminate() }
        try requireLog(app)
        let before = log(app)
        XCTAssertTrue(before.contains("request:GET /v1/wallet/summary"), "未读到本机摘要请求")
        XCTAssertTrue(before.filter { $0.hasPrefix("request:") }.allSatisfy { $0.hasPrefix("request:GET ") })
        XCTAssertFalse(before.contains { $0.contains("/v1/withdrawals") || $0.hasPrefix("backend:") })

        try verify(app, risk: risk, hidden: false, tag: tag + "-visible")
        // 界面上的唯一操作是切换眼睛。读屏顺序错时仍应独立收集隐藏后的证据。
        let eye = app.buttons["隐藏金额"].firstMatch
        guard UIWait.until("隐藏金额可点", ceiling: 5, { eye.exists && eye.isHittable }) else { return }
        eye.tap()
        let show = app.buttons["显示金额"].firstMatch
        guard UIWait.until("眼睛已切换到显示金额", ceiling: 5, { show.exists && show.isHittable }) else { return }
        try verify(app, risk: risk, hidden: true, tag: tag + "-hidden")
        XCTAssertEqual(log(app), before, "隐藏金额不发请求、不导航")
        show.tap()
        guard UIWait.until("眼睛已切回隐藏金额", ceiling: 5, { eye.exists && eye.isHittable }) else { return }
        try verify(app, risk: risk, hidden: false, tag: tag + "-revealed")
        XCTAssertEqual(log(app), before, "恢复金额不发请求、不导航")
    }

    private func verify(_ app: XCUIApplication, risk: Bool, hidden: Bool, tag: String) throws {
        var rows: [Row] = []
        func walk(_ node: XCUIElementSnapshot) {
            if !node.label.isEmpty {
                rows.append(Row(id: node.identifier, label: node.label, button: node.elementType == .button))
            }
            node.children.forEach(walk)
        }
        try walk(app.snapshot())
        let trace = rows.enumerated().map { index, row in
            "\(index)\t\(row.id)\t\(row.button ? "button" : "-")\t\(row.label)"
        }
        let attachment = XCTAttachment(string: trace.joined(separator: "\n"))
        attachment.name = "wallet-mask-" + tag + "-xcui"
        attachment.lifetime = .keepAlways
        add(attachment)

        let eye = hidden ? "显示金额" : "隐藏金额"
        let expected = (risk ? ["提现已暂停"] : []) + [
            eye, "可提现余额", "提现", "提现记录", "冻结中", "已提现", "预估收益", "预估收益说明", "订单",
        ]
        let actual = rows.compactMap(\.target)
        XCTAssertEqual(actual, expected, "\(tag) 一项缺失、重复或提前都不通过，完整顺序见附件")
        XCTAssertEqual(rows.contains { $0.label.contains("提现已暂停") }, risk)
        XCTAssertFalse(rows.contains { $0.label == (hidden ? "隐藏金额" : "显示金额") })
        assertAmounts(rows.map(\.label), hidden: hidden, tag: tag)
    }

    /// UITests 不链接业务包，使用 visualWallet.normal 和 risk 共有的六个合成读屏值。
    private func assertAmounts(_ labels: [String], hidden: Bool, tag: String) {
        func amount(_ shown: String) -> String {
            hidden ? "金额已隐藏" : shown
        }
        let expected = [
            "可提现余额，" + amount("12.34 元"), "冻结中，" + amount("0 元"), "已提现，" + amount("5 元"),
            "预估收益，" + amount("56.78 元"), "其中已收货 " + amount("34.56 元"),
            "其中 " + amount("4.56 元") + " 暂缓入账",
        ]
        for label in expected {
            XCTAssertEqual(labels.filter { $0 == label }.count, 1, "\(tag) 应有一条 \(label)")
        }
        XCTAssertTrue(labels.contains { $0.replacingOccurrences(of: " ", with: "").contains("10月结算") })
        if hidden {
            // 隐藏时视觉子节点仍可带星号，任何有名称的节点都不应含原金额。
            let forbidden = ["¥", "￥", "12.34", "56.78", "34.56", "4.56", "0 元", "5 元"]
            for label in labels {
                XCTAssertFalse(forbidden.contains { label.contains($0) }, "隐藏后仍读到 \(label)")
            }
        } else {
            XCTAssertFalse(labels.contains { $0.contains("金额已隐藏") })
        }
    }

    private struct Row {
        let id: String
        let label: String
        let button: Bool

        var target: String? {
            if id == "wallet.risk", label.contains("提现已暂停") {
                return "提现已暂停"
            }
            if button {
                if label.hasPrefix("提现，") || label.hasPrefix("提现,") {
                    return "提现"
                }
                return ["隐藏金额", "显示金额", "提现", "提现记录", "预估收益说明", "订单"].contains(label) ? label : nil
            }
            return ["可提现余额", "冻结中", "已提现", "预估收益"].first { label.hasPrefix($0 + "，") }
        }
    }
}
