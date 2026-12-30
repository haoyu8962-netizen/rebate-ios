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
                placeholder: text(LoginKeys.phonePlaceholder),
                label: text(LoginKeys.phoneLabel),
                clearLabel: text(LoginKeys.phoneClear),
                identifier: "login.phone",
                focus: $phoneFocused,
                focusValue: true,
                error: !model.phoneError.isEmpty,
                locked: model.sending,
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
            if model.phoneError.isEmpty, !model.sendError.isEmpty {
                sendFailure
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

    /// 协议行（BR-ID-04；A11yFocusLogin 第 6–8 项、A11yHitLogin；共性 6）：放不下时换行——「复选框 +『我已阅读
    /// 并同意』」是一个读屏单元、一个命中区（选中态，名称读整句声明），点它切换勾选；《用户协议》《隐私政策》是两个
    /// 独立链接，各自至少 44pt 命中区。窄屏、大字号时整节换行，命中区不重叠。
    var agreementRow: some View {
        ViewThatFits(in: .horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    agreementCheck()
                    userAgreementLink
                    privacyLink()
                }
                .fixedSize()
                agreementNotice(inset: agreementInset)
            }
            // 勾选行文字贴命中区下沿，与下一行链接靠近；各行命中区仍是 44pt 且不重叠
            VStack(alignment: .leading, spacing: 0) {
                agreementCheck(alignment: .bottom)
                HStack(spacing: 0) {
                    userAgreementLink
                    privacyLink()
                }
                .fixedSize()
                .padding(.leading, agreementInset)
                agreementNotice(inset: agreementInset)
            }
            stackedAgreement(inset: agreementInset)
            // 最大字号的窄屏上，缩进后链接会从中间折断：改为与勾选圆左对齐
            stackedAgreement(inset: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 两个链接也放不下一行：末行链接文字贴上沿，说明紧接文字而不是命中区下沿，各行疏密一致。
    private func stackedAgreement(inset: CGFloat) -> some View {
        // 上面几行的行距由 44pt 命中区撑开，说明补上同样的空档；文字高过命中区时不再需要
        let line = UIFont.systemFont(ofSize: agreementFontSize).lineHeight
        let gap = max((CouliHitTarget.minimum - line) / 2, 0)
        return VStack(alignment: .leading, spacing: 0) {
            agreementCheck(alignment: .bottom, lineSpacing: gap)
            userAgreementLink
                .padding(.leading, inset)
            ZStack(alignment: .topLeading) {
                privacyLink(alignment: .top)
                    .padding(.leading, inset)
                VStack(alignment: .leading, spacing: gap) {
                    // 只占链接文字的高度
                    Text(verbatim: text(LoginKeys.agreePrivacy))
                        .couliFont(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, inset)
                        .hidden()
                    agreementNotice(inset: inset, lineSpacing: gap)
                }
                .allowsHitTesting(false)
            }
        }
    }

    private var agreementInset: CGFloat {
        agreementGlyphSize + agreementGap
    }

    @ViewBuilder
    private func agreementNotice(inset: CGFloat, lineSpacing: CGFloat? = nil) -> some View {
        if !registrationNotice.isEmpty {
            Text(verbatim: registrationNotice)
                .transformEnvironment(\.lineSpacing) { $0 = lineSpacing ?? $0 }
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, inset)
                // 说明可以换行，不参与上面「一行放不放得下」的判断
                .frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func agreementCheck(alignment: Alignment = .center, lineSpacing: CGFloat? = nil) -> some View {
        Button(action: model.toggleAgreement) {
            HStack(spacing: agreementGap) {
                CouliCheckGlyph(checked: model.agreed)
                Text(verbatim: text(LoginKeys.agreePrefix))
                    .transformEnvironment(\.lineSpacing) { $0 = lineSpacing ?? $0 }
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: CouliHitTarget.minimum, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityElement(children: .ignore)
        // 名称就是整句声明：读屏提示可被用户关掉，自动注册说明不能只放在提示里
        .accessibilityLabel(Text(verbatim: agreementStatement))
        .accessibilityAddTraits(model.agreed ? [.isButton, .isSelected] : .isButton)
        // 合并成一项后按钮自带的默认动作不再保证保留（读屏双击只能靠模拟点按）：显式给默认动作 = 切换勾选
        .accessibilityAction { model.toggleAgreement() }
        .accessibilityIdentifier("login.agreeCheckbox")
    }

    private var userAgreementLink: some View {
        HStack(spacing: 0) {
            AgreementLinkButton(title: text(LoginKeys.agreeAgreement), id: "login.link.agreement") {
                model.config.onAgreement(LoginViewModel.agreementType)
            }
            PlainPiece(text(LoginKeys.agreeAnd))
        }
    }

    private func privacyLink(alignment: Alignment = .center) -> some View {
        AgreementLinkButton(title: text(LoginKeys.agreePrivacy), id: "login.link.privacy", alignment: alignment) {
            model.config.onAgreement(LoginViewModel.privacyType)
        }
    }

    /// 勾选框的读屏名称：普通登录读契约整句（含自动注册说明），受限登录只到两份协议。
    private var agreementStatement: String {
        guard restricted else { return text(LoginKeys.agreeText) }
        return [LoginKeys.agreePrefix, LoginKeys.agreeAgreement, LoginKeys.agreeAnd, LoginKeys.agreePrivacy]
            .map(text).joined()
    }

    /// 自动注册的告知取自当前契约的整句，与链接分开布局但不重复播报。
    var registrationNotice: String {
        guard !restricted else { return "" }
        let full = text(LoginKeys.agreeText)
        guard let start = full.range(of: text(LoginKeys.agreePrivacy))?.upperBound else { return full }
        return String(full[start...].drop(while: { $0.isPunctuation || $0.isWhitespace }))
    }

    var sendFailure: some View {
        Text(verbatim: model.sendError)
            .couliFont(.footnote)
            .foregroundColor(CouliColor.statusErrorText)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("login.sendError")
    }

    /// 首页确认过的待绑定码和登录请求读取同一份内存记录。可移除，不能在这里另填一份。
    func pendingInvite(_ row: PendingInviteRow) -> some View {
        let summary = Text(verbatim: model.format(row.textKey, "code", row.code))
            .couliFont(.footnote)
            .foregroundColor(CouliColor.textSecondary)
            .accessibilityIdentifier("login.pendingInvite")
        let remove = textButton(row.removeKey, id: "login.removeInvite") {
            model.removePendingInvite(matching: row.code)
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: CouliSpacing.s2) {
                summary.fixedSize()
                remove.fixedSize()
            }
            VStack(spacing: 0) {
                summary.fixedSize(horizontal: false, vertical: true)
                remove
            }
        }
    }
}
