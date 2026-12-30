import DesignSystem
import SwiftUI

/// 验证码输入复用登录页的单个系统输入框。提交只由完整输入或明确的失败重试触发。
extension BindPhoneView {
    var codeField: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            if let phone = controller.normalizedPhone {
                delivery(to: PhoneNumber.masked(phone))
            }
            Text(verbatim: text("bind_phone.code.auto"))
                .couliFont(.body)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("bindPhone.codeHint")
            codeInput
            if let error = controller.codeError {
                Text(verbatim: error)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.statusErrorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityFocused($a11y, equals: .codeError)
                    .accessibilityIdentifier("bindPhone.codeError")
            }
            if controller.submitting || controller.pendingBusy {
                checking
            } else {
                if controller.code.count == CodeInput.length, !controller.codeExpired, controller.dialog == nil {
                    retry
                }
                codeActions
            }
        }
    }

    var checking: some View {
        ProgressView(text("bind_phone.code.checking"))
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("bindPhone.checking")
    }

    private func delivery(to masked: String) -> some View {
        let message = Text(verbatim: controller.deliveryText(to: masked))
            .couliFont(.body)
            .foregroundColor(CouliColor.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("bindPhone.delivery")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: CouliSpacing.s2) {
                message
                Spacer(minLength: 0)
                editPhone
            }
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                message
                editPhone
            }
        }
    }

    private var editPhone: some View {
        textButton("bind_phone.code.edit_phone", id: "bindPhone.editPhone") {
            guard canAct else { return }
            dismissKeyboard()
            controller.editPhone()
            guard !codeStep, !locked else { return }
            focus = .phone
            a11y = .phone
        }
        .disabled(controller.submitting || controller.pendingBusy)
    }

    private var codeInput: some View {
        let form = controller.formGenValue
        let hint = text("bind_phone.code.auto")
        return CouliCodeCells(
            code: Binding(get: { controller.code }, set: { value in
                guard controller.showingCode, !controller.codeExpired else { return }
                controller.editEnteredCode(value, form: form)
            }),
            hasError: controller.codeError != nil, label: text(LoginKeys.codeLabel),
            identifier: "bindPhone.code", doneTitle: text(LoginKeys.keyboardDone),
            focused: $codeFocused, hint: controller.codeError ?? hint
        )
        .accessibilityFocused($a11y, equals: .code)
        .keyboardPrimaryAnchor(Self.codeAnchor, extends: KeyboardPrimary.margin + inputClearance)
        .disabled(!canEditCode)
    }

    private var canEditCode: Bool {
        !locked && controller.dialog == nil && !controller.submitting
            && !controller.pendingBusy && !controller.sending && !controller.codeExpired
    }

    private var retry: some View {
        let form = controller.formGenValue
        let revision = controller.codeRevValue
        return CouliButton(text("bind_phone.code.retry"),
                           isEnabled: controller.canSubmit && !controller.sending && !controller.pendingBusy,
                           fillsWidth: true) {
            guard canAct, controller.formGenValue == form, controller.codeRevValue == revision,
                  !controller.sending, !controller.codeExpired else { return }
            dismissKeyboard()
            controller.submitEnteredCode()
        }
        .accessibilityIdentifier("bindPhone.submit")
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

    private var canAct: Bool {
        controller.visibleNow && codeStep && controller.dialog == nil
            && !controller.submitting && !controller.pendingBusy
    }

    private var codeHelp: some View {
        textButton(LoginKeys.codeHelp, id: "bindPhone.help") {
            guard canAct, !controller.sending, controller.service.isCurrent(controller.owner) else { return }
            dismissKeyboard()
            controller.hooks.open("Help")
        }
        .disabled(controller.sending)
    }

    @ViewBuilder private var resend: some View {
        if controller.resendRemaining > 0 {
            countdown
        } else if controller.sending {
            ProgressView(text(LoginKeys.codeSending))
                .accessibilityIdentifier("bindPhone.sending")
        } else {
            let form = controller.formGenValue
            textButton(LoginKeys.codeResend, id: "bindPhone.resend") {
                guard canAct, controller.formGenValue == form, controller.canSendCode else { return }
                dismissKeyboard()
                controller.sendCode()
            }
            .disabled(!controller.canSendCode)
        }
    }

    private func textButton(_ key: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: text(key))
                .couliFont(.body, weight: .couliMedium)
                .foregroundColor(CouliColor.brandEmphasis)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .padding(.horizontal, CouliSpacing.s2)
                .couliHitTarget()
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityIdentifier(id)
    }
}
