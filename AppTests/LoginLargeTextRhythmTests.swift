@testable import Couli
import DesignSystem
import Login
import SwiftUI
import UIKit
import XCTest

/// 窄屏与大字下的登录首屏：关闭键的叉不撑满圆底，协议区各行疏密一致，链接命中区不因此缩小。
/// 行位置按渲染像素量（命中区固定 44pt，读屏框看不出文字的实际间距）。
@MainActor
final class LoginLargeTextRhythmTests: MeTestCase {
    private var canvas: A11yCanvas?
    private var fixture: MeAppFixture?

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    override func tearDown() {
        canvas?.close()
        canvas = nil
        fixture = nil
        super.tearDown()
    }

    func testCloseGlyphStaysInsideItsCircle() async throws {
        for size in [DynamicTypeSize.large, .accessibility2, .accessibility5] {
            let canvas = await mount(width: 320, size: size)
            let close = try hit("login.close", in: canvas)
            XCTAssertGreaterThanOrEqual(min(close.width, close.height), CouliHitTarget.minimum - 0.5, "\(size)")
            let glyph = try ink(in: close.insetBy(dx: 4, dy: 4), of: canvas)
            XCTAssertGreaterThan(glyph.width, 10, "\(size) 看不到叉 \(glyph)")
            XCTAssertLessThanOrEqual(glyph.width, CouliHitTarget.minimum / 2, "\(size) 叉不超过圆底一半 \(glyph)")
        }
    }

    func testAgreementLinesAreEvenlySpacedWithFullLinkTargets() async throws {
        for (width, size, count) in [(CGFloat(320), DynamicTypeSize.accessibility2, 5), (320, .accessibility5, 7),
                                     (390, .accessibility5, 6), (320, .large, 4), (390, .large, 2)] {
            let tier = "\(Int(width)) \(size)"
            let canvas = await mount(width: width, size: size)
            let check = try hit("login.agreeCheckbox", in: canvas)
            let agreement = try hit("login.link.agreement", in: canvas)
            let privacy = try hit("login.link.privacy", in: canvas)
            for box in [check, agreement, privacy] {
                XCTAssertGreaterThanOrEqual(min(box.width, box.height), CouliHitTarget.minimum - 0.5, "\(tier) \(box)")
            }
            let boxes = [check, agreement, privacy].map { $0.insetBy(dx: 0.5, dy: 0.5) }
            XCTAssertFalse(boxes[0].intersects(boxes[1]) || boxes[0].intersects(boxes[2])
                || boxes[1].intersects(boxes[2]), "\(tier) 命中区不能重叠 \(boxes)")

            let button = try hit("login.getCode", in: canvas)
            // 从勾选圆右侧量起：圆可能横跨两行文字，会把两行连成一条
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
            let glyph = UIFontMetrics(forTextStyle: .footnote)
                .scaledValue(for: CouliCheckGlyph.baseSize, compatibleWith: traits)
            let left = max(min(agreement.minX, privacy.minX), check.minX + glyph) + 2
            let area = CGRect(x: left, y: check.minY, width: width - left - 8, height: button.minY - 2 - check.minY)
            let lines = try bands(in: area, of: canvas)
            try save(canvas, "LoginRhythm-\(Int(width))-\(size)")
            XCTAssertEqual(lines.count, count, "\(tier) 行数 \(lines)")
            let pitches = zip(lines.dropFirst(), lines).map { $0 - $1 }
            // 默认字号下，说明自己折成两行时按正文行距排，只比较条目之间的间距
            let compared = size.isAccessibilitySize ? pitches : Array(pitches.prefix(count - 2))
            if let low = compared.min(), let high = compared.max() {
                XCTAssertLessThanOrEqual(high - low, 4, "\(tier) 行距不匀 \(pitches)")
            }
        }
    }

    // MARK: - 取数

    private func mount(width: CGFloat, size: DynamicTypeSize) async -> A11yCanvas {
        canvas?.close()
        let fixture = make(account: nil)
        self.fixture = fixture
        let canvas = A11yCanvas(AnyView(LoginView(config: fixture.login.pageConfig(restricted: false))),
                                width: width, height: 1700, size: size)
        self.canvas = canvas
        await canvas.pump(0.8)
        return canvas
    }

    /// 读屏框每边比命中区大 4pt（焦点环），先去掉。
    private func hit(_ id: String, in canvas: A11yCanvas) throws -> CGRect {
        let node = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == id }, "没有 \(id)")
        return canvas.window.convert(node.frame, from: nil as UIWindow?).insetBy(dx: 4, dy: 4)
    }

    private func pixels(_ canvas: A11yCanvas) throws -> BindPhoneLayoutPixels {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: canvas.window.bounds, format: format).image { _ in
            canvas.window.drawHierarchy(in: canvas.window.bounds, afterScreenUpdates: true)
        }
        return try XCTUnwrap(BindPhoneLayoutPixels(image), "渲染失败")
    }

    /// 只在设置 TEST_RUNNER_COULI_SHOT_DIR 时留图，供人工核对。
    private func save(_ canvas: A11yCanvas, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["COULI_SHOT_DIR"], !dir.isEmpty else { return }
        let image = UIGraphicsImageRenderer(bounds: canvas.window.bounds).image { _ in
            canvas.window.drawHierarchy(in: canvas.window.bounds, afterScreenUpdates: true)
        }
        try image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    private func isInk(_ color: [Int]) -> Bool {
        (color.min() ?? 255) < 150
    }

    private func ink(in area: CGRect, of canvas: A11yCanvas) throws -> CGRect {
        let raw = try pixels(canvas)
        var box = CGRect.null
        for py in stride(from: area.minY, to: area.maxY, by: 0.5) {
            for px in stride(from: area.minX, to: area.maxX, by: 0.5) where isInk(raw.rgb(px, py)) {
                box = box.union(CGRect(x: px, y: py, width: 0.5, height: 0.5))
            }
        }
        return box
    }

    /// 各行文字的纵向中心。
    private func bands(in area: CGRect, of canvas: A11yCanvas) throws -> [CGFloat] {
        let raw = try pixels(canvas)
        var result: [CGFloat] = []
        var start: CGFloat?
        for py in stride(from: area.minY, through: area.maxY, by: 0.5) {
            let inked = stride(from: area.minX, to: area.maxX, by: 0.5).contains { isInk(raw.rgb($0, py)) }
            if inked, start == nil {
                start = py
            } else if !inked, let top = start {
                if py - top > 4 {
                    result.append((top + py) / 2)
                }
                start = nil
            }
        }
        return result
    }
}
