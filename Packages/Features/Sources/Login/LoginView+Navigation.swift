import DesignSystem
import SwiftUI

extension LoginView {
    private enum Page: Hashable {
        case code
        case linked(UUID)
    }

    /// 验证码只在登录模态内进栈。协议、帮助等页面仍由 App 路由创建和销毁。
    private var pages: Binding<[Page]> {
        let code: [Page] = model.step == .code ? [.code] : []
        let current = code + linkedPages.map(Page.linked)
        return Binding(get: { current }, set: { proposed in
            guard proposed.count < current.count, current.starts(with: proposed) else { return }
            if !linkedPages.isEmpty {
                onReturn(Array(linkedPages.prefix(max(proposed.count - code.count, 0))))
            } else if !code.isEmpty, model.step == .code, model.dialog == nil {
                codeFocused = false
                model.backToPhone()
            }
        })
    }

    var loginNavigation: some View {
        NavigationStack(path: pages) {
            form(.phone)
                .toolbar(.hidden, for: .navigationBar)
                .safeAreaInset(edge: .top, alignment: .leading, spacing: 0) {
                    // 滚动时遮住穿过关闭键或状态栏的正文，保持与首屏同色且无分隔线。
                    closeButton
                        .padding(.leading, CouliSpacing.s4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(CouliColor.backgroundCanvas.ignoresSafeArea(edges: .top))
                }
                .navigationDestination(for: Page.self) { page in
                    switch page {
                    case .code: form(.code).toolbar(.visible, for: .navigationBar)
                    case let .linked(id): linkedPage(id)
                    }
                }
        }
    }

    /// 登录首页没有栏标题。给关闭键独立的安全区位置，避免系统栏裁掉命中区上沿。
    private var closeButton: some View {
        Button(role: .cancel, action: model.closeOrBack) {
            Image(systemName: "xmark")
                .font(.body.weight(.medium))
                // 圆底固定 44pt：叉随字号放大到标准最大档为止，辅助字号下不撑满圆底
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundColor(CouliColor.textPrimary)
                .frame(width: CouliHitTarget.minimum, height: CouliHitTarget.minimum)
                .modifier(LoginCloseAppearance())
                .padding(CouliSpacing.s1)
                .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityLabel(Text(verbatim: text(LoginKeys.close)))
        .accessibilityIdentifier("login.close")
    }

    private func form(_ step: LoginViewModel.Step) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                Group {
                    if step == .code {
                        codeStep
                    } else {
                        phoneStep
                    }
                }
                .padding(.horizontal, formInset)
                .padding(
                    .bottom,
                    CouliSpacing.s6 + (keyboardShown && !primaryPinned ? KeyboardPrimary.toolbarClearance : 0)
                )
                .frame(maxWidth: Self.maxContentWidth)
                .frame(maxWidth: .infinity)
                .keyboardContentTop(Self.topAnchor)
            }
            .modifier(LoginKeyboardDismissal())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if step == .phone {
                    pinnedPrimaryBar
                }
            }
            .keyboardPrimaryScroll(proxy, target: inputAnchor, top: Self.topAnchor,
                                   active: step == .phone && inputScrollActive, barTop: pinnedBarTop)
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if step == .phone, phoneFocused {
                ToolbarItem(placement: .keyboard) {
                    Button(text(LoginKeys.keyboardDone)) {
                        phoneFocused = false
                    }
                    .accessibilityIdentifier("login.keyboardDone")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("login.page")
        .accessibilityHidden(model.step != step || !linkedPages.isEmpty)
    }
}

private struct LoginCloseAppearance: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content
        }
    }
}

private struct LoginKeyboardDismissal: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.scrollBounceBehavior(.always, axes: .vertical)
                .scrollDismissesKeyboard(.interactively)
        } else {
            content.scrollDismissesKeyboard(.interactively)
        }
    }
}
