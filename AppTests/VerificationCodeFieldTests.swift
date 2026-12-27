import DesignSystem
import SwiftUI
import UIKit
import XCTest

/// 只使用本地示例。确认验证码没有被拆成六个独立输入框，且自动填充与光标由系统管理。
@MainActor
final class VerificationCodeFieldTests: XCTestCase {
    private struct Sample: View {
        @FocusState var isEditing: Bool
        @State var value = "83625"

        var body: some View {
            VerificationCodeField("验证码", text: $value, focused: $isEditing)
                .accessibilityIdentifier("verification.sample")
                .padding(.horizontal, CouliSpacing.s4)
        }
    }

    func testNativeOneTimeCodeInputAndCursorRemainVisible() async throws {
        try A11yTree.enable(self)
        for (width, size) in [(CGFloat(320), A11yCanvas.font200), (390, .large), (440, .accessibility5)] {
            let canvas = A11yCanvas(AnyView(Sample()), width: width, size: size)
            defer { canvas.close() }
            await canvas.pump()
            let fields = inputs(canvas.window)
            XCTAssertEqual(fields.count, 1)
            let field = try XCTUnwrap(fields.first)
            XCTAssertEqual(field.keyboardType, .numberPad)
            XCTAssertEqual(field.textContentType, .oneTimeCode)
            XCTAssertEqual(field.text, "83625")
            XCTAssertGreaterThan(field.tintColor.cgColor.alpha, 0.9)
            XCTAssertGreaterThan(try XCTUnwrap(field.textColor).cgColor.alpha, 0.9)
            let frame = field.convert(field.bounds, to: canvas.window)
            XCTAssertGreaterThanOrEqual(frame.minX, 0)
            XCTAssertLessThanOrEqual(frame.maxX, width + 0.5)
            let stops = A11yTree.elements(canvas.window).filter { $0.id == "verification.sample" }
            XCTAssertEqual(stops.count, 1)
            XCTAssertEqual(stops.first?.label, "验证码")
            XCTAssertEqual(stops.first?.value, "83625")
            let shot = XCTAttachment(image: ProductVisualRender.image(canvas.window))
            shot.name = "verification-w\(Int(width))"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    /// #24 test-change：原先只核过五位时的底层值。满六位时系统会把末尾截成省略号，需检查实际字形。
    func testSixFullGlyphsWhenEditingAndAfterResigning() async throws {
        for (width, size) in [(CGFloat(320), A11yCanvas.font200), (375, .large), (390, .large),
                              (402, .large), (440, .accessibility5)] {
            let canvas = A11yCanvas(AnyView(Sample(value: "123456")), width: width, size: size)
            defer { canvas.close() }
            await canvas.pump()
            let field = try XCTUnwrap(inputs(canvas.window).first)
            for editing in [false, true, false] {
                if editing {
                    XCTAssertTrue(field.becomeFirstResponder())
                } else if field.isFirstResponder {
                    XCTAssertTrue(field.resignFirstResponder())
                }
                await canvas.pump(0.15)
                XCTAssertEqual(field.isFirstResponder, editing)
                XCTAssertEqual(field.text, "123456")
                let frame = field.convert(field.bounds, to: canvas.window)
                XCTAssertGreaterThanOrEqual(frame.minX, -0.5)
                XCTAssertLessThanOrEqual(frame.maxX, width + 0.5)
                let image = ProductVisualRender.image(canvas.window)
                let shot = XCTAttachment(image: image)
                shot.name = "verification-full-\(Int(width))-\(editing)"
                shot.lifetime = .keepAlways
                add(shot)
                assertSixDigits(in: image, width: width, field: field, editing: editing)
            }
        }
    }

    private func assertSixDigits(in image: UIImage, width: CGFloat, field: UITextField, editing: Bool) {
        let pixels = ProductVisualPixels(image)
        let layout = VerificationCodeLayout.compute(availableWidth: width - 2 * CouliSpacing.s4, scale: 1)
        let middle = field.convert(field.bounds, to: field.window).midY
        let height = field.font?.pointSize ?? 32
        let ink = ProductVisualPixels.RGB(CouliColor.textPrimary, dark: false)
        for index in 0..<6 {
            let left = CouliSpacing.s4 + CGFloat(index) * (layout.spacing + layout.cellWidth)
            let leading = left + 3
            for vertical in [middle - height * 0.25, middle + height * 0.12] {
                let band = CGRect(x: leading, y: vertical, width: layout.cellWidth - 6, height: height * 0.1)
                let count = pixels.count(in: band) { $0.near(ink, tolerance: 40) }
                XCTAssertGreaterThan(count, 12, "\(width)pt 编辑 \(editing) 第 \(index + 1) 位未完整显示，\(band)")
            }
        }
    }

    private func inputs(_ view: UIView) -> [UITextField] {
        if let field = view as? UITextField {
            return [field]
        }
        return view.subviews.flatMap { inputs($0) }
    }
}
