import Clipboard
import DesignSystem
import SwiftUI

/// 原生互动卡只陈列已经接入的动作（查返利、商品名搜索、新手指南）。系统分页接管横划，纵向滚动仍交给首页。
/// 不轮播，不在切换时读剪贴板。系统粘贴按钮与手输入口是两个独立的可访问操作。
struct HomeRebateDeck: View {
    @ObservedObject var clipboard: AppClipboard
    let search: () -> Void
    /// 新手指南（稿 learn 卡）：首页下发的新手指南入口，没有时打开帮助中心。
    let guide: () -> Void
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected = 0
    @State private var height: CGFloat = 164

    private let teal = Color("DeckTeal")
    private let shape = RoundedRectangle(cornerRadius: CouliSpacing.s5, style: .continuous)
    private let pages = ["home.deck.lookup", "home.deck.search", "home.deck.guide"]

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $selected) {
                ForEach(pages.indices, id: \.self) { index in
                    card(index)
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(key: CardHeight.self, value: geometry.size.height)
                            }
                        }
                        .accessibilityHidden(index != selected)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: height)
            .onPreferenceChange(CardHeight.self) { value in
                if value > 0 {
                    height = max(164, value.rounded(.up))
                }
            }
            .clipShape(shape)
            .background { stack }
            .padding(.horizontal, CouliSpacing.s3)
            pagination
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.deck")
    }

    private var stack: some View {
        ZStack {
            shape.fill(CouliColor.brandPrimary)
                .rotationEffect(.degrees(-5))
                .offset(x: -CouliSpacing.s3)
            shape.fill(teal)
                .rotationEffect(.degrees(5))
                .offset(x: CouliSpacing.s3)
        }
        .padding(.top, CouliSpacing.s5)
        .padding(.bottom, CouliSpacing.s1)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func card(_ index: Int) -> some View {
        let lookup = index == 0
        let learn = index == 2
        let compact = size > .large
        return VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            cardHeading(index, compact: compact)
            Spacer(minLength: 0)
            if learn {
                guideActions
            } else {
                cardActions(lookup)
            }
        }
        .padding(.horizontal, CouliSpacing.s4)
        .padding(.top, compact ? CouliSpacing.s4 : CouliSpacing.s1)
        .padding(.bottom, CouliSpacing.s3)
        .frame(maxWidth: .infinity, minHeight: 164, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundColor(CouliColor.textInverse)
        .background {
            let pressed = CouliColor.token("button.primary.pressed.background")
            let colors = lookup ? [teal, Color("DeckLight")] :
                learn ? [CouliColor.brandPrimary, pressed] : [pressed, CouliColor.brandPrimary]
            LinearGradient(colors: colors, startPoint: learn ? .topLeading : .leading,
                           endPoint: learn ? .bottomTrailing : .trailing)
                .overlay {
                    GeometryReader { proxy in
                        ForEach(1...5, id: \.self) { radius in
                            let diameter = proxy.size.width * CGFloat(radius) / 3
                            Circle().stroke(CouliColor.textInverse.opacity(0.10), lineWidth: 1)
                                .frame(width: diameter, height: diameter)
                                .position(x: proxy.size.width, y: proxy.size.height)
                        }
                    }
                }
        }
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(lookup ? "clipboard.homeCard" : learn ? "home.deck.guideCard" : "home.deck.searchCard")
    }

    private func cardHeading(_ index: Int, compact: Bool) -> some View {
        let lookup = index == 0
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                Text(verbatim: HomeDraftTexts.text(pages[index], [:]))
                    .couliFont(.title, weight: .couliBold)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(lookup ? "clipboard.homeCard.text" :
                        index == 2 ? "home.deck.guide.title" : "home.deck.search.title")
                Text(verbatim: HomeDraftTexts.text(pages[index] + ".hint", [:]))
                    .couliFont(.footnote, weight: .couliMedium)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !compact {
                if lookup {
                    Image(decorative: "rebate-ticket").resizable().scaledToFit()
                        .frame(width: 110, height: 94).accessibilityHidden(true)
                } else {
                    CouliIconView(index == 2 ? .help : .search, size: 58).frame(width: 110, height: 94)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func cardActions(_ lookup: Bool) -> some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
            if lookup {
                SystemPasteControl(style: .inverse, isEnabled: clipboard.pasteEnabled,
                                   identifier: "clipboard.homeCard.paste") {
                    clipboard.beginPaste(entry: ManualPasteAction.entryHome)
                }
                .fixedSize()
                .couliProbe("clipboard.homeCard.paste", role: "independent-hit")
            }
            Button {
                if lookup {
                    clipboard.beginLookup()
                } else {
                    search()
                }
            } label: {
                HStack(spacing: CouliSpacing.s1) {
                    Text(verbatim: lookup ? ClipboardDraftTexts.text("lookup.title") :
                        HomeDraftTexts.text("home.deck.search.action", [:]))
                        .couliFont(.footnote, weight: .couliSemibold)
                    CouliIconView(.chevron, size: CouliComponentMetric.iconSmall)
                }
                .padding(.horizontal, CouliSpacing.s4)
                .padding(.vertical, CouliSpacing.s1)
                .frame(minHeight: CouliHitTarget.minimum)
            }
            // 绿卡沿用卡色字；橙卡（商品名搜索）按 button.inverse（ui-rules §6 V-10）
            .buttonStyle(lookup ? HomeCapsuleButtonStyle.inverse(text: teal) : .inverse())
            .disabled(lookup && !clipboard.pasteEnabled)
            .accessibilityIdentifier(lookup ? "lookup.open" : "home.deck.search")
            .couliFlowPushTrailing()
        }
    }

    /// 稿 deckFoot4：左侧来源说明，右侧白底动作。
    private var guideActions: some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
            HStack(spacing: CouliSpacing.s1) {
                CouliIconView(.info, size: CouliComponentMetric.iconSmall)
                Text(verbatim: HomeDraftTexts.text("home.rail.guide", [:]))
                    .couliFont(.footnote, weight: .couliMedium)
            }
            .frame(minHeight: CouliHitTarget.minimum)
            .accessibilityHidden(true)
            Button(action: guide) {
                HStack(spacing: CouliSpacing.s1) {
                    Text(verbatim: HomeDraftTexts.text("home.deck.guide.action", [:]))
                        .couliFont(.footnote, weight: .couliSemibold)
                    CouliIconView(.chevron, size: CouliComponentMetric.iconSmall)
                }
                .padding(.horizontal, CouliSpacing.s4)
                .padding(.vertical, CouliSpacing.s1)
                .frame(minHeight: CouliHitTarget.minimum)
            }
            .buttonStyle(HomeCapsuleButtonStyle.inverse())
            .accessibilityIdentifier("home.deck.guide")
            .couliFlowPushTrailing()
        }
    }

    private var pagination: some View {
        HStack(spacing: 0) {
            ForEach(pages.indices, id: \.self) { index in
                Button { activate(index) } label: {
                    Circle().fill(index == selected ? CouliColor.textPrimary : CouliColor.borderControl)
                        .frame(width: CouliSpacing.s2, height: CouliSpacing.s2)
                        .couliHitTarget()
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: HomeDraftTexts.text("home.deck.switch", [:])))
        .accessibilityValue(Text(verbatim: HomeDraftTexts.text("home.deck.page",
                                                               [
                                                                   "index": String(selected + 1),
                                                                   "count": String(pages.count),
                                                               ])))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: activate(selected + 1)
            case .decrement: activate(selected - 1)
            @unknown default: return
            }
        }
    }

    private func activate(_ index: Int) {
        guard pages.indices.contains(index) else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { selected = index }
    }

    private struct CardHeight: PreferenceKey {
        static let defaultValue: CGFloat = 0

        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }
}

