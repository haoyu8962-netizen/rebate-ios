import DesignSystem
import SwiftUI

/// 一个 BindPhone 导航实例（App 按 RouteDestination.id 建一份）：持有当前的页面执行器；会话换代时在同步出口作废旧执行器、按新身份重建
/// （APP-13a 共性第 6、36 条），出栈时作废。
@MainActor
public final class BindPhoneEntry: ObservableObject {
    public let id: UUID
    @Published public private(set) var controller: BindPhoneController
    private let make: (UUID) -> BindPhoneController

    public init(id: UUID, make: @escaping (UUID) -> BindPhoneController) {
        self.id = id
        self.make = make
        controller = make(id)
    }

    /// 会话 / 作用域 / 隐私 / 环境换代：旧实例作废（清空输入、倒计时、弹窗），换上按新身份建的实例。
    public func rebuild() {
        let wasVisible = controller.visible
        controller.invalidate()
        controller = make(id)
        if wasVisible {
            controller.appeared()
        }
    }

    /// 出栈（同步出口）。
    public func left() {
        controller.invalidate()
    }
}

/// 绑手机页（BindPhone / BindPhoneMerge 画板，含待确认卡 G07）。读屏顺序：返回 → 标题 → 说明 → 手机号 → 清除 → 验证码 → 获取验证码 →
/// 绑定；进入时焦点在标题。键盘弹起时底部【绑定】随键盘上移（safeAreaInset，共性第 7 条），内容区可滚动。
public struct BindPhoneScreen: View {
    @ObservedObject var entry: BindPhoneEntry
    let texts: LoginTexts

    let guided: Bool
    public init(entry: BindPhoneEntry, texts: LoginTexts, guided: Bool = false) {
        self.guided = guided
        self.entry = entry
        self.texts = texts
    }

    public var body: some View {
        BindPhoneView(controller: entry.controller, texts: texts, guided: guided)
            .id(ObjectIdentifier(entry.controller))
    }
}

struct BindPhoneView: View {
    enum Field: Hashable {
        case phone
        case phoneError
        case codeError
        case title
    }

    @ObservedObject var controller: BindPhoneController
    let texts: LoginTexts
    let guided: Bool
    @FocusState var focus: Field?
    @FocusState var codeFocused: Bool
    @AccessibilityFocusState var a11y: Field?
    /// 钉底提交栏实测上沿（全局坐标；FU-LOGIN-KEYBOARD-AVOID-ios r4）。
    @State var barTop: CGFloat?
    @Environment(\.dynamicTypeSize) var dynamicTypeSize

    func text(_ key: String) -> String {
        texts.text(key)
    }

    static let fieldAnchor = "bindPhone.input.anchor"
    static let topAnchor = "bindPhone.content.top"

