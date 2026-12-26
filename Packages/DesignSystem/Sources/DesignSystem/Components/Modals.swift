import SwiftUI

/// 弹窗按钮。
public struct CouliDialogAction {
    public let title: String
    public let action: () -> Void

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
}

/// 居中弹窗（GUIDE §3「弹窗」、§6、§7.2；adaptation-a11y-spec §4、§8）：模态，焦点进标题，底层对读屏隐藏，
/// 关闭后焦点回到触发控件（`couliDialog(restoreFocusTo:)`）；正文放不下时只有正文滚动，标题与按钮行固定可见（320×568、200% 字号）。
/// 按钮行：次按钮在前、主按钮在后，放不下时整块换行、主按钮在上（wrap-reverse）。点遮罩不关闭（由调用方的按钮关闭）。
public struct CouliDialog: View {
    private let title: String
    private let message: String?
    private let content: AnyView?
    private let centeredTitle: Bool
    private let primary: CouliDialogAction
    private let secondary: CouliDialogAction?
    private let probeID: String?
    private let onEscape: (() -> Void)?
    @AccessibilityFocusState private var titleFocused: Bool

    /// `centeredTitle`、`probeID`、`onEscape`（读屏「返回」手势，FU-IOS-A11Y-01）同自定义正文版（缺省不变），测量多一个 `.message`。
    public init(title: String, message: String? = nil, centeredTitle: Bool = false, probeID: String? = nil,
                onEscape: (() -> Void)? = nil, primary: CouliDialogAction, secondary: CouliDialogAction? = nil) {
        self.title = title
        self.message = message
        content = nil
        self.centeredTitle = centeredTitle
        self.probeID = probeID
        self.onEscape = onEscape
        self.primary = primary
        self.secondary = secondary
    }

