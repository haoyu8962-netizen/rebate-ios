import DesignSystem
import SwiftUI
import UIKit
import XCTest

/// 由系统输入框本身核对键盘、自动填充类型和遮盖状态。没有连接登录或短信接口。
@MainActor
final class ControlsInputTests: XCTestCase {
    func testPhoneCodeAndSecureInputKeepSystemSemantics() async throws {
        let screen = A11yCanvas(AnyView(
            VStack {
                CouliTextField("手机号", text: .constant(""), kind: .phone)
                CouliTextField("验证码", text: .constant(""), kind: .verificationCode)
                CouliTextField("密码", text: .constant(""), kind: .password)
                CouliTextField("关键词", text: .constant(""))
            }
        ))
        defer { screen.close() }
        await screen.pump(0.4)
        let inputs = fields(in: screen.window)
        XCTAssertEqual(inputs.count, 4)
        let phone = try XCTUnwrap(inputs.first { $0.textContentType == .telephoneNumber })
        XCTAssertEqual(phone.keyboardType, .phonePad)
        let code = try XCTUnwrap(inputs.first { $0.textContentType == .oneTimeCode })
        XCTAssertEqual(code.keyboardType, .numberPad)
        let secret = try XCTUnwrap(inputs.first { $0.textContentType == .password })
        XCTAssertTrue(secret.isSecureTextEntry)
        XCTAssertEqual(inputs.filter(\.isSecureTextEntry).count, 1)
    }

    private func fields(in view: UIView) -> [UITextField] {
        ((view as? UITextField).map { [$0] } ?? []) + view.subviews.flatMap { fields(in: $0) }
    }
}
