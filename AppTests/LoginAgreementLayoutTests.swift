@testable import Couli
import DesignSystem
import Login
import SwiftUI
import XCTest

/// UI-r4。以生产文案和按钮实际字号量确认弹窗。长按钮放不下时主按钮在上方，文字可换行。
@MainActor
final class LoginAgreementLayoutTests: LoginRateLimitWaitPageCase {
    func testConfirmationActionsFitAndCanBeReadAtNormalAndAccessibleSizes() async throws {
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let primary = rig.texts.text(LoginKeys.confirmOK)
        let secondary = rig.texts.text(LoginKeys.confirmCancel)
        XCTAssertFalse(primary.isEmpty)
        XCTAssertFalse(secondary.isEmpty)
        for tier in BindPhoneLayoutCanvas.tiers.prefix(3) {
            var labels: [String: CouliLayoutProbeRecord] = [:]
            let probe = CouliLayoutProbe(report: { event in
                if event.role == "button-label", event.naturalWidth > 0 {
                    labels[event.text] = event
                }
            }, remove: { _ in })
            let page = LoginView(config: rig.config()).couliButtonLabelProbe("login.confirm.action")
            let canvas = A11yCanvas(AnyView(page), width: tier.width, size: tier.size, probe: probe)
            self.canvas = canvas
            defer {
                canvas.close()
                self.canvas = nil
            }
            await canvas.pump()
            try await type(Self.phoneA, in: canvas)
            try await tap("login.getCode", in: canvas)
            let visible = await canvas.wait { nodes in
                labels[primary] != nil && labels[secondary] != nil &&
                    nodes.contains { $0.isButton && $0.label == primary } &&
                    nodes.contains { $0.isButton && $0.label == secondary }
            }
            XCTAssertTrue(visible, "确认与拒绝均须可读、可操作 \(tier)")
            XCTAssertTrue(requests("POST", "/v1/auth/sms-codes").isEmpty)
            let main = try action(primary, labels: labels, in: canvas, tier: tier)
            let other = try action(secondary, labels: labels, in: canvas, tier: tier)
            XCTAssertFalse(main.intersects(other), "两个操作的命中区不能重叠 \(tier)")
            if main.maxX <= other.minX || other.maxX <= main.minX {
                XCTAssertEqual(main.height, other.height, accuracy: 1, "并排操作应等高 \(tier)")
                XCTAssertEqual(main.minY, other.minY, accuracy: 1, "并排操作应对齐 \(tier)")
                for name in [primary, secondary] {
                    let label = try XCTUnwrap(labels[name])
                    XCTAssertLessThanOrEqual(label.naturalWidth, label.rect.width + 1, "并排放不下一行应竖排 \(tier)")
                }
            } else {
                XCTAssertLessThanOrEqual(main.maxY, other.minY, "竖排时主按钮在前 \(tier)")
            }
        }
    }

    private func action(_ title: String, labels: [String: CouliLayoutProbeRecord],
                        in canvas: A11yCanvas, tier: BindPhoneLayoutCanvas.Tier) throws -> CGRect {
        let button = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.isButton && $0.label == title })
        // SwiftUI 无障碍框比实际按钮每侧多 4 pt。
        let hit = button.frame.insetBy(dx: 4, dy: 4)
        XCTAssertGreaterThanOrEqual(hit.height, CouliHitTarget.minimum - 0.5, "\(tier)")
        XCTAssertGreaterThanOrEqual(hit.width, CouliHitTarget.minimum - 0.5, "\(tier)")
        XCTAssertTrue(canvas.window.bounds.insetBy(dx: -1, dy: -1).contains(hit), "操作不能出屏 \(tier)")
        let label = try XCTUnwrap(labels[title])
        XCTAssertGreaterThan(label.fontSize, 0)
        XCTAssertGreaterThanOrEqual(label.fontSize, label.baseFontSize, "不缩字 \(tier)")
        if tier.size.isAccessibilitySize {
            XCTAssertGreaterThan(label.fontSize, label.baseFontSize, "辅助字号应放大 \(tier)")
        }
        // 自然宽度给出最少行数。每行至少一个字高，避免读屏文案完整但视觉只显示第一行。
        let lines = max(1, ceil((label.naturalWidth - 1) / max(label.rect.width, 1)))
        XCTAssertGreaterThanOrEqual(label.rect.height, lines * label.fontSize - 1, "按钮文字不能截断 \(tier)")
        XCTAssertLessThanOrEqual(label.rect.height, hit.height + 1, "文字不能超出按钮高度 \(tier)")
        XCTAssertLessThanOrEqual(label.rect.width, hit.width + 1, "文字不能超出按钮宽度 \(tier)")
        return hit
    }
}
