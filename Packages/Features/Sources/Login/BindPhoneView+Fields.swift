import DesignSystem
import SwiftUI

/// 绑手机页的表单区：手机号、验证码与【获取验证码】（从 BindPhoneView.swift 拆出）。
extension BindPhoneView {
    // MARK: - 表单

    var phoneStep: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            if !dynamicTypeSize.isAccessibilitySize {
                phoneNotes
            }
            if let card = controller.pending {
                BindPendingCardView(card: card, controller: controller, texts: texts)
            }
            phoneField
                .couliCard()
            if controller.resendRemaining > 0 {
                Text(verbatim: countdown)
                    .couliFont(.footnote, monospacedDigits: true)
                    .foregroundColor(CouliColor.textSecondary)
                    .accessibilityIdentifier("bindPhone.countdown")
            }
            if dynamicTypeSize.isAccessibilitySize {
                phoneNotes
            }
        }
        .padding(.top, CouliSpacing.s2)
    }

    @ViewBuilder private var phoneNotes: some View {
        Text(verbatim: text("invite.bind_phone_guide.benefit"))
            .couliFont(.body)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        mergeHint
    }

    private var mergeHint: some View {
        HStack(alignment: .top, spacing: CouliSpacing.s2) {
            CouliIconView(.info, size: CouliComponentMetric.iconMedium)
                .foregroundColor(CouliColor.textSecondary)
                .accessibilityHidden(true)
            Text(verbatim: text("invite.bind_phone_guide.merge_hint"))
                .couliFont(.body)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(CouliSpacing.s3)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous).fill(CouliColor.backgroundMuted)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("bindPhone.info")
    }

    var locked: Bool {
        controller.inputsLocked || controller.submitting
    }

    static func singleLine(_ value: String) -> String {
        value.filter { !$0.isNewline }
    }

    var phoneField: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            Text(verbatim: text(LoginKeys.phoneLabel))
                .couliFont(.body)
                .foregroundColor(CouliColor.textSecondary)
                .accessibilityHidden(true)
            // 共用手机号组件（D10-1223）：单行、号码不在中间断；清除按钮只在聚焦且非空时出现（适配稿，未聚焦时不占号码的宽度）
            PhoneNumberField(
                text: Binding(get: { controller.phone }, set: { controller.setPhone(Self.singleLine($0)) }),
                prefix: text(LoginKeys.phonePrefix),
                placeholder: text(LoginKeys.phonePlaceholder),
                label: text(LoginKeys.phoneLabel),
                clearLabel: text(LoginKeys.phoneClear),
                identifier: "bindPhone.phone",
                focus: $focus,
                focusValue: .phone,
                hint: controller.phoneError ?? "",
                error: controller.phoneError != nil,
                locked: locked,
                showsClear: focus == .phone && !controller.phone.isEmpty && !locked,
                onClear: controller.clearPhone
            )
            // 定位含 +86 的整个输入框，避免大字时整张卡片的标签、留白或错误行挤掉输入区。
            .keyboardPrimaryAnchor(Self.fieldAnchor, extends: KeyboardPrimary.margin)
            if let error = controller.phoneError {
                Text(verbatim: error)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.statusErrorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityFocused($a11y, equals: .phoneError)
                    .accessibilityIdentifier("bindPhone.phoneError")
            }
        }
    }

    private var countdown: String {
        LoginWaitCopy.format(seconds: controller.resendRemaining, first: false, texts: texts)
    }

    var bottomBar: some View {
        Group {
            if guided {
                if dynamicTypeSize.isAccessibilitySize || controller.canReopenCode {
                    VStack(spacing: CouliSpacing.s2) {
                        advanceButton
                        skipButton
                    }
                } else {
                    HStack(spacing: CouliSpacing.s3) {
                        skipButton
                        advanceButton
                    }
                }
            } else {
                advanceButton
            }
        }
        .keyboardPinnedBar()
        .onPreferenceChange(KeyboardBarTopKey.self) { barTop = $0 }
    }

    private var skipButton: some View {
        CouliButton(text("invite.bind_phone_guide.skip"), kind: .secondary,
                    isEnabled: !controller.submitting && !controller.pendingBusy, fillsWidth: true,
                    action: controller.back)
            .accessibilityIdentifier("bindPhone.skip")
    }

    private var advanceButton: some View {
        CouliButton(
            text(controller.canReopenCode ? LoginKeys.codeContinue : LoginKeys.getCode),
            isLoading: controller.sending, isEnabled: controller.canAdvance,
            fillsWidth: true, action: controller.advanceFromPhone
        )
        .overlay {
            if !controller.canAdvance {
                RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                    .strokeBorder(CouliColor.borderControl, lineWidth: CouliComponentMetric.controlBorderWidth)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("bindPhone.getCode")
    }

    var codeStep: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            Text(verbatim: texts.format(LoginKeys.codeSentTo, [
                "phone": controller.normalizedPhone.map(PhoneNumber.masked) ?? "",
            ]))
            .couliFont(.body)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("bindPhone.sentTo")
            VerificationCodeField(
                text(LoginKeys.codeLabel), text: Binding(get: { controller.code }, set: controller.inputCode),
                focused: $codeFocused, count: CodeInput.length, hasError: controller.codeError != nil
            )
            .accessibilityIdentifier("bindPhone.code")
            .disabled(!controller.acceptsDigits)
            .keyboardPrimaryAnchor(Self.fieldAnchor, extends: KeyboardPrimary.margin)
            if let error = controller.codeError {
                Text(verbatim: error)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.statusErrorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityFocused($a11y, equals: .codeError)
                    .accessibilityIdentifier("bindPhone.codeError")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: CouliSpacing.s2) {
                    helpButton.fixedSize()
                    Spacer(minLength: 0)
                    resendButton.fixedSize()
                }
                VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                    helpButton
                    resendButton
                }
            }
            if controller.submitting || controller.sending {
                ProgressView().accessibilityIdentifier("bindPhone.busy")
            }
        }
        .padding(.top, CouliSpacing.s4)
        .onAppear { codeFocused = controller.dialog == nil }
    }

    private var helpButton: some View {
        Button(action: controller.helpWithSMS) {
            Text(verbatim: text(LoginKeys.codeHelp))
                .couliFont(.body)
                .foregroundColor(CouliColor.brandEmphasis)
                .couliHitTarget()
        }
        .buttonStyle(CouliPlainButtonStyle())
        .disabled(controller.submitting)
        .accessibilityIdentifier("bindPhone.codeHelp")
    }

    private var resendButton: some View {
        let enabled = controller.acceptsDigits && controller.canSendCode
        return Button(action: controller.resend) {
            Text(verbatim: controller.resendRemaining > 0 ? countdown : text(LoginKeys.codeResend))
                .couliFont(.body, monospacedDigits: true)
                .foregroundColor(enabled ? CouliColor.brandEmphasis : CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .couliHitTarget()
        }
        .buttonStyle(CouliPlainButtonStyle())
        .disabled(!enabled)
        .accessibilityIdentifier("bindPhone.resend")
    }
}
