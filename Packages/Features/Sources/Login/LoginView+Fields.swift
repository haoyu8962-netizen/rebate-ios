import DesignSystem
import SwiftUI

/// 登录页的输入区：手机号、协议行、邀请码、第三方登录位置。
extension LoginView {
    var phoneField: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            Text(verbatim: text(LoginKeys.phoneLabel))
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .accessibilityHidden(true)
            // 共用手机号组件（D10-1223）：与绑定手机号页同一个；非空即显示清除按钮
            PhoneNumberField(
                text: Binding(get: { model.phoneText }, set: model.setPhone),
                prefix: text(LoginKeys.phonePrefix),
                placeholder: text(LoginKeys.phonePlaceholder),
                label: text(LoginKeys.phoneLabel),
                clearLabel: text(LoginKeys.phoneClear),
                identifier: "login.phone",
                focus: $phoneFocused,
                focusValue: true,
                error: !model.phoneError.isEmpty,
                showsClear: !model.phoneText.isEmpty,
                onClear: model.clearPhone
            )
            // 钉底期间被底栏挡住时滚到栏上沿以上 16pt（FU-LOGIN-KEYBOARD-AVOID-ios r4）；不占布局
            .keyboardPrimaryAnchor(Self.phoneAnchor, extends: KeyboardPrimary.margin)
            if !model.phoneError.isEmpty {
                Text(verbatim: model.phoneError)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.statusErrorText)
                    .fixedSize(horizontal: false, vertical: true)
                    // 出错立即播报，播完读屏焦点移到这一行（FU-IOS-A11Y-03）
                    .couliAnnounceThenFocus(model.phoneError, trigger: model.phoneErrorCount,
                                            focusProbeID: "login.phoneError")
                    .accessibilityIdentifier("login.phoneError")
            }
            if model.phoneError.isEmpty, model.sendRateLimited {
                // 发码 42901 限流期内常驻（D10-2767 ②，Login-v2「输入框下『操作太频繁，请稍后再试』」）：限流走完自动消失，
                // 换号按新号码重算。出现时不另播报、不移焦（收到 42901 的那一下有轻提示播报；关页重进不抢标题焦点）。
                Text(verbatim: text(LoginKeys.rateLimited))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.statusErrorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("login.rateLimitNotice")
            }
        }
    }

    /// 源文案取契约整句，只把两处协议名变成可独立聚焦的链接。自动注册说明同时作为勾选框的读屏提示。
    var agreementRow: some View {
        let copy = LoginTerms(text(LoginKeys.agreeText), texts: model.config.texts)
        return CouliFlowLayout(horizontalSpacing: 0, verticalSpacing: 0) {
            Button(action: model.toggleAgreement) {
                HStack(spacing: CouliSpacing.s3) {
                    CouliCheckGlyph(checked: model.agreed)
                    Text(verbatim: copy.prefix)
                        .couliFont(.footnote)
                        .foregroundColor(CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minHeight: CouliHitTarget.minimum)
                .contentShape(Rectangle())
            }
            .buttonStyle(CouliPlainButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: copy.prefix))
            .accessibilityHint(Text(verbatim: copy.hint))
            .accessibilityAddTraits(model.agreed ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.toggleAgreement() }
            .accessibilityIdentifier("login.agreeCheckbox")
            .keyboardRelatedControl("login.keyboard.agreementCheck")
            AgreementLinkButton(title: copy.agreement, id: "login.link.agreement") {
                model.config.onAgreement(LoginViewModel.agreementType)
            }
            if !copy.between.isEmpty {
                PlainPiece(copy.between)
            }
            HStack(spacing: 0) {
                AgreementLinkButton(title: copy.privacy, id: "login.link.privacy") {
                    model.config.onAgreement(LoginViewModel.privacyType)
                }
                PlainPiece(copy.punctuation)
            }
            Text(verbatim: copy.hint)
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, CouliCheckGlyph.baseSize + CouliSpacing.s3)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var pendingInvite: some View {
        LoginInviteBanner(model: model)
    }
}

/// 手机号页和运营商授权页共用的 App 自有视图。邀请码、奖励与移除操作不写入供应商配置。
public struct LoginInviteBanner: View {
    @ObservedObject var model: LoginViewModel

    public var body: some View {
        if let row = model.pendingInviteRow {
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: 0) {
                    Text(verbatim: model.format(row.textKey, "code", row.code))
                        .couliFont(.footnote)
                        .foregroundColor(CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("login.pendingInvite")
                    LoginView.textButton(label: model.text(row.removeKey), id: "login.removeInvite",
                                         action: model.removePendingInvite)
                }
                if let reward = model.inviteReward, !reward.isEmpty {
                    Text(verbatim: reward)
                        .couliFont(.footnote)
                        .foregroundColor(CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("login.inviteReward")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
