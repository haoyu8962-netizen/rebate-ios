import DesignSystem
import SwiftUI

/// 登录页的验证码步与弹窗（LoginCode、LoginAgreeConfirm、LoginCodeBlocked、LoginDeletionProcessing）。
extension LoginView {
    // MARK: - 验证码步

    var codeStep: some View {
        VStack(spacing: CouliSpacing.s5) {
            VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                Text(verbatim: text(LoginKeys.codeTitle))
                    .couliFont(.heading, weight: .couliBold)
                    .foregroundColor(CouliColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                    .accessibilityIdentifier("login.codeTitle")
                Text(verbatim: model.format(LoginKeys.codeSentTo, "phone", model.sentTo))
                    .couliFont(.body)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, CouliSpacing.s4)
            VerificationCodeField(
                text(LoginKeys.codeLabel), text: Binding(get: { model.codeText }, set: model.setCode),
                focused: $codeFocused, count: CodeInput.length, hasError: !model.codeError.isEmpty
            )
            .accessibilityIdentifier("login.code")
            // 钉底期间被底栏挡住时滚到栏上沿以上 16pt（FU-LOGIN-KEYBOARD-AVOID-ios r4）；不占布局
            .keyboardPrimaryAnchor(Self.codeAnchor, extends: KeyboardPrimary.margin)
            if !model.codeError.isEmpty {
                Text(verbatim: model.codeError)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.statusErrorText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 出错立即播报，播完读屏焦点移到这一行（FU-IOS-A11Y-03）
                    .couliAnnounceThenFocus(model.codeError, trigger: model.codeErrorCount,
                                            focusProbeID: "login.codeError")
                    .accessibilityIdentifier("login.codeError")
            }
            if model.resendNeeded || model.loginRateLimited {
                Text(verbatim: text(model.resendNeeded ? LoginKeys.resendNeeded : LoginKeys.rateLimited))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("login.codeNotice")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: CouliSpacing.s2) {
                    codeHelp.fixedSize()
                    Spacer(minLength: 0)
                    resendControl.fixedSize()
                }
                VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                    codeHelp
                    resendControl
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.submitting {
                ProgressView()
                    .accessibilityIdentifier("login.submitting")
            }
        }
        .onAppear {
            codeFocused = true
        }
    }

    @ViewBuilder var codeHelp: some View {
        if !restricted {
            textButton(LoginKeys.codeHelp, id: "login.codeHelp", action: model.config.onHelp)
                .disabled(model.submitting || model.sending)
        }
    }

    @ViewBuilder var resendControl: some View {
        if model.resendCountdown > 0 {
            Text(verbatim: sendWaitText(model.resendCountdown))
                .couliFont(.body, monospacedDigits: true)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("login.countdown")
        } else {
            textButton(LoginKeys.codeResend, id: "login.resend", action: model.requestCode)
                .disabled(model.sendRateLimited || model.sending || model.submitting)
        }
    }

    func sendWaitText(_ remaining: Int) -> String {
        LoginWaitCopy.format(seconds: remaining, first: model.step == .phone, texts: model.config.texts)
    }

    // MARK: - 弹窗

    var agreementDialog: CouliDialog {
        // LoginAgreeConfirm（共性 8）：正文里的《用户协议》《隐私政策》是两个可点、读屏可单独聚焦的链接（各 44pt 命中区）。
        CouliDialog(
            title: text(model.confirmation.titleKey),
            centeredTitle: true,
            // 读屏「返回」手势等同【取消】：不算同意、不发码
            onEscape: model.cancelAgreement,
            primary: CouliDialogAction(
                text(model.confirmation.primaryKey),
                action: model.confirmAgreement
            ),
            secondary: CouliDialogAction(text(model.confirmation.secondaryKey), action: model.cancelAgreement)
        ) {
            CouliFlowLayout(horizontalSpacing: 0, verticalSpacing: 0) {
                let copy = LoginTerms(text(model.confirmation.bodyKey),
                                      texts: model.config.texts)
                if !copy.prefix.isEmpty {
                    PlainPiece(copy.prefix, primary: true)
                }
                AgreementLinkButton(title: copy.agreement, id: "login.confirm.agreement") {
                    model.openAgreementFromConfirm(LoginViewModel.agreementType)
                }
                if !copy.between.isEmpty {
                    PlainPiece(copy.between, primary: true)
                }
                HStack(spacing: 0) {
                    AgreementLinkButton(title: copy.privacy, id: "login.confirm.privacy") {
                        model.openAgreementFromConfirm(LoginViewModel.privacyType)
                    }
                    PlainPiece(copy.punctuation)
                }
                PlainPiece(copy.hint, primary: true)
            }
        }
    }
}
