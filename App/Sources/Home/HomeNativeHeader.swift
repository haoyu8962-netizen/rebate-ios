import Combine
import DesignSystem
import Generated
import Home
import HomeCore
import MeCore
import Privacy
import Router
import SwiftUI

/// 首页原生头部（APP-11v G-V02；不属 SDUI，G26 行为不变）：作为首页列表的首项，与 SDUI 卡同一条纵向滚动、同一列宽。
/// - 已同意：剪贴板提示与结果 → 平台教程 → 互动卡 → 会员或游客入口。
/// - 基本模式：基本模式提示条 → 游客价值卡（基本模式同游客底稿）；不画粘贴卡（基本模式不读剪贴板）。
/// 由 RootView 组装（它持有剪贴板、隐私、Router），经环境值交给 HomeRouteView 放进 HomeSduiScreen 的 header 槽。
struct HomeNativeHeader: View {
    @EnvironmentObject private var me: AppMe
    @ObservedObject var home: AppHome
    @ObservedObject var clipboard: AppClipboard
    let basic: Bool
    let onLogin: () -> Void
    let onEnableFull: () -> Void

    var body: some View {
        let guest = HomeGuestValueCard(level: home.controller.identity.level, text: home.controller.text,
                                       onLogin: onLogin)
        if basic {
            VStack(spacing: CouliSpacing.s3) {
                BasicModeNotice(onEnableFull: onEnableFull)
                guest
            }
        } else {
            let owner = PromotionEntry.owner(home: home.controller.identity, me: me.currentIdentity)
            HomeClipboardArea(clipboard: clipboard) {
                HomePlatformRail(home: home, controller: home.controller, config: home.config, clipboard: clipboard)
                HomeRebateDeck(clipboard: clipboard, search: {
                    guard clipboard.homeRoot() else { return }
                    home.routing.router.open(RouteRequest(route: "Search", from: .inApp))
                }, guide: {
                    guard clipboard.homeRoot() else { return }
                    // 与标题行「新手指南」同一去向
                    if let guide = home.controller.state.homeShortcuts.first(where: \.isBeginnerGuide)?.tap {
                        home.controller.open(guide)
                    } else {
                        home.routing.router.open(RouteRequest(route: "Help", from: .inApp))
                    }
                })
                if let owner {
                    HomePromotionRow(home: home, config: home.config, repo: me.deps.repo, owner: owner)
                }
                HomeRankEntry(config: home.config)
                guest
            }
            // 资料未到时分享区没有子视图。由常驻的首页头部发起读取，两边的会员身份都就绪后再取。
            .task(id: owner) {
                guard !Task.isCancelled, let owner, owner == me.currentIdentity else { return }
                me.ensurePromotionStatus()
            }
        }
    }
}

extension EnvironmentValues {
    /// 首页原生头部（nil 时首页列表没有头部，如只装配首页路由的单测宿主）。
    @Entry var homeNativeHeader: AnyView?
}

/// 首页吸顶栏。消息入口仅在会员且版本可用时展示，其余场景保持问 AI；AI 助手入口服从客户端开关。
struct HomeSearchRow: View {
    let onSearch: () -> Void
    let messages: Bool
    let onAccessory: () -> Void
    var showAgent = true
    @EnvironmentObject private var me: AppMe
    var onLookup: (() -> Void)?
    var lookupEnabled = false
    /// 首页弹窗是否在显示（APP-11v-b：弹窗关闭后读屏焦点回到搜索入口，APP-11 共性第 3 条）；nil = 不接。
    var popupShowing: AnyPublisher<Bool, Never>?
    @Environment(\.dynamicTypeSize) private var size
    @AccessibilityFocusState private var searchFocused: Bool
    @State private var popupWasShowing = false
    /// 把读屏焦点还到搜索入口的次数（测量桥上报用）。
    @State private var searchFocusRequests = 0

