import DesignSystem
import HomeCore
import ProductSearch
import Router
import SwiftUI

/// 与购买流程使用同一份实时状态（含 open 对平台状态的覆盖）。购买未开或维护中的入口不占位。
@MainActor
private enum HomePlatformPolicy {
    static func active(_ code: String, _ config: AppConfig, _ clipboard: AppClipboard) -> Bool {
        (clipboard.purchaseSource?.purchaseStatus(platform: code) ?? config.purchaseStatus(platform: code)) == "on"
    }

    static func searchable(_ code: String, _ config: AppConfig) -> Bool {
        SearchTabs.resolve(config.searchStatusLayers()).contains(code)
    }
}

struct HomePlatformRail: View {
    @ObservedObject var home: AppHome
    @ObservedObject var controller: HomeController
    @ObservedObject var config: AppConfig
    @ObservedObject var clipboard: AppClipboard
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var focused: String?

    private var stores: [HomeItemUi] {
        var seen: Set<String> = []
        return controller.state.homeShortcuts.filter {
            guard let code = $0.lessonPlatform else { return false }
            return HomePlatformPolicy.active(code, config, clipboard) && seen.insert(code).inserted
        }
    }

    var body: some View {
        let items = stores
        if !items.isEmpty || controller.state.homeShortcuts.contains(where: \.isBeginnerGuide) {
            VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: 0) {
                    (Text(verbatim: controller.text("home.rail.lead")).foregroundColor(CouliColor.textPrimary)
                        + Text(verbatim: controller.text("home.rail.action")).foregroundColor(CouliColor.brandEmphasis))
                        .couliFont(.heading, weight: .couliBold)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Button {
                        if let guide = controller.state.homeShortcuts.first(where: \.isBeginnerGuide)?.tap {
                            controller.open(guide)
                        } else {
                            home.routing.router.open(RouteRequest(route: "Help", from: .inApp))
                        }
                    } label: {
                        HStack(spacing: CouliSpacing.s1) {
                            Text(verbatim: controller.text("home.rail.guide")).couliFont(.footnote)
                            CouliIconView(.chevron, size: CouliComponentMetric.iconSmall)
                        }
                        .foregroundColor(CouliColor.textSecondary)
                        .frame(minHeight: CouliHitTarget.minimum)
                    }
                    .buttonStyle(CouliPlainButtonStyle())
                    .accessibilityIdentifier("home.beginner")
                    .couliFlowPushTrailing()
                }
                if !items.isEmpty {
                    // 一行放得下就等分；放不下时：辅助功能大字号整格换行（ui-rules §2 L1，不裁字），
                    // 常规字号按稿横滑，显示滚动条并在末尾留白，让人看得出后面还有
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: CouliSpacing.s3) { storeItems(items, mode: .fit) }
                        if typeSize.isAccessibilitySize {
                            CouliFlowLayout(horizontalSpacing: CouliSpacing.s3, verticalSpacing: CouliSpacing.s2) {
                                storeItems(items, mode: .wrap)
                            }
                        } else {
                            ScrollView(.horizontal, showsIndicators: true) {
                                HStack(spacing: CouliSpacing.s3) { storeItems(items, mode: .scroll) }
                                    .padding(.trailing, CouliSpacing.s6)
                                    .padding(.bottom, CouliSpacing.s2)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, CouliSpacing.s2)
            .onChange(of: home.lesson?.id) { [previous = home.lesson] next in
                if next == nil, let previous, previous.exit == .close,
                   stores.contains(where: { $0.tap == previous.tap }) {
                    focused = previous.code
                }
            }
        }
    }

    private enum RailMode {
        /// 一行等分
        case fit
        /// 大字号换行：单格仍放不下一行时格内文字折行，不裁切
        case wrap
        /// 常规字号横滑
        case scroll
    }

    private func storeItems(_ items: [HomeItemUi], mode: RailMode) -> some View {
        ForEach(items, id: \.lessonPlatform) { item in
            if let code = item.lessonPlatform, let tap = item.tap {
                Button {
                    guard home.lesson == nil, clipboard.homeRoot(),
                          stores.contains(where: { $0.tap == tap && $0.lessonPlatform == code }) else { return }
                    home.lesson = HomeLessonRequest(tap: tap, code: code, origin: clipboard.currentOrigin())
                } label: {
                    VStack(spacing: CouliSpacing.s1) {
                        PlatformIcon(platformCode: code, size: .grid)
                            .scaleEffect(54 / PlatformIconSize.grid.points)
                            .frame(width: 54, height: 54)
                            .clipShape(Circle())
                        // 两行文字不单独进无障碍树，整格由按钮读一次（见下方 accessibilityLabel）
                        Text(verbatim: controller.text("platform." + code))
                            .couliFont(.body, weight: .couliSemibold)
                            .foregroundColor(CouliColor.textPrimary)
                            .accessibilityRepresentation { EmptyView() }
                        Text(verbatim: controller.text("home.rail.lookup"))
                            .couliFont(.footnote, weight: .couliMedium)
                            .foregroundColor(CouliColor.brandEmphasis)
                            .accessibilityRepresentation { EmptyView() }
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: mode != .wrap, vertical: true)
                    .frame(maxWidth: mode == .fit ? .infinity : nil)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CouliPlainButtonStyle())
                // 整格读一次「平台名, 查返利」。用 accessibilityRepresentation 去掉内部文字，而不是
                // accessibilityElement(children:)：后者在 XCUI 无障碍树里仍把平台名挂成子节点（同 PlatformBadge）。
                .accessibilityLabel(Text(verbatim: [
                    controller.text("platform." + code), controller.text("home.rail.lookup"),
                ].joined(separator: ", ")))
                .accessibilityIdentifier("home.platform." + code)
                .accessibilityFocused($focused, equals: code)
            }
        }
    }
}

