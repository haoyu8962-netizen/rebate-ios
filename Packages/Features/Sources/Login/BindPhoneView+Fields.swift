import DesignSystem
import SwiftUI

/// 先输入手机号，发码成功才创建一次性验证码输入框。
extension BindPhoneView {
    var phoneStep: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            Text(verbatim: text("invite.bind_phone_guide.benefit"))
                .couliFont(.body)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("bindPhone.benefit")
            phoneField
            if controller.pendingBusy {
                checking
            }
            if controller.resendRemaining > 0 {
                countdown
            }
            infoBar
            if !pinPrimary {
                primaryButton
            }
        }
    }

    private var infoBar: some View {
        HStack(alignment: .top, spacing: CouliSpacing.s2) {
            CouliIconView(.info, size: CouliComponentMetric.iconMedium)
                .foregroundColor(CouliColor.textSecondary)
                .accessibilityHidden(true)
            Text(verbatim: text("invite.bind_phone_guide.merge_hint"))
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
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
        controller.inputsLocked
    }

    /// 粘贴带来的换行不进号码。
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
            .keyboardPrimaryAnchor(Self.inputAnchor, extends: KeyboardPrimary.margin + inputClearance)
            .accessibilityFocused($a11y, equals: .phone)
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

    /// 冷却中只有当前号码确实发过码，才能直接继续输入。限流本身不代表短信已发送。
    var primaryButton: some View {
        let resume = controller.canContinueCode
        let form = controller.formGenValue
        return CouliButton(
            text(resume ? "bind_phone.code.continue" : LoginKeys.getCode),
            isLoading: controller.sending,
            isEnabled: (resume || controller.canSendCode) && !controller.submitting && !controller.pendingBusy,
            fillsWidth: true,
            horizontalPadding: CouliSpacing.s2
        ) {
            guard controller.visibleNow, controller.formGenValue == form, !locked, !codeStep,
                  !controller.sending, !controller.submitting, !controller.pendingBusy, controller.dialog == nil else {
                return
            }
            if resume {
                guard controller.canContinueCode else { return }
                dismissKeyboard()
                controller.continueCode()
            } else if controller.canSendCode {
                dismissKeyboard()
                controller.sendCode()
            }
        }
        .accessibilityIdentifier(resume ? "bindPhone.continueCode" : "bindPhone.getCode")
    }

    var countdown: some View {
        Text(verbatim: waitText)
            .couliFont(.body, monospacedDigits: true)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("bindPhone.countdown")
    }

    private var waitText: String {
        let remaining = controller.resendRemaining
        let key = LoginKeys.codeCountdown
        if remaining >= 3600 {
            return texts.format(key + "_hour", ["h": String(1 + (remaining - 1) / 3600)])
        }
        if remaining > LoginViewModel.waitSecondsShown {
            return texts.format(key + "_min", ["m": String(1 + (remaining - 1) / 60)])
        }
        return texts.format(key, ["n": String(remaining)])
    }
}