    var body: some View {
        HStack(spacing: CouliSpacing.s1) {
            let layout = size >= .xxLarge
                ? AnyLayout(VStackLayout(alignment: .trailing, spacing: CouliSpacing.s1))
                : AnyLayout(HStackLayout(spacing: 0))
            layout {
                HomeSearchEntry(identifier: "home.search", onSearch: onSearch, focus: $searchFocused,
                                focusRequests: searchFocusRequests)
                    .frame(maxWidth: .infinity)
                if let onLookup {
                    Button(action: onLookup) {
                        Text(verbatim: ClipboardDraftTexts.text("lookup.title"))
                            .couliFont(.footnote, weight: .couliSemibold)
                            .foregroundColor(CouliColor.textInverse)
                            .padding(.horizontal, CouliSpacing.s4)
                            .frame(minHeight: CouliHitTarget.minimum)
                            .background(CouliColor.brandPrimary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!lookupEnabled)
                    .opacity(lookupEnabled ? 1 : 0.55)
                    .fixedSize().accessibilityIdentifier("home.lookup")
                }
            }
            .padding(CouliSpacing.s1)
            .background(CouliColor.backgroundCanvas, in: RoundedRectangle(cornerRadius: CouliSpacing.s6))
            if messages || showAgent {
                Button(action: onAccessory) {
                    CouliIconView(messages ? .bell : .chat).foregroundColor(CouliColor.textPrimary).couliHitTarget()
                }
                .buttonStyle(CouliPlainButtonStyle())
                .accessibilityLabel(Text(verbatim: messages ? me.deps.texts.text("me.bell") :
                        HomeDraftTexts.text("home.search.ask_ai", [:])))
                .accessibilityIdentifier(messages ? "home.messages" : "home.askAI")
                .accessibilityShowsLargeContentViewer()
            }
        }
        .frame(maxWidth: HomeSearchRow.maxColumn)
        .couliProbe("home.column.search", role: "column")
        .padding(.horizontal, CouliSpacing.s4)
        .padding(.vertical, CouliSpacing.s2)
        .frame(maxWidth: .infinity)
        // 吸顶栏按内容定高、不被下方列表压缩（否则文字溢出框外）。字号跟随到 AX3（正文约 235%、脚注约 254%，满足 03 §10.4「跟随到
        // 200%」），更大的辅助档按 03 §10.4「超过 200%：导航元素封顶在约 200%，长按用系统大内容查看器」处理：不再继续放大，
        // 长按搜索入口 /【问 AI】显示大内容查看器
        .dynamicTypeSize(...Self.maxTypeSize)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(popupShowing ?? Empty().eraseToAnyPublisher()) { showing in
            defer { popupWasShowing = showing }
            guard popupWasShowing, !showing else { return }
            // 等全屏浮层收起、首页重新进入读屏树后再还焦点（与组件库弹层的还焦点时机一致）
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                searchFocused = true
                searchFocusRequests += 1
            }
        }
    }

    /// 内容列最大宽度（03 §10.4；与首页列表、搜索页同一取值）。
    static let maxColumn: CGFloat = 600
    /// 吸顶搜索行的字号上限（首页与基本模式同一取值）：AX3，正文 17→40（约 235%），超过 200% 的更大档封顶并提供大内容查看器。
    static let maxTypeSize = DynamicTypeSize.accessibility3
}

/// 首页与基本模式共用的搜索入口。长文案随字号折行。
struct HomeSearchEntry: View {
    let identifier: String
    let onSearch: () -> Void
    /// 读屏焦点（首页弹窗关闭后还到这里）；nil = 不接（基本模式）。
    var focus: AccessibilityFocusState<Bool>.Binding?
    var focusRequests = 0
    /// 占位文字实际字号（与 `couliFont(.body)` 同一缩放曲线；受所在搜索行的字号上限约束）。
    @ScaledMetric(relativeTo: .footnote) private var fontSize = CouliTextStyle.footnote.baseSize
    private var placeholder: String {
        HomeDraftTexts.text("home.search.placeholder", [:])
    }

    var body: some View {
        Button(action: onSearch) {
            HStack(spacing: CouliSpacing.s2) {
                CouliIconView(.search, size: 18)
                Text(verbatim: placeholder)
                    .couliFont(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .couliTextProbe(identifier + ".label", role: "search-label", text: placeholder,
                                    fontSize: fontSize, baseFontSize: CouliTextStyle.footnote.baseSize)
                Spacer(minLength: 0)
            }
            .foregroundColor(CouliColor.textSecondary)
            .padding(.vertical, CouliSpacing.s2)
            .padding(.horizontal, CouliSpacing.s3)
            .frame(minHeight: CouliHitTarget.minimum)
            .background(CouliColor.backgroundCanvas, in: RoundedRectangle(cornerRadius: CouliSpacing.s6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityShowsLargeContentViewer()
        .couliProbe(identifier, role: "independent-hit")
        .modifier(SearchEntryFocus(id: identifier, focus: focus, requests: focusRequests))
    }
}

/// 基本模式提示条（设计稿 BasicMode）：品牌浅底、圆角 16、内边距 16；信息图标 + `privacy.basic_mode.notice`，下面整行【开启完整功能】。
/// APP-11v 起作为基本模式首页列表的头部项（与游客底稿同一列宽、同一滚动）。
struct BasicModeNotice: View {
    let onEnableFull: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            HStack(alignment: .top, spacing: CouliSpacing.s2) {
                CouliIconView(.info, size: 20, relativeTo: .footnote)
                    .foregroundColor(CouliColor.brandEmphasis)
                Text(verbatim: DefaultTexts.text("privacy.basic_mode.notice") ?? "")
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("basic.notice")
            }
            CouliButton(
                DefaultTexts.text("privacy.basic_mode.enable") ?? "",
                kind: .primary,
                size: .compact,
                fillsWidth: true,
                action: onEnableFull
            )
            .accessibilityIdentifier("basic.enableFull")
        }
        .padding(CouliSpacing.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous)
                .fill(CouliColor.brandSubtle)
        )
    }
}

/// 搜索入口的读屏焦点绑定与上报（没有绑定时原样）。
private struct SearchEntryFocus: ViewModifier {
    let id: String
    let focus: AccessibilityFocusState<Bool>.Binding?
    let requests: Int

    func body(content: Content) -> some View {
        if let focus {
            content
                .accessibilityFocused(focus)
                .couliFocusProbe(id, focused: focus.wrappedValue, requests: requests)
        } else {
            content
        }
    }
}