/// 教程关闭时保留首页的屏蔽信号，等系统完成收起动画再决定是否打开下一页。
struct HomeLessonRequest: Identifiable, Equatable {
    enum Exit { case close, lookup, search }

    let id = UUID()
    let tap: HomeTap
    let code: String
    let origin: String
    var exit: Exit?
}

struct HomeLessonSheet: ViewModifier {
    @ObservedObject var home: AppHome
    @ObservedObject var controller: HomeController
    @ObservedObject var config: AppConfig
    @ObservedObject var clipboard: AppClipboard
    @Environment(\.dynamicTypeSize) private var typeSize

    /// 使用下发的原始动作。刷新、退出首页、切换隐私状态或者平台下线时作废。
    private var selected: HomeLessonRequest? {
        guard let item = home.lesson, clipboard.homeRoot(), item.origin == clipboard.currentOrigin(),
              controller.state.homeShortcuts.contains(where: { $0.tap == item.tap && $0.lessonPlatform == item.code }),
              HomePlatformPolicy.active(item.code, config, clipboard) else { return nil }
        return item
    }

    func body(content: Content) -> some View {
        let current = home.lesson
        let valid = selected
        let visible = valid?.exit == nil ? valid : nil
        let presentation = Binding(get: { visible }, set: { value in
            if value == nil, let visible {
                queue(.close, for: visible)
            }
        })
        return content
            .sheet(item: presentation, onDismiss: { finish(current) }, content: { item in
                HomeLessonContents(controller: controller, config: config, clipboard: clipboard, code: item.code,
                                   exit: { queue($0, for: item) })
                    .dynamicTypeSize(typeSize)
            })
            .onChange(of: valid?.id) { id in
                if id == nil {
                    discard(current)
                }
            }
            .onDisappear { discard(current) }
    }

    private func discard(_ item: HomeLessonRequest?) {
        if let item, home.lesson?.id == item.id {
            home.lesson = nil
        }
    }

    private func queue(_ action: HomeLessonRequest.Exit, for item: HomeLessonRequest) {
        guard selected?.id == item.id, home.lesson?.exit == nil else { return }
        home.lesson?.exit = action
    }

    private func finish(_ shown: HomeLessonRequest?) {
        guard let shown, home.lesson?.id == shown.id else { return }
        defer { discard(shown) }
        guard let selected else { return }
        switch selected.exit {
        case .lookup:
            if clipboard.pasteEnabled {
                clipboard.beginLookup()
            }
        case .search:
            if HomePlatformPolicy.searchable(selected.code, config) {
                controller.open(selected.tap)
            }
        case .close, nil:
            break
        }
    }
}

/// 搜索开关独立判断，搜索关闭仍可从平台教程显式进入链接查询。
private struct HomeLessonContents: View {
    @ObservedObject var controller: HomeController
    @ObservedObject var config: AppConfig
    @ObservedObject var clipboard: AppClipboard
    let code: String
    let exit: (HomeLessonRequest.Exit) -> Void

    var body: some View {
        let name = controller.text("platform." + code)
        return CouliSheet(
            title: name, closeLabel: controller.text("home.rail.close"),
            titleLeading: AnyView(PlatformIcon(platformCode: code, size: .sheet)),
            closeID: "home.lesson.close", alwaysScrollBody: true, systemPresentation: true,
            onClose: { exit(.close) },
            content: {
                Text(verbatim: controller.text("home.rail.steps"))
                    .couliFont(.title, weight: .couliBold)
                    .foregroundColor(CouliColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                let steps = ["home.rail." + code + ".copy", "home.rail.check",
                             "home.rail." + code + ".buy", "home.rail.track"]
                ForEach(Array(steps.enumerated()), id: \.offset) { index, key in
                    HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s3) {
                        Text(verbatim: String(index + 1))
                            .couliFont(.body, weight: .couliBold)
                            .foregroundColor(CouliColor.brandEmphasis)
                        Text(verbatim: controller.text(key))
                            .couliFont(.body)
                            .foregroundColor(CouliColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("home.lesson.step.\(index + 1)")
                }
            }, actions: {
                CouliButton(controller.text("home.rail.lookup"), isEnabled: clipboard.pasteEnabled, fillsWidth: true) {
                    exit(.lookup)
                }
                .accessibilityIdentifier("home.lesson.lookup")
                if HomePlatformPolicy.searchable(code, config) {
                    let title = HomeDraftTexts.text("home.rail.search", ["platform": name])
                    CouliButton(title, kind: .secondary, fillsWidth: true) {
                        exit(.search)
                    }
                    .accessibilityIdentifier("home.lesson.search")
                }
            }
        )
    }
}
