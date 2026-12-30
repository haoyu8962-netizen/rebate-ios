import DesignSystem
import SwiftUI

/// 手机号主操作在键盘上方，验证码页由输入框直接完成提交。
extension LoginView {
    var primaryPinned: Bool {
        keyboardShown && !voiceOverRunning && model.step == .phone && phoneFocused
    }

    @ViewBuilder var pinnedPrimaryBar: some View {
        if primaryPinned {
            getCodeButton.keyboardPinnedBar(inset: formInset, toolbarClearance: KeyboardPrimary.toolbarClearance)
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

    /// 验证码使用系统数字键盘，不占用第二条提交栏。
    var inputScrollActive: Bool {
        primaryPinned
    }

    @ViewBuilder var getCodeButton: some View {
        if model.resumeIsPrimary {
            CouliButton(
                text("login.code.resume"),
                isEnabled: !model.sending && !model.submitting && model.oauthProvider == nil,
                fillsWidth: true
            ) {
                phoneFocused = false
                model.continueCode()
            }
            .accessibilityFocused($getCodeFocused)
            .accessibilityIdentifier("login.continueCode")
        } else {
            sendButton
        }
    }

    private var sendButton: some View {
        CouliButton(
            model.waitingToSend ? waitText(model.resendCountdown, resend: false) : text(LoginKeys.getCode),
            isLoading: model.sending,
            isEnabled: model.canRequestCode,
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
