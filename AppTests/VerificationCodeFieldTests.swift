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

    private func inputs(_ view: UIView) -> [UITextField] {
        if let field = view as? UITextField {
            return [field]
        }
        return view.subviews.flatMap { inputs($0) }
    }
}
