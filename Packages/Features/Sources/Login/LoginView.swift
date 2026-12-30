import DesignSystem
import SwiftUI
import UIKit

/// 短信登录页（Login / LoginAgreeConfirm / LoginCode / LoginCodeBlocked / LoginCodeInvite / LoginSessionExpired /
/// LoginDeletionProcessing 画板）。读屏顺序为关闭 → 标题 → 手机号 → 清除 → 协议复选框
/// （提示为自动注册说明）→《用户协议》→《隐私政策》→ 获取验证码 → 其他登录方式 → 第三方按钮 → 登录遇到问题；
/// 品牌方块是装饰。进入页面焦点落在标题，不自动弹键盘。
public struct LoginView: View {
    @StateObject var model: LoginViewModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) var agreementGlyphSize = CouliCheckGlyph.baseSize
    @ScaledMetric(relativeTo: .footnote) var agreementFontSize = CouliTextStyle.footnote.baseSize
    let linkedPages: [UUID]
    let onReturn: ([UUID]) -> Void
    let linkedPage: (UUID) -> AnyView
    @AccessibilityFocusState var titleFocused: Bool
    @AccessibilityFocusState var getCodeFocused: Bool
    @AccessibilityFocusState var codeAccessibilityFocused: Bool
    @AccessibilityFocusState var selectedDocument: String?
    @State var codeFocused = false
    @FocusState var phoneFocused: Bool
    /// 软键盘是否弹起（keyboardWillShow / keyboardWillHide 维护）；读屏是否开启（voiceOverStatusDidChange 实时更新）。
    /// 两者决定当前步主按钮是否钉到键盘上方（FU-LOGIN-KEYBOARD-AVOID-ios r3，见 LoginView+Keyboard.swift）。
    @State var keyboardShown = false
    @State var voiceOverRunning = false
    /// 钉底栏实测上沿（全局坐标；r4 输入框按需滚到它以上）。
    @State var pinnedBarTop: CGFloat?

    static let voiceOverChanged = UIAccessibility.voiceOverStatusDidChangeNotification

    /// 内容列的最大宽度（大屏居中；手机宽度下不起作用）。
    static let maxContentWidth: CGFloat = 560

    public init(config: LoginPageConfig, linkedPages: [UUID] = [],
                onReturn: @escaping ([UUID]) -> Void = { _ in },
                linkedPage: @escaping (UUID) -> AnyView = { _ in AnyView(EmptyView()) }) {
        _model = StateObject(wrappedValue: LoginViewModel(config: config))
        self.linkedPages = linkedPages
        self.onReturn = onReturn
        self.linkedPage = linkedPage
    }

    var restricted: Bool {
        model.config.restricted
    }

    var formInset: CGFloat {
        typeSize.isAccessibilitySize ? CouliSpacing.s4 : CouliSpacing.s6
    }

    var agreementGap: CGFloat {
        typeSize.isAccessibilitySize ? CouliSpacing.s2 : CouliSpacing.s3
    }

    func text(_ key: String) -> String {
        model.text(key)
    }

    public var body: some View {
        loginNavigation
            .couliDialog(
                isPresented: model.dialog != nil,
                restoreFocusTo: model.step == .code ? $codeAccessibilityFocused : $getCodeFocused
            ) {
                dialog
            }
            .couliToast($model.toast, reservesSpace: true)
            .onChange(of: linkedPages.isEmpty) { visible in
                if visible {
                    model.appeared()
                } else {
                    phoneFocused = false
                    codeFocused = false
                    model.disappeared()
                }
            }
            .onChange(of: phoneFocused) { focused in
                if !focused {
                    model.validatePhoneOnBlur()
                }
            }
            .onChange(of: model.dialog) { dialog in
                if dialog != nil {
                    phoneFocused = false
                    codeFocused = false
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardShown = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardShown = false
                pinnedBarTop = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: Self.voiceOverChanged)) { _ in
                voiceOverRunning = UIAccessibility.isVoiceOverRunning
            }
            .onAppear {
                voiceOverRunning = UIAccessibility.isVoiceOverRunning
                if linkedPages.isEmpty {
                    model.appeared()
                }
            }
            .task {
                guard model.dialog == nil, model.step == .phone else { return }
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled, model.dialog == nil, model.step == .phone, !phoneFocused else { return }
                titleFocused = true
            }
            .onDisappear {
                model.disappeared()
            }
            // D10-2767：收到 42901 / 发码限流走完各播报一次（不逐秒播报）；排队等当前朗读结束，不打断（同 ToastAnnouncement.post）
            .onChange(of: model.announcementCount) { _ in
                let announcement = NSAttributedString(
                    string: model.announcement,
                    attributes: [.accessibilitySpeechQueueAnnouncement: true]
                )
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
    }

    // MARK: - 手机号步

    var phoneStep: some View {
        let compact = keyboardShown && model.step == .phone
        let logoSide = compact ? CouliHitTarget.minimum : CouliSpacing.s16
        return VStack(spacing: compact ? CouliSpacing.s3 : CouliSpacing.s5) {
            VStack(spacing: CouliSpacing.s2) {
                CouliLogo(.appIcon)
                    .frame(width: logoSide, height: logoSide)
                    .padding(.bottom, compact ? 0 : CouliSpacing.s2)
                CouliPhraseText(text(restricted ? LoginKeys.restrictedTitle : LoginKeys.title),
                                breakingBefore: restricted ? nil : text(LoginKeys.titleTrailing))
                    .couliFont(.heading, weight: .couliBold)
                    .foregroundColor(CouliColor.textPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                    .accessibilityIdentifier("login.title")
                if !restricted {
                    CouliPhraseText(text(LoginKeys.subtitle), breakingBefore: text(LoginKeys.subtitleTrailing))
                        .couliFont(.body)
                        .foregroundColor(CouliColor.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("login.subtitle")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, compact ? CouliSpacing.s1 : CouliSpacing.s6)
            .padding(.bottom, compact ? 0 : CouliSpacing.s4)
            if let invite = model.pendingInviteRow {
                pendingInvite(invite)
                    .disabled(model.sending || model.oauthProvider != nil)
            }
            phoneField
            agreementRow
                .disabled(model.sending)
            // 键盘收起时【获取验证码】在协议行之下（原位）；键盘弹起时移到底栏，这里不渲染，同一时刻只有一个实例
            if !primaryPinned {
                getCodeButton
            }
            if model.canContinueCode, !model.resumeIsPrimary {
                // 冷却结束但旧码仍有效时，继续输入和获取新码是两个不同动作。
                textButton(LoginKeys.codeContinue, id: "login.continueCode", action: model.continueCode)
            }
            // 正在输入时不把“其他登录方式”分隔线留在短信主按钮上方。读屏模式保持完整顺序。
            if !primaryPinned {
                if !model.providers.isEmpty {
                    ThirdPartyArea(model: model)
                }
                helpEntry
                    .disabled(model.sending)
            }
        }
    }

    @ViewBuilder var helpEntry: some View {
        if !restricted {
            textButton(LoginKeys.help, id: "login.help", action: model.config.onHelp)
        }
    }

    func textButton(_ key: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: text(key))
                .couliFont(.body, weight: .couliMedium)
                .foregroundColor(CouliColor.brandEmphasis)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, CouliSpacing.s2)
                .couliHitTarget()
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityIdentifier(id)
    }
}
