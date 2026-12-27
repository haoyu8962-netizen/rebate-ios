import SwiftUI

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
    private let systemPresentation: Bool
    private let startsExpanded: Bool
    @State private var detent: PresentationDetent = .large
    @Environment(\.dynamicTypeSize) private var typeSize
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
    ///   - systemPresentation: 放进系统 sheet 时由系统提供底板、拖动把手和档位。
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
        systemPresentation: Bool = false,
        startsExpanded: Bool = false,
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
        self.systemPresentation = systemPresentation
        self.startsExpanded = startsExpanded
        self.onClose = onClose
        self.content = content()
        self.actions = actions()
    }

    public var body: some View {
        if systemPresentation, startsExpanded {
            systemPanel
                .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large], selection: $detent)
                .presentationDragIndicator(.visible)
        } else if systemPresentation {
            systemPanel
                .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            panel
        }
    }

    // 采用系统提供的材质，避免下方商品页的购买按钮颜色透入半屏操作区。
    @ViewBuilder private var systemPanel: some View {
        if #available(iOS 16.4, *) {
            panel.presentationBackground(.regularMaterial)
        } else {
            panel
        }
    }

    private var closeInset: CGFloat {
        systemPresentation ? (CouliHitTarget.systemSheetMinimum - CouliHitTarget.minimum) / 2 : 0
    }

    private var header: some View {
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
                        .accessibilitySortPriority(systemPresentation ? 2 : 0)
                }
            }
            Spacer(minLength: CouliSpacing.s2)
            if showsClose {
                Button(action: onClose) {
                    CouliIconView(.close)
                        .foregroundColor(CouliColor.textSecondary)
                        .couliHitTarget()
                        .padding(closeInset)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small, ringInside: systemPresentation))
                .padding(-CouliSpacing.s2 - closeInset)
                .accessibilityLabel(Text(verbatim: closeLabel))
                .accessibilityFocused($closeFocused)
                .accessibilitySortPriority(systemPresentation ? 1 : 0)
                .modifier(SheetOptionalIdentifier(id: closeID))
            }
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            if !systemPresentation {
                Capsule()
                    .fill(CouliColor.borderSubtle)
                    .frame(width: CouliPendingTokenMetric.sheetHandleWidth,
                           height: CouliPendingTokenMetric.sheetHandleHeight)
                    .modifier(DialogProbe(id: probeID, part: "handle"))
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
            }
            if systemPresentation {
                header.accessibilityElement(children: .contain)
            } else {
                header
            }
            ScrollingBody(alwaysScroll: alwaysScrollBody) {
                VStack(alignment: .leading, spacing: CouliSpacing.s4) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: systemPresentation ? .infinity : nil, alignment: .top)
            VStack(spacing: CouliSpacing.s3) { actions }
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, systemPresentation ? max(topPadding, CouliSpacing.s6) : topPadding)
        .padding(.horizontal, CouliSpacing.s4)
        .padding(.bottom, CouliSpacing.s5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if !systemPresentation {
                TopRoundedRectangle(radius: CouliRadius.panel)
                    .fill(CouliColor.backgroundSurface)
                    .ignoresSafeArea(edges: .bottom)
                    .couliShadow(.floating)
            }
        }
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
