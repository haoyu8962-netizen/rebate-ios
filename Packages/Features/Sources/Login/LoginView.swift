import DesignSystem
import SwiftUI
import UIKit

/// Login-v2。手机号步确认协议，只有用户明确带来的待绑定码才显示在此处。
/// 验证码步输满提交，保留返回、纠错、重发和帮助。
public struct LoginView: View {
    @StateObject var model: LoginViewModel
    @AccessibilityFocusState var titleFocused: Bool
    @AccessibilityFocusState var getCodeFocused: Bool
    @FocusState var codeFocused: Bool
    @FocusState var phoneFocused: Bool
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    /// 软键盘是否弹起（keyboardWillShow / keyboardWillHide 维护）；读屏是否开启（voiceOverStatusDidChange 实时更新）。
    /// 两者决定当前步主按钮是否钉到键盘上方（FU-LOGIN-KEYBOARD-AVOID-ios r3，见 LoginView+Keyboard.swift）。
    @State var keyboardShown = false
    @State var voiceOverRunning = false
    /// 钉底栏实测上沿（全局坐标；r4 输入框按需滚到它以上）。
    @State var pinnedBarTop: CGFloat?

    static let voiceOverChanged = UIAccessibility.voiceOverStatusDidChangeNotification

    /// 内容列的最大宽度（大屏居中；手机宽度下不起作用）。
    static let maxContentWidth = CouliPendingTokenMetric.loginColumnWidth

    public init(config: LoginPageConfig) {
        _model = StateObject(wrappedValue: LoginViewModel(config: config))
    }

    var restricted: Bool {
        model.config.restricted
    }

    func text(_ key: String) -> String {
        model.text(key)
    }

    public var body: some View {
        VStack(spacing: 0) {
            topBar.behindLoginDialog(model.dialog == .agreeConfirm)
            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        if model.step == .code {
                            codeStep
                        } else {
                            phoneStep
                        }
                    }
                    .padding(.horizontal, CouliSpacing.s4)
                    .padding(.bottom, CouliSpacing.s6)
                    // 共性 17：大屏（宽度 ≥ 600pt）上内容限宽并水平居中（03 §10.4）。
                    .frame(maxWidth: Self.maxContentWidth)
                    .frame(maxWidth: .infinity)
                    .keyboardContentTop(Self.topAnchor)
                }
                // 大字或验证码步的拖动距离短，交互式拖拽可能只收起一部分数字键盘。
                .scrollDismissesKeyboard(model.step == .code || dynamicTypeSize.isAccessibilitySize
                    ? .immediately : .interactively)
                // FU-LOGIN-KEYBOARD-AVOID-ios（D10-2458）：键盘弹起期间当前步主按钮钉在键盘上方；不钉时底栏为空、不占高度
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    pinnedPrimaryBar
                }
                // 钉底后正在输入的框被底栏挡住时滚到栏上沿以上（r4）；收起键盘滚回顶部
                .keyboardPrimaryScroll(proxy, target: inputAnchor, top: Self.topAnchor, active: inputScrollActive,
                                       barTop: primaryPinned ? pinnedBarTop : nil)
            }
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
        .couliNumericKeyboardDone(text(LoginKeys.keyboardDone), active: phoneFocused || codeFocused) {
            phoneFocused = false
            codeFocused = false
        }
        .modifier(CouliConfirmation(
            request: model.loginNotice, textFor: model.noticeText,
            restore: model.step == .code ? $titleFocused : $getCodeFocused,
            cancel: { model.handleNotice($0, contact: false) },
            confirm: { model.handleNotice($0, contact: true) }
        ))
        // 含可点正文的弹窗放在系统提醒外层，避免空提醒把读屏焦点还给遮罩后的表单。
        .couliDialog(
            isPresented: model.dialog == .agreeConfirm,
            restoreFocusTo: model.step == .code ? $titleFocused : $getCodeFocused
        ) {
            agreementDialog
        }
        .couliToast($model.toast)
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
            model.appeared()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                titleFocused = true
            }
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("login.page")
    }

    // MARK: - 顶栏

    var topBar: some View {
        HStack {
            Button(action: model.closeOrBack) {
                CouliIconView(model.step == .code ? .back : .close)
                    .foregroundColor(CouliColor.textPrimary)
                    .couliHitTarget()
            }
            .buttonStyle(CouliPlainButtonStyle())
            .accessibilityLabel(Text(verbatim: text(model.step == .code ? LoginKeys.back : LoginKeys.close)))
            .accessibilityIdentifier("login.close")
            Spacer()
        }
        .padding(.leading, CouliSpacing.s2)
        .padding(.trailing, CouliSpacing.s3)
        .loginTopBarChrome()
    }

    // MARK: - 手机号步

    var phoneStep: some View {
        VStack(spacing: CouliSpacing.s5) {
            VStack(spacing: CouliSpacing.s4) {
                // D10-2762：按 Login-v2 稿用应用图标式 Logo（design/app-icon 正式件，狸橙圆角方块 + 白色图形），
                // 56×56 定死、不随字号放大；不给读屏文本，读屏跳过
                CouliLogo(.appIcon)
                    .frame(width: CouliPendingTokenMetric.loginLogo, height: CouliPendingTokenMetric.loginLogo)
                Text(verbatim: text(LoginKeys.title))
                    .couliFont(.heading, weight: .couliBold)
                    .foregroundColor(CouliColor.textPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                    .accessibilityIdentifier("login.title")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, CouliSpacing.s4)
            pendingInvite
            phoneField
            agreementRow
                .keyboardRelatedControl("login.keyboard.agreementRow")
            // 键盘收起时【获取验证码】在协议行之下（原位）；键盘弹起时移到底栏，这里不渲染，同一时刻只有一个实例
            if !primaryPinned {
                getCodeButton
            }
            if model.canContinueCode {
                // 共性 16：「继续输入验证码」独立入口，不以能否重发为条件。
                textButton(LoginKeys.codeContinue, id: "login.continueCode", action: model.continueCode)
            }
            Spacer(minLength: CouliSpacing.s8)
            if !model.providers.isEmpty {
                ThirdPartyArea(model: model)
            }
            helpEntry
        }
    }

    @ViewBuilder var helpEntry: some View {
        if !restricted {
            textButton(LoginKeys.help, id: "login.help", action: model.config.onHelp)
        }
    }

    func textButton(_ key: String, id: String, action: @escaping () -> Void) -> some View {
        Self.textButton(label: text(key), id: id, action: action)
    }

    static func textButton(label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: label)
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