    /// 自定义正文（如首启隐私弹窗的要点列表与协议链接，APP-02b）。正文同样放不下时滚动，标题与按钮行固定。
    /// - Parameters:
    ///   - centeredTitle: 标题居中（设计稿 LaunchPrivacy、LaunchSecondNotice 等）。
    ///   - probeID: 测量编号前缀（缺省 nil 不报、外观不变）：`.panel` 面板、`.title` 标题框、`.primary` / `.secondary` 按钮（text = 按钮字）。
    ///   - onEscape: 读屏「返回」手势（缺省 nil 不处理）；传安全选项的回调，与对应按钮同一个。
    public init(
        title: String,
        centeredTitle: Bool = false,
        probeID: String? = nil,
        onEscape: (() -> Void)? = nil,
        primary: CouliDialogAction,
        secondary: CouliDialogAction? = nil,
        @ViewBuilder content: () -> some View
    ) {
        self.title = title
        message = nil
        self.content = AnyView(content())
        self.centeredTitle = centeredTitle
        self.probeID = probeID
        self.onEscape = onEscape
        self.primary = primary
        self.secondary = secondary
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            Text(verbatim: title)
                .couliFont(.body, weight: .couliSemibold)
                .foregroundColor(CouliColor.textPrimary)
                .multilineTextAlignment(centeredTitle ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: centeredTitle ? .infinity : nil)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
                .modifier(DialogProbe(id: probeID, part: "title", text: title))
            if let content {
                ScrollingBody {
                    content
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let message {
                ScrollingBody {
                    Text(verbatim: message)
                        .couliFont(.footnote)
                        .foregroundColor(CouliColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .couliTextNaturalProbe(probeID.map { $0 + ".message" }, role: "dialog", text: message,
                                               style: .footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            buttons
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(CouliSpacing.s5)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous).fill(CouliColor.backgroundSurface)
                .couliShadow(.floating)
        )
        .modifier(DialogProbe(id: probeID, part: "panel"))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .modifier(DialogEscape(action: onEscape))
        .task {
            // 等面板挂上无障碍树、底层隐藏生效后再把读屏焦点放到标题（adaptation-a11y-spec §4）。
            try? await Task.sleep(nanoseconds: ModalFocus.titleFocusDelayNanos)
            titleFocused = true
        }
    }

    private func button(_ action: CouliDialogAction, kind: CouliButtonKind, part: String) -> some View {
        CouliButton(action.title, kind: kind, fillsWidth: true, action: action.action)
            .modifier(DialogProbe(id: probeID, part: part, text: action.title))
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: CouliSpacing.s3) {
                if let secondary {
                    button(secondary, kind: .secondary, part: "secondary")
                        .frame(maxWidth: .infinity)
                }
                button(primary, kind: .primary, part: "primary")
                    .frame(maxWidth: .infinity)
            }
            VStack(spacing: CouliSpacing.s3) {
                button(primary, kind: .primary, part: "primary")
                if let secondary {
                    button(secondary, kind: .secondary, part: "secondary")
                }
            }
        }
    }
}

/// 底部半屏（GUIDE §3）。头部与操作区固定，正文可滚动。编辑表单用 alwaysScrollBody 保持键盘焦点。
/// 无标题时（APP-11v 单卡识别）用标题标识半屏，只显示把手和关闭按钮，打开时聚焦关闭按钮。
public struct CouliSheet<Content: View, Actions: View>: View {
    private let title: String
    private let closeLabel: String
    private let showsTitle: Bool
    private let titleStyle: CouliSheetTitleStyle
    private let titleLeading: AnyView?
    private let showsClose: Bool
    private let closeID: String?
    private let probeID: String?
    private let topPadding: CGFloat
    private let alwaysScrollBody: Bool
    private let onClose: () -> Void
    private let content: Content
    private let actions: Actions
    @AccessibilityFocusState private var titleFocused: Bool
    @AccessibilityFocusState private var closeFocused: Bool

    /// - Parameters:
    ///   - closeLabel: 关闭按钮读屏名称（字典文案）。
    ///   - probeID: 测量编号前缀（缺省 nil 不报、外观不变）：`.panel` 面板、`.handle` 把手、`.title` 标题。
    ///   - topPadding: 面板上内边距（缺省不变）。
    public init(
        title: String,
        closeLabel: String,
        showsTitle: Bool = true,
        titleStyle: CouliSheetTitleStyle = .standard,
        titleLeading: AnyView? = nil,
        showsClose: Bool = true,
        closeID: String? = nil,
        probeID: String? = nil,
        topPadding: CGFloat = CouliSpacing.s3,
        alwaysScrollBody: Bool = false,
        onClose: @escaping () -> Void,
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.closeLabel = closeLabel
        self.showsTitle = showsTitle
        self.titleStyle = titleStyle
        self.titleLeading = titleLeading
        self.showsClose = showsClose
        self.closeID = closeID
        self.probeID = probeID
        self.topPadding = topPadding
        self.alwaysScrollBody = alwaysScrollBody
        self.onClose = onClose
        self.content = content()
        self.actions = actions()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            Capsule()
                .fill(CouliColor.borderSubtle)
                .frame(width: CouliPendingTokenMetric.sheetHandleWidth,
                       height: CouliPendingTokenMetric.sheetHandleHeight)
                .modifier(DialogProbe(id: probeID, part: "handle"))
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            HStack(alignment: .top) {
                if showsTitle {
                    HStack(alignment: .top, spacing: CouliSpacing.s3) {
                        if let titleLeading {
                            titleLeading
                        }
                        Text(verbatim: title)
                            .modifier(SheetTitleFont(style: titleStyle))
                            .foregroundColor(CouliColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .couliTextNaturalProbe(probeID.map { $0 + ".title" }, role: "text", text: title,
                                                   style: titleStyle.textStyle, weight: titleStyle.weight)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityFocused($titleFocused)
                    }
                }
                Spacer(minLength: CouliSpacing.s2)
                if showsClose {
                    Button(action: onClose) {
                        CouliIconView(.close)
                            .foregroundColor(CouliColor.textSecondary)
                            .couliHitTarget()
                    }
                    .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
                    .padding(-CouliSpacing.s2)
                    .accessibilityLabel(Text(verbatim: closeLabel))
                    .accessibilityFocused($closeFocused)
                    .modifier(SheetOptionalIdentifier(id: closeID))
                }
            }
            ScrollingBody(alwaysScroll: alwaysScrollBody) {
                VStack(alignment: .leading, spacing: CouliSpacing.s4) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(spacing: CouliSpacing.s3) { actions }
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, topPadding)
        .padding(.horizontal, CouliSpacing.s4)
        .padding(.bottom, CouliSpacing.s5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            TopRoundedRectangle(radius: CouliRadius.panel)
                .fill(CouliColor.backgroundSurface)
                .ignoresSafeArea(edges: .bottom)
                .couliShadow(.floating)
        )
        .modifier(DialogProbe(id: probeID, part: "panel"))
        .accessibilityElement(children: .contain)
        .modifier(SheetPaneName(name: showsTitle ? nil : title))
        .accessibilityAddTraits(.isModal)
        .modifier(DialogEscape(action: onClose)) // 读屏「返回」手势 = 关闭键（FU-IOS-A11Y-02，见 DialogEscape）
        .task {
            // 等面板挂上无障碍树、底层隐藏生效后再把读屏焦点放到标题（adaptation-a11y-spec §4）；无标题时放到关闭。
            try? await Task.sleep(nanoseconds: ModalFocus.titleFocusDelayNanos)
            if showsTitle {
                titleFocused = true
            } else {
                closeFocused = true
            }
        }
    }
}

/// 弹层的读屏焦点规则（adaptation-a11y-spec §4、§8）：打开时焦点进面板标题；关闭后回到打开它的触发控件。纯逻辑单独拿出来，便于单测；真正移焦点由 `ModalOverlayModifier` 做。
enum ModalFocus: Equatable {
    /// 刚打开：面板自己把焦点放到标题。
    case focusPanelTitle
    /// 刚关闭（按钮、遮罩、关闭键都走同一处）：把焦点还给触发控件。
    case restoreTrigger
    case none

    /// 打开后等面板挂上无障碍树再移焦点。
    static let titleFocusDelayNanos: UInt64 = 150_000_000
    /// 关闭动画（0.2 s）结束、底层解除 accessibilityHidden 后再还焦点。
    static let restoreDelayNanos: UInt64 = 300_000_000

    static func transition(wasPresented: Bool, isPresented: Bool) -> ModalFocus {
        switch (wasPresented, isPresented) {
        case (false, true): .focusPanelTitle
        case (true, false): .restoreTrigger
        default: .none
        }
    }
}

private struct ModalOverlayModifier<Panel: View>: ViewModifier {
    let isPresented: Bool
    let alignment: Alignment
    let dismissOnScrim: (() -> Void)?
    let restoreFocus: AccessibilityFocusState<Bool>.Binding?
    var dismissal = CouliSheetDismissal.none
    let panel: () -> Panel
    @State private var drag: CGFloat = 0

    /// 下滑关闭的阈值（拖动距离或按速度预测的落点）。
    private static var swipeDistance: CGFloat {
        96
    }

    func body(content: Content) -> some View {
        ZStack(alignment: alignment) {
            content.allowsHitTesting(!isPresented)
                .accessibilityElement(children: .contain)
                .accessibilityHidden(isPresented)
            if isPresented {
                scrim
                    .transition(.opacity)
                panel().movesAsOnePiece(alignment == .bottom)
                    // 弹窗四周留 24；半屏顶部留 24（最大高 = 可视高度 − 顶部安全区 − 24）。
                    .padding(alignment == .center ? .all : .top, CouliSpacing.s6)
                    .offset(y: drag)
                    .gesture(swipe, including: dismissal.dismissOnSwipe ? .all : .subviews)
                    .transition(alignment == .center ? .opacity : .move(edge: .bottom))
            }
        }
        .animation(.easeOut(duration: 0.2), value: isPresented)
        .onChange(of: isPresented) { newValue in
            drag = 0
            guard ModalFocus.transition(wasPresented: !newValue, isPresented: newValue) == .restoreTrigger,
                  let restoreFocus
            else {
                return
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: ModalFocus.restoreDelayNanos)
                restoreFocus.wrappedValue = true
            }
        }
    }
}

private extension ModalOverlayModifier {
    @ViewBuilder var scrim: some View {
        let base = CouliScrim.color
            .ignoresSafeArea()
            .onTapGesture { dismissOnScrim?() }
        if let label = dismissal.label, let dismissOnScrim {
            base
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: label))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { dismissOnScrim() }
                .accessibilityIdentifier(dismissal.identifier ?? "")
        } else {
            base.accessibilityHidden(true)
        }
    }

