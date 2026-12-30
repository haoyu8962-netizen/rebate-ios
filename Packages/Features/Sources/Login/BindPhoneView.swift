import DesignSystem
import SwiftUI
import UIKit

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

/// 一个绑定路由内依次填写手机号和验证码，只有发码成功才切换到验证步骤。
/// 待确认卡与弹窗始终由原页面执行器管理，换步骤不改变路由或页面许可。
public struct BindPhoneScreen: View {
    @ObservedObject var entry: BindPhoneEntry
    let texts: LoginTexts

    public init(entry: BindPhoneEntry, texts: LoginTexts) {
        self.entry = entry
        self.texts = texts
    }

    public var body: some View {
        BindPhoneView(controller: entry.controller, texts: texts)
            .id(ObjectIdentifier(entry.controller))
    }
}

struct BindPhoneView: View {
    enum Field: Hashable {
        case phone
        case code
        case phoneError
        case codeError
        case title
    }

    @ObservedObject var controller: BindPhoneController
    let texts: LoginTexts
    @FocusState var focus: Field?
    @State var codeFocused = false
    @AccessibilityFocusState var a11y: Field?
    @State var barTop: CGFloat?
    @State var keyboardShown = false
    @Environment(\.accessibilityVoiceOverEnabled) var voiceOverRunning

    func text(_ key: String) -> String {
        texts.text(key)
    }

    static let inputAnchor = "bindPhone.input.keyboardAnchor"
    static let codeAnchor = "bindPhone.code.keyboardAnchor"
    static let topAnchor = "bindPhone.content.keyboardTop"

    /// 手机号页有固定操作栏，验证码页只需为键盘上方的悬浮工具保留净空。
    var inputClearance: CGFloat {
        codeStep ? KeyboardPrimary.toolbarClearance : CouliSpacing.s1
    }

    var codeStep: Bool {
        controller.showingCode && !locked
    }