    var body: some View {
        VStack(spacing: 0) {
            topBar.behindLoginDialog(merge != nil)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: CouliSpacing.s3) {
                        if controller.enteringCode {
                            codeStep
                        } else {
                            phoneStep
                        }
                        if let notice = controller.notice {
                            Text(verbatim: notice.text)
                                .couliFont(.footnote)
                                .foregroundColor(CouliColor.statusErrorText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("bindPhone.notice")
                        }
                    }
                    .padding(.horizontal, CouliSpacing.s4)
                    .padding(.top, CouliSpacing.s2)
                    .padding(.bottom, CouliSpacing.s4)
                    .frame(maxWidth: LoginView.maxContentWidth)
                    .frame(maxWidth: .infinity)
                    .keyboardContentTop(Self.topAnchor)
                }
                // 大字号的双行操作栏会压缩短屏的拖动距离，交互式收起可能把数字键盘卡在半途。
                .scrollDismissesKeyboard(controller.enteringCode || dynamicTypeSize.isAccessibilitySize
                    ? .immediately : .interactively)
                // 获取验证码已在底栏。键盘弹起时仅在手机号框超出可用区域时滚动，收起时按原位置复位。
                .keyboardPrimaryScroll(
                    proxy, target: Self.fieldAnchor, top: Self.topAnchor,
                    active: focus == .phone || codeFocused, barTop: controller.enteringCode ? nil : barTop
                )
                .onChange(of: controller.enteringCode) { code in
                    proxy.scrollTo(Self.topAnchor, anchor: .top)
                    focus = nil
                    codeFocused = code
                    a11y = .title
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !controller.enteringCode {
                bottomBar
            }
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
        .couliNumericKeyboardDone(text(LoginKeys.keyboardDone), active: focus == .phone || codeFocused) {
            focus = nil
            codeFocused = false
        }
        .modifier(CouliConfirmation(
            request: notice, textFor: noticeText,
            cancel: { controller.dismissDialog(dialogId: $0.id) },
            confirm: { request in
                if request.titleKey != nil {
                    controller.appeal(dialogId: request.id)
                } else {
                    controller.confirmAbandon(dialogId: request.id)
                }
            }
        ))
        // 含可点正文的弹窗放在系统提醒外层，避免空提醒把读屏焦点还给遮罩后的表单。
        .couliDialog(isPresented: merge != nil) {
            mergeDialog
        }
        .couliToast($controller.toast)
        .onAppear {
            controller.appeared()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                a11y = .title
            }
        }
        .onDisappear {
            controller.disappeared()
        }
        .onChange(of: controller.dialog) { dialog in
            if dialog != nil {
                codeFocused = false
                focus = nil
            } else if controller.enteringCode, !controller.submitting {
                codeFocused = true
            }
        }
        .onChange(of: controller.fieldEvent) { event in
            // 用回调给的新值（APP-12 共性第 38 条）：焦点移到对应字段的错误提示
            guard let event else { return }
            if controller.enteringCode {
                codeFocused = true
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard controller.fieldEvent == event, controller.visibleNow else { return }
                a11y = event.field == "code" ? .codeError : .phoneError
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bindPhone.page")
    }

    // MARK: - 顶栏

    private var showsBack: Bool {
        !guided || controller.enteringCode
    }

    private var topBar: some View {
        ZStack {
            Text(verbatim: text(controller.enteringCode ? LoginKeys.codeTitle : BindPhoneKeys.title))
                .couliFont(.body, weight: .couliSemibold)
                .foregroundColor(CouliColor.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                // 首次绑定引导没有返回键，窄屏大字下也把两侧空位让给标题。
                .padding(.horizontal, showsBack ? CouliHitTarget.minimum + CouliSpacing.s2 : CouliSpacing.s2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($a11y, equals: .title)
                .accessibilityIdentifier("bindPhone.title")
            if showsBack {
                HStack {
                    Button(action: stepBack) {
                        CouliIconView(.back)
                            .foregroundColor(CouliColor.textPrimary)
                            .couliHitTarget()
                    }
                    .buttonStyle(CouliPlainButtonStyle())
                    .accessibilityLabel(Text(verbatim: text(LoginKeys.back)))
                    .accessibilityIdentifier("bindPhone.back")
                    .disabled(controller.submitting)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, CouliSpacing.s1)
        .frame(minHeight: CouliHitTarget.minimum)
        .loginTopBarChrome()
    }

    private func stepBack() {
        if controller.enteringCode {
            controller.returnToPhone()
        } else {
            controller.back()
        }
    }

    /// 并号正文由说明、强调段和不可拆开的脱敏号码组成。按钮只持有弹窗编号。
    private var merge: (phone: String, id: Int)? {
        guard case let .merge(_, phone, id) = controller.dialog else { return nil }
        return (phone, id)
    }

    private var mergeDialog: CouliDialog {
        let current = merge
        let cancel = {
            if let current {
                controller.cancelMerge(dialogId: current.id)
            }
        }
        return CouliDialog(
            title: text(BindPhoneKeys.mergeTitle),
            centeredTitle: true,
            onEscape: cancel,
            primary: CouliDialogAction(text(BindPhoneKeys.mergeOK)) {
                if let current {
                    controller.confirmMerge(dialogId: current.id)
                }
            },
            secondary: CouliDialogAction(text(BindPhoneKeys.mergeCancel), action: cancel)
        ) {
            if let current {
                BindMergeBody(message: controller.mergeBody(), into: text(BindPhoneKeys.mergeInto),
                              account: texts.format(BindPhoneKeys.mergeAccount, ["phone": current.phone]))
            }
        }
    }

    private struct Notice: Equatable {
        let id: Int
        let titleKey: String?
    }

    private var notice: Notice? {
        switch controller.dialog {
        case let .risk(titleKey, id): Notice(id: id, titleKey: titleKey)
        case let .abandon(_, id): Notice(id: id, titleKey: nil)
        case .merge, nil: nil
        }
    }

    private func noticeText(_ notice: Notice) -> CouliConfirmationText {
        if let titleKey = notice.titleKey {
            return CouliConfirmationText(title: text(titleKey), cancel: text(BindPhoneKeys.riskOK),
                                         confirm: text(BindPhoneKeys.appeal), destructive: false)
        }
        return CouliConfirmationText(
            title: text(BindPhoneKeys.pendingAbandon),
            message: text(BindPhoneKeys.pendingAbandonConfirm),
            cancel: text(BindPhoneKeys.pendingAbandonCancel), confirm: text(BindPhoneKeys.pendingAbandonOK)
        )
    }
}
