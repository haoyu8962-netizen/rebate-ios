import DesignSystem
import SwiftUI

/// 登录页键盘避让。手机号步的获取验证码按钮随键盘移动，验证码步没有提交按钮。
/// 读屏开启时保持内容原位与焦点顺序。
extension LoginView {
    var primaryPinned: Bool {
        keyboardShown && !voiceOverRunning && model.step == .phone && phoneFocused
    }

    @ViewBuilder var pinnedPrimaryBar: some View {
        if primaryPinned {
            getCodeButton.keyboardPinnedBar()
                .onPreferenceChange(KeyboardBarTopKey.self) { pinnedBarTop = $0 }
        }
    }

    // MARK: - 输入框按需滚动（r4）

    static let topAnchor = "login.content.keyboardTop"
    static let phoneAnchor = "login.phone.keyboardAnchor"
    static let codeAnchor = "login.code.keyboardAnchor"

    /// 当前步正在输入的框（手机号框 / 验证码格那一行）。
    var inputAnchor: String {
        model.step == .code ? Self.codeAnchor : Self.phoneAnchor
    }

    /// 验证码步没有钉底按钮，短屏大字时也需要给数字键盘和「完成」工具栏留出空间。
    var inputScrollActive: Bool {
        primaryPinned || (keyboardShown && codeFocused && model.step == .code && !voiceOverRunning)
    }

    /// 唯一的【获取验证码】：identifier、读屏焦点绑定、状态与动作都在这里。发码 42901 限流期内置灰，文字换成还要等多久
    /// （D10-2767 ①，规则见 `sendWaitText`）；成功发码的倒计时不在这里显示（回到手机号步照常可点、进验证码步，共性 5）。
    var getCodeButton: some View {
        PreviousLoginTag(model: model, method: "sms") {
            sendButton
        }
    }

    private var sendButton: some View {
        CouliButton(
            model.waitingForNewCode ? sendWaitText(model.resendCountdown) : text(LoginKeys.getCode),
            isLoading: model.sending,
            isEnabled: !model.waitingForNewCode && model.oauthProvider == nil,
            fillsWidth: true,
            action: {
                // 收起键盘再弹确认框 / 进验证码步（LoginAgreeConfirm 画板无键盘）。
                phoneFocused = false
                model.requestCode()
            }
        )
        .accessibilityFocused($getCodeFocused)
        .accessibilityIdentifier("login.getCode")
    }
}