    var swipe: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                drag = max(0, value.translation.height)
            }
            .onEnded { value in
                let distance = max(value.translation.height, value.predictedEndTranslation.height)
                if distance > Self.swipeDistance, let dismissOnScrim {
                    dismissOnScrim()
                } else {
                    withAnimation(.easeOut(duration: 0.2)) { drag = 0 }
                }
            }
    }
}

public extension View {
    /// 盖上居中弹窗（遮罩不关闭）。
    /// - Parameter restoreFocusTo: 触发控件的读屏焦点绑定（触发控件上挂 `.accessibilityFocused(_:)`）；
    ///   弹窗关闭后焦点回到该控件。打开时焦点进弹窗标题（组件自己做）。
    func couliDialog(
        isPresented: Bool,
        restoreFocusTo: AccessibilityFocusState<Bool>.Binding? = nil,
        @ViewBuilder dialog: @escaping () -> CouliDialog
    ) -> some View {
        modifier(ModalOverlayModifier(isPresented: isPresented, alignment: .center, dismissOnScrim: nil,
                                      restoreFocus: restoreFocusTo, panel: dialog))
    }

    /// 盖上居中的自定义面板（加载层「正在打开淘宝」、浏览器提示等不是标准弹窗的模态层；APP-06b）：同样模态、底层对读屏隐藏、
    /// 遮罩不关闭，关闭后焦点回到触发控件。面板自己负责把读屏焦点放到标题。
    func couliPanel(
        isPresented: Bool,
        restoreFocusTo: AccessibilityFocusState<Bool>.Binding? = nil,
        @ViewBuilder panel: @escaping () -> some View
    ) -> some View {
        modifier(ModalOverlayModifier(isPresented: isPresented, alignment: .center, dismissOnScrim: nil,
                                      restoreFocus: restoreFocusTo, panel: panel))
    }

    /// 盖上底部半屏。`dismissOnScrim` 为 nil 时点遮罩不关闭（资金与验证类，adaptation-a11y-spec §4）。
    /// - Parameter restoreFocusTo: 同 `couliDialog`；按钮、关闭键、遮罩任一方式关闭后焦点都回到触发控件。
    func couliSheet(
        isPresented: Bool,
        dismissOnScrim: (() -> Void)?,
        restoreFocusTo: AccessibilityFocusState<Bool>.Binding? = nil,
        dismissal: CouliSheetDismissal? = nil,
        @ViewBuilder sheet: @escaping () -> some View
    ) -> some View {
        modifier(ModalOverlayModifier(isPresented: isPresented, alignment: .bottom, dismissOnScrim: dismissOnScrim,
                                      restoreFocus: restoreFocusTo, dismissal: dismissal ?? .none, panel: sheet))
    }
}
