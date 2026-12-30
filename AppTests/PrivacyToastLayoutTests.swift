@testable import Couli
import DesignSystem
import Foundation
@testable import Me
import MeCore
import SwiftUI
import UIKit
import XCTest

/// 轻提示不遮第一行关键信息（总则 §6 V-2）：隐私中心个性化失败、关于页复制成功与失败。
/// 真实页面、真实触发路径；只看提示与首行的实际框和像素，不限定用什么办法让开，也不写死安全区或导航栏高度。
@MainActor
final class PrivacyToastLayoutTests: PrivacyVisualTestCase {
    private let row = "privacy.row.collect"
    private let collect = "privacy.list.collect"
    private let version = "about.version"

    func testPersonalizationFailureKeepsFirstRowVisible() async throws {
        try await checkPersonalizationFailure(Canvas(height: 864), "隐私中心 390")
    }

    func testPersonalizationFailureKeepsFirstRowVisibleAtLargeText() async throws {
        try await checkPersonalizationFailure(Canvas(width: 320, height: 2700, size: .accessibility3), "隐私中心 320 AX3")
    }

    func testCopyResultKeepsLogoVisible() async throws {
        try await checkCopy(Canvas(height: 844), "关于 390")
    }

    func testCopyResultKeepsLogoVisibleAtLargeText() async throws {
        try await checkCopy(Canvas(width: 320, height: 2000, size: .accessibility3), "关于 320 AX3")
    }

    /// 判据自证：原样和整体下移算看得到，压住一角算看不到。
    func testJudgeTellsCoveredFromMoved() {
        let box = CGRect(x: 20, y: 20, width: 80, height: 30)
        let base = ProductVisualPixels(sample(box))
        XCTAssertEqual(PrivacyToastJudge.lost(base, box, in: base), 0, "原样")
        let moved = ProductVisualPixels(sample(box.offsetBy(dx: 0, dy: 40)))
        XCTAssertEqual(PrivacyToastJudge.lost(base, box, in: moved, shift: 40), 0, "整体下移")
        let covered = ProductVisualPixels(sample(box, cover: CGRect(x: 20, y: 10, width: 80, height: 16)))
        XCTAssertGreaterThan(PrivacyToastJudge.lost(base, box, in: covered), PrivacyToastJudge.allowed, "压住上沿")
    }

    // MARK: - 流程

    private func checkPersonalizationFailure(_ canvas: Canvas, _ name: String, file: StaticString = #filePath,
                                             line: UInt = #line) async throws {
        // 必须在页面挂上之前打开
        try A11yTree.enable(self)
        let image = try await openPrivacy(Scene(canvas: canvas), waitFor: row + ".title", file: file, line: line)
        let base = try toastBaseline(image, keys: [row + ".title"], row: row, anchor: collect, file: file,
                                     line: line)
        let host = try XCTUnwrap(page, file: file, line: line)
        host.script.fail("POST /v1/consents", 50001)
        let text = try center.deps.texts.text(PrivacyCenterController.revertedKey)

        let shot = try await watchToast(text, anchor: collect, name, file: file, line: line) {
            try centerActions.personalization(false)
        }
        try await assertRestored(base, anchor: collect, name, file: file, line: line)
        assertClear(shot, base, name, file: file, line: line)
        XCTAssertTrue(host.fixture.local.personalizationOn, "\(name)：失败后回到原来的设置", file: file, line: line)

        // 失败之后还能再切，这次成功
        host.script.ok("POST /v1/consents", "{}")
        try centerActions.personalization(false)
        let sync = try center.deps.personalization
        await waitUntil("\(name)：重试没有结束", file: file, line: line) { !sync.pending }
        XCTAssertFalse(host.fixture.local.personalizationOn, "\(name)：重试成功后关闭", file: file, line: line)
    }

    /// 先失败再成功：两种提示都量，同时证明失败之后能恢复。
    private func checkCopy(_ canvas: Canvas, _ name: String, file: StaticString = #filePath,
                           line: UInt = #line) async throws {
        // 必须在页面挂上之前打开
        try A11yTree.enable(self)
        let image = try await openAbout(filed: false, canvas: canvas, waitFor: "about.name", file: file, line: line)
        let base = try toastBaseline(image, keys: ["about.icon", "about.name"], anchor: version, file: file,
                                     line: line)
        let host = try XCTUnwrap(page, file: file, line: line)
        for (key, fails) in [(MeTabController.copyFailed, true), (AboutController.copiedKey, false)] {
            let label = "\(name) 复制\(fails ? "失败" : "成功")"
            host.fixture.ledgerStore.failWrites = fails
            let text = try about.deps.texts.text(key)
            let shot = try await watchToast(text, anchor: version, label, file: file, line: line) {
                try about.copyDiagnostics()
            }
            try await assertRestored(base, anchor: version, label, file: file, line: line)
            assertClear(shot, base, label, file: file, line: line)
        }
    }

    private func sample(_ box: CGRect, cover: CGRect? = nil) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        format.preferredRange = .standard
        let size = CGSize(width: 120, height: 120)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            // 间距不等的竖条：错位对不上
            for offset in [CGFloat(0), 9, 23, 42, 66] {
                context.fill(CGRect(x: box.minX + offset, y: box.minY, width: 5, height: box.height))
            }
            if let cover {
                UIColor.white.setFill()
                context.fill(cover)
            }
        }
    }
}