    var pinPrimary: Bool {
        !locked && !codeStep && keyboardShown && !voiceOverRunning && focus == .phone
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            content
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if !codeStep, focus == .phone {
                    Spacer()
                    Button(text(LoginKeys.keyboardDone)) { focus = nil }
                        .accessibilityIdentifier("bindPhone.keyboardDone")
                }
            }
        }
        .couliDialog(isPresented: controller.dialog != nil) {
            dialog
        }
        .couliToast($controller.toast)
        .onAppear { controller.appeared() }
        .onDisappear { controller.disappeared() }
        .task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, controller.visibleNow, controller.dialog == nil, !codeStep,
                  focus == nil, controller.fieldEvent == nil else { return }
            a11y = .title
        }
        .onChange(of: controller.focusCodeRequest) { _ in focusCode() }
        .onChange(of: controller.dialog) {
            if $0 != nil {
                dismissKeyboard()
            }
        }
        .onChange(of: controller.submitting) {
            if $0 {
                dismissKeyboard()
            }
        }
        .onChange(of: locked) {
            if $0 {
                dismissKeyboard()
            }
        }
        .onChange(of: controller.fieldEvent) { showError($0) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bindPhone.page")
    }

    private var content: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: CouliSpacing.s4) {
                    if let card = controller.pending {
                        BindPendingCardView(card: card, controller: controller, texts: texts)
                    } else if codeStep {
                        codeField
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
                .padding(.top, CouliSpacing.s4)
                .padding(
                    .bottom,
                    CouliSpacing.s6 + (keyboardShown && !pinPrimary ? KeyboardPrimary.toolbarClearance : 0)
                )
                .frame(maxWidth: LoginView.maxContentWidth)
                .frame(maxWidth: .infinity)
                .keyboardContentTop(Self.topAnchor)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if pinPrimary {
                    primaryButton
                        .keyboardPinnedBar(toolbarClearance: KeyboardPrimary.toolbarClearance)
                        .onPreferenceChange(KeyboardBarTopKey.self) { barTop = $0 }
                }
            }
            .keyboardPrimaryScroll(proxy, target: codeStep ? Self.codeAnchor : Self.inputAnchor, top: Self.topAnchor,
                                   active: pinPrimary || codeFocused, barTop: pinPrimary ? barTop : nil,
                                   clearance: inputClearance)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardShown = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardShown = false
                barTop = nil
            }
            .onChange(of: codeStep) { enteringCode in
                proxy.scrollTo(Self.topAnchor, anchor: .top)
                if enteringCode {
                    focusCode()
                } else {
                    codeFocused = false
                }
            }
        }
    }

    func dismissKeyboard() {
        focus = nil
        codeFocused = false
    }

    private func focusCode() {
        guard controller.visibleNow, codeStep, controller.dialog == nil, !controller.submitting,
              !controller.codeExpired else { return }
        focus = nil
        codeFocused = true
    }

    private func showError(_ event: BindFieldEvent?) {
        guard let event, controller.visibleNow, controller.dialog == nil, !locked else { return }
        if event.field == "code", codeStep, controller.code.isEmpty {
            focus = nil
            codeFocused = !controller.codeExpired
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard controller.fieldEvent == event, controller.visibleNow, controller.dialog == nil,
                  !locked else { return }
            if event.field == "code", codeStep, controller.codeError != nil {
                a11y = codeFocused ? .code : .codeError
            } else if event.field == "phone", !codeStep, controller.phoneError != nil {
                a11y = .phoneError
            }
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        ZStack {
            Text(verbatim: text(codeStep ? LoginKeys.codeTitle : "invite.bind_phone_guide.title"))
                .couliFont(.body, weight: .couliSemibold)
                .foregroundColor(CouliColor.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, CouliHitTarget.minimum + CouliSpacing.s2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($a11y, equals: .title)
                .accessibilityIdentifier("bindPhone.title")
            HStack {
                Button {
                    guard controller.visibleNow, controller.dialog == nil else { return }
                    dismissKeyboard()
                    if codeStep {
                        controller.editPhone()
                    } else {
                        controller.back()
                    }
                } label: {
                    CouliIconView(.back)
                        .foregroundColor(CouliColor.textPrimary)
                        .couliHitTarget()
                }
                .buttonStyle(CouliPlainButtonStyle())
                .disabled(codeStep && controller.submitting)
                .accessibilityLabel(Text(verbatim: text(LoginKeys.back)))
                .accessibilityIdentifier("bindPhone.back")
                Spacer()
            }
        }
        .padding(.horizontal, CouliSpacing.s1)
        .frame(minHeight: CouliHitTarget.minimum)
        .loginTopBarChrome()
    }

    // MARK: - 弹窗

    private var dialog: CouliDialog {
        switch controller.dialog {
        case let .merge(_, phone, id):
            CouliDialog(
                title: text(BindPhoneKeys.mergeTitle),
                centeredTitle: true,
                primary: CouliDialogAction(text(BindPhoneKeys.mergeOK)) { controller.confirmMerge(dialogId: id) },
                secondary: CouliDialogAction(text(BindPhoneKeys.mergeCancel)) { controller.cancelMerge(dialogId: id) }
            ) {
                BindMergeBody(message: controller.mergeBody(), into: text(BindPhoneKeys.mergeInto),
                              account: texts.format(BindPhoneKeys.mergeAccount, ["phone": phone]))
            }
        case let .risk(titleKey, id):
            CouliDialog(
                title: text(titleKey),
                primary: CouliDialogAction(text(BindPhoneKeys.riskOK)) { controller.dismissDialog(dialogId: id) },
                secondary: CouliDialogAction(text(BindPhoneKeys.appeal)) { controller.appeal(dialogId: id) }
            )
        case let .abandon(_, id):
            CouliDialog(
                title: text(BindPhoneKeys.pendingAbandon),
                message: text(BindPhoneKeys.pendingAbandonConfirm),
                primary: CouliDialogAction(text(BindPhoneKeys.pendingAbandonOK)) {
                    controller.confirmAbandon(dialogId: id)
                },
                secondary: CouliDialogAction(text(BindPhoneKeys.pendingAbandonCancel)) {
                    controller.dismissDialog(dialogId: id)
                }
            )
        case .none:
            CouliDialog(title: "", primary: CouliDialogAction("") {})
        }
    }
}
