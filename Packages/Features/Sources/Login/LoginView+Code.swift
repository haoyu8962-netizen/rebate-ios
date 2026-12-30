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
                Text(verbatim: model.deliveryText)
                    .couliFont(.body)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, keyboardShown ? CouliSpacing.s2 : CouliSpacing.s4)
            CouliCodeCells(
                code: Binding(get: { model.codeText }, set: model.editCode),
                hasError: !model.codeError.isEmpty,
                label: text(LoginKeys.codeLabel),
                identifier: "login.code",
                doneTitle: text(LoginKeys.keyboardDone),
                focused: $codeFocused
            )
            // 钉底期间被底栏挡住时滚到栏上沿以上 16pt（FU-LOGIN-KEYBOARD-AVOID-ios r4）；不占布局
            .accessibilityFocused($codeAccessibilityFocused)
            .couliAnnounceThenFocus(model.codeUnavailable ? "" : model.codeError, trigger: model.codeErrorCount,
                                    focusProbeID: "login.code")
            .disabled(model.codeUnavailable || model.sending || model.loginRateLimited)
            .keyboardPrimaryAnchor(Self.codeAnchor, extends: KeyboardPrimary.margin)
            if !model.codeError.isEmpty {
                Text(verbatim: model.codeError)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.statusErrorText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 有效期内的输错回到输入框。过期时输入框不可用，留在重新获取的说明。
                    .couliAnnounceThenFocus(model.codeUnavailable ? model.codeError : "", trigger: model.codeErrorCount,
                                            focusProbeID: "login.codeError")
                    .accessibilityIdentifier("login.codeError")
            }
            if !model.sendError.isEmpty {
                sendFailure
            } else if model.sendRateLimited {
                Text(verbatim: text(LoginKeys.rateLimited))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.statusErrorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("login.resendRateLimit")
            }
            if model.submitting {
                ProgressView(text(LoginKeys.codeChecking))
                    .accessibilityIdentifier("login.checking")
            } else {
                if model.codeText.count == CodeInput.length, !model.codeUnavailable {
                    // 登录限流后只按用户明确操作再试，不因后台恢复重发。
                    CouliButton(text(LoginKeys.codeRetry), isEnabled: model.canSubmit && !model.sending,
                                fillsWidth: true, action: model.submit)
                        .accessibilityIdentifier("login.retry")
                }
                codeActions
            }
        }
        .task {
            guard !Task.isCancelled, model.step == .code, model.dialog == nil, linkedPages.isEmpty,
                  !model.codeUnavailable, !model.submitting else { return }
            codeFocused = true
        }
        .onChange(of: model.codeErrorCount) { _ in
            codeFocused = !model.codeUnavailable
        }
        .onChange(of: model.sending) { sending in
            if !sending, model.dialog == nil, !model.codeUnavailable {
                codeFocused = true
            }
        }
    }

    private var codeActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: CouliSpacing.s2) {
                codeHelp
                Spacer(minLength: 0)
                resend
            }
            VStack(spacing: CouliSpacing.s2) {
                resend
                codeHelp
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var codeHelp: some View {
        if !restricted {
            textButton(LoginKeys.codeHelp, id: "login.help", action: model.config.onHelp)
                .disabled(model.sending)
        }
    }

    /// 两步共用展示单位和文案占位符。可点击时刻始终由服务端截止时间决定。
    func waitText(_ remaining: Int, resend: Bool) -> String {
        let base = resend ? LoginKeys.codeCountdown : LoginKeys.getCodeWait
        if remaining >= 3600 {
            return model.format(base + "_hour", "h", String(1 + (remaining - 1) / 3600))
        }
        if remaining > LoginViewModel.waitSecondsShown {
            return model.format(base + "_min", "m", String(1 + (remaining - 1) / 60))
        }
        return model.format(base, "n", String(remaining))
    }

    @ViewBuilder private var resend: some View {
        if model.resendCountdown > 0 {
            Text(verbatim: waitText(model.resendCountdown, resend: true))
                .couliFont(.body, monospacedDigits: true)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("login.countdown")
        } else if model.sending {
            ProgressView(text(LoginKeys.codeSending))
        } else {
            textButton(LoginKeys.codeResend, id: "login.resend", action: model.requestCode)
                .disabled(model.sendRateLimited || model.submitting)
        }
    }

    // MARK: - 弹窗

    var dialog: CouliDialog {
        switch model.dialog {
        case let .blocked(titleKey), let .sendBlocked(titleKey):
            CouliDialog(
                title: text(titleKey),
                message: text(model.dialog == .sendBlocked(titleKey)
                    ? LoginKeys.sendRiskDescription : LoginKeys.riskBlockedDesc),
                // 读屏「返回」手势等同【我知道了】，不走申诉 / 客服（FU-IOS-A11Y-01）
                onEscape: { model.dialog = nil },
                primary: CouliDialogAction(text(LoginKeys.riskBlockedOK)) { model.dialog = nil },
                secondary: CouliDialogAction(text(LoginKeys.appeal)) {
                    model.dialog = nil
                    model.config.onCustomerService()
                }
            )
        case let .oauthBlocked(titleKey):
            // 第三方登录 44001（共性第 5 条）：对应文案 + 统一客服出口的申诉入口；不套用短信注册的专用说明句
            CouliDialog(
                title: text(titleKey),
                onEscape: { model.dialog = nil },
                primary: CouliDialogAction(text(LoginKeys.riskBlockedOK)) { model.dialog = nil },
                secondary: CouliDialogAction(text(LoginKeys.appeal)) {
                    model.dialog = nil
                    model.config.onCustomerService()
                }
            )
        case .deletionProcessing:
            CouliDialog(
                title: text(LoginKeys.deletionTitle),
                message: text(LoginKeys.deletionBody),
                onEscape: { model.dialog = nil },
                primary: CouliDialogAction(text(LoginKeys.deletionOK)) { model.dialog = nil },
                secondary: CouliDialogAction(text(LoginKeys.deletionCS)) {
                    model.dialog = nil
                    model.config.onCustomerService()
                }
            )
        default:
            // LoginAgreeConfirm（共性 8）：正文里的《用户协议》《隐私政策》是两个可点、读屏可单独聚焦的链接（各 44pt 命中区）。
            CouliDialog(
                title: text(LoginKeys.confirmTitle),
                titleTrailing: text(LoginKeys.confirmTitleTrailing),
                centeredTitle: true,
                fitSecondaryTitle: true,
                // 读屏「返回」手势等同【取消】：不算同意、不发码
                onEscape: model.cancelAgreement,
                primary: CouliDialogAction(text(model.consentPurpose.titleKey), action: model.confirmAgreement),
                secondary: CouliDialogAction(text(LoginKeys.confirmCancel), action: model.cancelAgreement)
            ) {
                confirmText
            }
        }
    }

    private var confirmText: some View {
        let body = text(model.consentPurpose.bodyKey)
        let terms = text(LoginKeys.agreeAgreement)
        let privacy = text(LoginKeys.agreePrivacy)
        let notice = body.range(of: privacy).map { String(body[$0.upperBound...].drop(while: {
            $0.isPunctuation || $0.isWhitespace
        })) } ?? body
        return VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            CouliFlowLayout(horizontalSpacing: 0, verticalSpacing: 0) {
                agreementDocument(terms, type: LoginViewModel.agreementType)
                agreementDocument(privacy, type: LoginViewModel.privacyType)
            }
            if !restricted, !notice.isEmpty {
                Text(verbatim: notice)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            guard let document = model.returningFromAgreement else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, model.dialog == .agreeConfirm else { return }
            selectedDocument = document
            model.returningFromAgreement = nil
        }
    }

    private func agreementDocument(_ title: String, type: String) -> some View {
        AgreementLinkButton(title: title, id: "login.confirm." + type) {
            model.openAgreementFromConfirm(type)
        }
        .accessibilityFocused($selectedDocument, equals: type)
    }
}