/// 首页胶囊按钮（互动卡白底按钮、吸顶栏【查返利】）。按下换按下态令牌并轻微缩小、带过渡（ui-rules §3.1、ios.md §5）；
/// 禁用取实色禁用令牌，不降透明度（ui-rules §4「颜色」、§6 V-11）。
struct HomeCapsuleButtonStyle: ButtonStyle {
    let text: Color
    let background: Color
    let pressedBackground: Color

    /// 实底卡里的白底按钮：button.inverse（深浅色都是白底深橙字，V-10）。`text` 只给绿卡换卡色字。
    /// 令牌里没有 inverse.pressed，按下保持白底、只靠缩小表达（brand.subtle 在深色下是深底，深橙字会看不清）。
    static func inverse(text: Color = CouliColor.token("button.inverse.text")) -> Self {
        let background = CouliColor.token("button.inverse.background")
        return Self(text: text, background: background, pressedBackground: background)
    }

    /// 狸橙实底按钮：button.primary.*。
    static var primary: Self {
        Self(text: CouliColor.token("button.primary.default.text"),
             background: CouliColor.token("button.primary.default.background"),
             pressedBackground: CouliColor.token("button.primary.pressed.background"))
    }

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, style: self)
    }

    /// 不叫 Body：那是 ButtonStyle 的关联类型名。
    private struct StyledLabel: View {
        let configuration: Configuration
        let style: HomeCapsuleButtonStyle
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let pressed = configuration.isPressed && isEnabled
            configuration.label
                .foregroundColor(isEnabled ? style.text : CouliColor.token("button.primary.disabled.text"))
                .background(
                    Capsule().fill(
                        !isEnabled ? CouliColor.token("button.primary.disabled.background")
                            : pressed ? style.pressedBackground : style.background
                    )
                )
                .contentShape(Capsule())
                // 缩小幅度很小，减少动态效果时仍保留（只去掉过渡），否则白底按钮按下没有任何变化
                .scaleEffect(pressed ? 0.96 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressed)
        }
    }
}
