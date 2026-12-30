import DesignSystem
import Generated
import OrderCore
import SwiftUI

/// 列表头部（第 4 批新稿「我的订单」）：标题行（大标题 + 右上 搜索、眼睛、订单帮助）→ 断网提示条 → 子 Tab（系统分段）
/// → 搜索框（新稿没有常驻搜索框：点右上搜索图标才展开，有搜索词时一直展开）→ 三个下拉（状态、平台、月份；放不下时整项换行）→ 置顶帮助行（G-O04）。
extension OrdersScreen {
    // MARK: - 标题行

    private var showsHelpInCard: Bool {
        config.visibleTracks.contains(where: \.claimEntry)
    }

    var titleBar: some View {
        let inTitle = !snapshot.claimPinned && !showsHelpInCard
        return HStack(alignment: .center, spacing: CouliSpacing.s1) {
            OrderProbedText(texts.pick(OrderKeys.pageTitle, or: OrderKeys.title), style: .title, weight: .couliBold,
                            probeID: "orders.title")
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilitySortPriority(1)
                // 帮助移到卡片或置顶行时，保持标题换行宽度。否则窄屏辅助字号会让整个筛选区上下跳动。
                .padding(.trailing, inTitle ? 0 : max(CouliHitTarget.minimum, helpIconSize) + CouliSpacing.s1)
            Spacer(minLength: CouliSpacing.s2)
            searchToggle
            AmountMaskButton(mask: mask, texts: texts)
                .couliProbe("orders.mask.hit", role: "hit")
                .fixedSize()
            if inTitle {
                // 右上「订单帮助」（信息图标；置顶时不显示，G-O04）。标识 orders.findEntry 也是登录 / OAuth 冒烟「进了订单页」的标志，不改
                Button(action: config.onOrderHelp) {
                    CouliIconView(.info, size: CouliComponentMetric.iconMedium)
                        .foregroundColor(CouliColor.textPrimary)
                        .couliProbe("orders.findEntry.label", role: "icon")
                        .couliHitTarget()
                }
                .buttonStyle(CouliPlainButtonStyle())
                .couliProbe("orders.findEntry", role: "hit")
                .accessibilityLabel(Text(verbatim: texts.text(OrderKeys.helpEntry)))
                .accessibilityIdentifier("orders.findEntry")
            }
        }
        .frame(minHeight: CouliHitTarget.minimum)
        .padding(.horizontal, CouliSpacing.s4)
        .couliProbe("orders.titleRow", role: "row")
        .accessibilityElement(children: .contain)
        .frame(maxWidth: OrderLayout.maxContentWidth)
        .frame(maxWidth: .infinity)
    }

    /// 搜索框是否展开：点过右上搜索图标，或框里有字、或当前查询带搜索词（返回、恢复后照样看得到搜索条件）。
    var searchShown: Bool {
        searchOpen || !snapshot.searchText.isEmpty || snapshot.query.keyword != nil
    }

    /// 右上搜索图标：收起时展开搜索框并聚焦；已展开且没有搜索词时收起，有搜索词时只聚焦（清空仍用框内【清除】）。
    var searchToggle: some View {
        Button {
            if searchShown, snapshot.searchText.isEmpty, snapshot.query.keyword == nil {
                searchFocused = false
                searchOpen = false
            } else {
                searchOpen = true
                // 框要到下一轮才挂上；只在点击时聚焦，滑回顶部或从详情返回不弹键盘
                Task { @MainActor in searchFocused = true }
            }
        } label: {
            CouliIconView(.search, size: CouliComponentMetric.iconMedium)
                .foregroundColor(searchShown ? CouliColor.brandEmphasis : CouliColor.textPrimary)
                .couliHitTarget()
        }
        .buttonStyle(CouliPlainButtonStyle())
        .couliProbe("orders.searchToggle", role: "hit")
        .accessibilityLabel(Text(verbatim: texts.text(OrderKeys.searchLabel)))
        .accessibilityValue(Text(verbatim: texts.text(searchShown ? OrderKeys.expanded : OrderKeys.collapsed)))
        .accessibilityIdentifier("orders.searchToggle")
    }

    var controls: some View {
        let pinned = snapshot.claimPinned && !showsHelpInCard
        return OrderControlsLayout(pinned: pinned) {
            // 读屏接在标题栏之后，视觉上仍在筛选项下方。
            if pinned {
                pinnedFindRow.padding(.top, CouliSpacing.s3)
            }
            if snapshot.phase == .stale, let at = snapshot.staleAt {
                staleBanner(at).padding(.bottom, CouliSpacing.s3)
            }
            scopeTabs.padding(.bottom, CouliSpacing.s3)
            if searchShown {
                searchField.padding(.bottom, CouliSpacing.s3)
            }
            filterRow
        }
        .padding(.top, CouliSpacing.s1)
        .accessibilityElement(children: .contain)
    }

    /// 置顶帮助行（OrdersClaimPinned）：`brand.subtle` 浅底圆角整行，提示图标 20 + 「订单帮助」17/600 + ›；整行打开 Help。
    var pinnedFindRow: some View {
        Button(action: config.onOrderHelp) {
            HStack(alignment: .center, spacing: CouliSpacing.s2) {
                CouliIconView(.info, size: CouliComponentMetric.iconMedium)
                    .couliProbe("orders.findPinned.icon", role: "icon")
                OrderProbedText(texts.text(OrderKeys.helpEntry), style: .body, weight: .couliSemibold,
                                probeID: "orders.findPinned.label")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: CouliSpacing.s2)
                CouliIconView(.chevron, size: CouliComponentMetric.iconInline)
            }
            .foregroundColor(CouliColor.brandEmphasis)
            .padding(.horizontal, CouliSpacing.s4)
            .padding(.vertical, CouliSpacing.s3)
            .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
            .background(
                RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous).fill(CouliColor.brandSubtle)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.card))
        .couliProbe("orders.findPinned", role: "hit")
        .accessibilityIdentifier("orders.findPinned")
        .accessibilitySortPriority(1)
    }

    /// 断网提示条（OrdersStale-v2）：警告浅底圆角 12、断网图标 20 +「网络不可用，显示的是 {time} 的数据」14；礼貌播报。
    func staleBanner(_ at: Int64) -> some View {
        let text = texts.format(
            OrderKeys.staleData, ["time": CouliFormat.timeListPast(epochMillis: at, nowEpochMillis: config.now())]
        )
        let round = snapshot.query.round
        return HStack(alignment: .center, spacing: CouliSpacing.s2) {
            CouliIconView(.wifiOff, size: CouliComponentMetric.iconMedium, relativeTo: .footnote)
                .couliProbe("orders.stale.icon", role: "icon")
                .accessibilityHidden(true)
            OrderProbedText(text, style: .footnote, probeID: "orders.stale.text")
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.updatesFrequently)
            Button {
                retryStale(round)
            } label: {
                Text(verbatim: texts.text(OrderKeys.stateRetry))
                    .couliFont(.footnote, weight: .couliSemibold)
                    .fixedSize()
                    .couliHitTarget()
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.button))
            .disabled(snapshot.blocked || snapshot.refreshing)
            .accessibilityIdentifier("orders.stale.retry")
        }
        .foregroundColor(CouliColor.statusWarningText)
        .padding(.horizontal, CouliSpacing.s3)
        .padding(.vertical, CouliSpacing.s1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                .fill(CouliColor.statusWarningBackground)
        )
        .couliProbe("orders.stale", role: "banner")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orders.stale")
    }

    // MARK: - 子 Tab / 搜索

    /// 子 Tab「自购订单 / 分享订单」：系统分段控件（界面规则 ios.md §1「分段」），强调色只经 tint；容器命中区 ≥ 44。
    /// 换段仍走原来的动作：收起搜索框与键盘，再 `controller.setScope`（换范围时的加载与筛选重置由控制器负责）；受限时整组禁用。
    /// 系统分段的每一段不是独立视图，没法再挂每段的测量探针 `orders.tab.<scope>`；段上的读屏标识照旧挂在段文字上。
    var scopeTabs: some View {
        Picker(selection: scopeSelection) {
            ForEach([OrderQuery.selfScope, OrderQuery.shareScope], id: \.self) { scope in
                Text(verbatim: scopeLabel(scope))
                    .accessibilityIdentifier("orders.tab.\(scope)")
                    .tag(scope)
            }
        } label: {
            Text(verbatim: texts.pick(OrderKeys.pageTitle, or: OrderKeys.title))
        }
        .pickerStyle(.segmented)
        .tint(CouliColor.brandEmphasis)
        .disabled(snapshot.blocked)
        .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
        .couliProbe("orders.tabs", role: "tabs")
        .accessibilityIdentifier("orders.tabs")
    }

    func scopeLabel(_ scope: String) -> String {
        scope == OrderQuery.selfScope
            ? texts.pick(OrderKeys.tabSelfOrders, or: OrderKeys.tabSelf)
            : texts.pick(OrderKeys.tabShareOrders, or: OrderKeys.tabShare)
    }

    var scopeSelection: Binding<String> {
        Binding(
            get: { controller.snapshot.query.scope },
            set: { scope in
                guard scope != controller.snapshot.query.scope else { return }
                searchFocused = false
                searchOpen = false
                trackFirst(controller.setScope(scope))
            }
        )
    }

    var searchField: some View {
        let share = snapshot.query.scope == OrderQuery.shareScope
        let placeholder = texts.text(share ? OrderKeys.searchPlaceholderShare : OrderKeys.searchPlaceholder)
        return HStack(spacing: CouliSpacing.s2) {
            CouliIconView(.search, size: CouliComponentMetric.iconMedium)
                .foregroundColor(CouliColor.textSecondary)
            TextField(
                "",
                text: Binding(get: { controller.snapshot.searchText }, set: { controller.updateSearchText($0) }),
                prompt: Text(verbatim: placeholder)
            )
            .couliFont(.body)
            .focused($searchFocused)
            .submitLabel(.search)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit { trackFirst(controller.submitSearch()) }
            .accessibilityLabel(Text(verbatim: texts.text(OrderKeys.searchLabel)))
            .accessibilityIdentifier("orders.search")
            if !snapshot.searchText.isEmpty {
                Button {
                    trackFirst(controller.clearSearch())
                } label: {
                    CouliIconView(.close)
                        .foregroundColor(CouliColor.textSecondary)
                        .couliHitTarget()
                }
                .buttonStyle(CouliPlainButtonStyle())
                .disabled(snapshot.blocked)
                .accessibilityLabel(Text(verbatim: texts.text(OrderKeys.searchClear)))
                .accessibilityIdentifier("orders.search.clear")
            }
        }
        .padding(.horizontal, CouliSpacing.s3)
        .frame(minHeight: CouliHitTarget.minimum)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                .strokeBorder(CouliColor.borderControl, lineWidth: 1)
                .background(
                    RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                        .fill(CouliColor.backgroundSurface)
                )
        )
        .couliProbe("orders.searchBox", role: "box")
    }
}
