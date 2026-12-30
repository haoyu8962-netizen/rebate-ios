import DesignSystem
import HomeCore
import MeCore
import Router
import SwiftUI

/// 复用我的页的路由表、版本和收益开关，不向未发布的目标引流。
@MainActor
enum PromotionEntry {
    static func owner(home: HomeIdentity, me: MeIdentity) -> MeIdentity? {
        guard home.known, home.level == .member, me.member, home.userId == me.account,
              let request = home.request, request == me.request else { return nil }
        return me
    }

    /// 只从版本允许的入口中剔除不可用项。BR-INV-19 整组隐藏，其他不可邀请原因仍可查看邀请页。
    static func filtered(_ routes: Set<String>, hidden: Bool, active: Bool,
                         inviteNotice: Bool, backfill: Bool) -> Set<String> {
        var names = routes
        if hidden {
            names.subtract(MeView.memberGrid.filter { $0.group == MeView.groupPromo }.compactMap(\.route))
            names.remove(AppShare.route)
            return names
        }
        if !active {
            names.subtract([AppShare.hub, AppShare.route])
            if !inviteNotice {
                names.remove("InviteShare")
            }
        }
        if !backfill {
            names.remove("InviteBackfill")
        }
        return names
    }

    static func available(_ me: AppMe, route: String) -> Bool {
        let routes = me.availableRoutes()
        guard routes.contains(route) else { return false }
        switch route {
        case AppShare.hub: return routes.contains(AppShare.route)
        case MeView.earnings: return me.earningsFlag() == true
        default: return true
        }
    }
}

struct HomePromotionRow: View {
    @ObservedObject var home: AppHome
    @ObservedObject var config: AppConfig
    @ObservedObject var repo: MeRepository
    let owner: MeIdentity
    @EnvironmentObject private var me: AppMe
    @Environment(\.dynamicTypeSize) private var size
    private let texts = AppShareTexts()

    var body: some View {
        if owner == me.currentIdentity, repo.me(of: owner) != nil {
            let share = PromotionEntry.available(me, route: AppShare.hub)
            let invite = PromotionEntry.available(me, route: "InviteShare")
            let earnings = PromotionEntry.available(me, route: MeView.earnings)
            let orders = PromotionEntry.available(me, route: "OrderList")
            // 稿 rebateServices4：没有收益看板时标题右侧换成钱包。
            let wallet = !earnings && PromotionEntry.available(me, route: MeView.wallet)
            if share || invite || earnings || orders {
                VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                    CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: 0) {
                        Text(verbatim: HomeDraftTexts.text("home.rebate", [:]))
                            .couliFont(.title, weight: .couliBold)
                            .foregroundColor(CouliColor.textPrimary)
                            .accessibilityAddTraits(.isHeader)
                        if earnings {
                            headerLink(texts.text("hub.earnings"), route: MeView.earnings, id: "home.earnings")
                        } else if wallet {
                            headerLink(me.deps.texts.text("me.grid.wallet"), route: MeView.wallet, id: "home.wallet")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if orders {
                        orderProgress
                    }
                    let layout = size > .large
                        ? AnyLayout(VStackLayout(spacing: CouliSpacing.s2))
                        : AnyLayout(HStackLayout(spacing: CouliSpacing.s2))
                    layout {
                        if share {
                            entry(AppShare.hub, "hub.title", "hub.subtitle", .link)
                        }
                        if invite {
                            let note = repo.me(of: owner)?.inviteBlock == .unavailable
                                ? "hub.inviteUnavailable" : "hub.code"
                            entry("InviteShare", "hub.invite", note, .invite)
                        }
                    }
                }
            }
        }
    }

    private func headerLink(_ title: String, route: String, id: String) -> some View {
        Button { open(route) } label: {
            HStack(spacing: CouliSpacing.s1) {
                Text(verbatim: title).couliFont(.footnote)
                CouliIconView(.chevron, size: CouliComponentMetric.iconSmall)
            }
            .foregroundColor(CouliColor.textSecondary)
            .frame(minHeight: CouliHitTarget.minimum)
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityIdentifier(id)
        .couliFlowPushTrailing()
    }

    /// 首页没有订单摘要时，只给有权限的用户真实订单入口，不拼装进度或返利数字。
    private var orderProgress: some View {
        Button { open("OrderList") } label: {
            HStack(spacing: CouliSpacing.s3) {
                CouliIconView(.orders).foregroundColor(CouliColor.brandEmphasis)
                VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                    Text(verbatim: HomeDraftTexts.text("home.orders", [:]))
                        .couliFont(.footnote, weight: .couliSemibold)
                        .foregroundColor(CouliColor.textPrimary)
                    Text(verbatim: HomeDraftTexts.text("home.orders.hint", [:]))
                        .couliFont(.caption).foregroundColor(CouliColor.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                CouliIconView(.chevron, size: CouliComponentMetric.iconSmall)
                    .foregroundColor(CouliColor.textSecondary)
            }
            .padding(.horizontal, CouliSpacing.s4)
            .padding(.vertical, CouliSpacing.s3)
            .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
            .contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius: CouliRadius.card).strokeBorder(CouliColor.borderSubtle))
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.orders")
    }

    private func open(_ route: String) {
        guard owner == PromotionEntry.owner(home: home.controller.identity, me: me.currentIdentity),
              me.isCurrent(owner), home.routing.router.path.isEmpty,
              home.routing.router.tabRoot.route == "Home",
              PromotionEntry.available(me, route: route) else { return }
        me.open(route, params: [:], from: nil)
    }

    private func entry(_ route: String, _ title: String, _ note: String, _ icon: CouliIcon) -> some View {
        let sharing = route == AppShare.hub
        return Button { open(route) } label: {
            HStack(spacing: CouliSpacing.s2) {
                CouliIconView(icon, size: CouliComponentMetric.iconMedium)
                    .foregroundColor(sharing ? CouliColor.statusSuccessText : CouliColor.brandEmphasis)
                    .frame(width: 36, height: 36)
                    .background(CouliColor.backgroundSurface, in: Circle())
                VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                    Text(verbatim: texts.text(title)).couliFont(.footnote, weight: .couliSemibold)
                        .foregroundColor(CouliColor.textPrimary)
                    Text(verbatim: texts.text(note)).couliFont(.caption)
                        .foregroundColor(CouliColor.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                CouliIconView(.chevron, size: CouliComponentMetric.iconSmall)
                    .foregroundColor(CouliColor.textSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
            .padding(CouliSpacing.s2)
            .background(sharing ? CouliColor.statusSuccessBackground : CouliColor.brandSubtle,
                        in: RoundedRectangle(cornerRadius: CouliRadius.card))
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.promo." + route)
    }
}

struct ShareHubRouteView: View {
    let destination: RouteDestination
    @Environment(\.dynamicTypeSize) private var size
    @EnvironmentObject private var clipboard: AppClipboard
    @EnvironmentObject private var search: AppSearch
    @EnvironmentObject private var me: AppMe
    @EnvironmentObject private var config: AppConfig
    private let texts = AppShareTexts()

    var body: some View {
        ScrollViewReader { proxy in
            hubContent(proxy)
        }
    }

    private func hubContent(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                hero
                if destination.readonly || !search.share.available || !me.canPromote {
                    Text(verbatim: texts.text("hub.disabled")).couliFont(.body)
                } else if let draft = clipboard.lookup, draft.selectingShare,
                          draft.origin == destination.id.uuidString {
                    RebateLookupView(clipboard: clipboard, draft: draft, share: search.share) {
                        proxy.scrollTo(RebateLookupView.editorID, anchor: .top)
                    }
                } else {
                    CouliButton(texts.text("hub.source"), isEnabled: clipboard.pasteEnabled, fillsWidth: true) {
                        clipboard.beginShareSelection(destination.id.uuidString)
                    }
                }
                if !destination.readonly, search.share.available, me.canPromote,
                   me.availableRoutes().contains(DiscoveryFeed.favorites) {
                    ShareFavoriteEntry(destination: destination)
                }
                CouliButton(texts.text("hub.search"), kind: .secondary, fillsWidth: true, leadingIcon: .search) {
                    me.open("Search", params: [:], from: destination.id)
                }
                .accessibilityIdentifier("hub.search")
            }
            .frame(maxWidth: 600)
            .padding(CouliSpacing.s4)
        }
        .background {
            CouliColor.backgroundCanvas.ignoresSafeArea()
            LinearGradient(colors: [CouliColor.brandSubtle, CouliColor.brandSubtle.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 300).frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(edges: .top)
        }
        .navigationTitle(texts.text("hub.title"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !destination.readonly, search.share.available, me.canPromote {
                clipboard.beginShareSelection(destination.id.uuidString)
            }
        }
        .accessibilityIdentifier("shareHub")
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            HStack(spacing: CouliSpacing.s2) {
                VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                    Text(verbatim: texts.text("hub.banner")).couliFont(.body, weight: .couliBold)
                        .foregroundColor(CouliColor.textPrimary).accessibilityAddTraits(.isHeader)
                    Text(verbatim: texts.text("hub.summary")).couliFont(.footnote)
                        .foregroundColor(CouliColor.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if size <= .large {
                    Image(decorative: "promo-air").resizable().scaledToFit()
                        .frame(width: 92).accessibilityHidden(true)
                }
            }
            DisclosureGroup(texts.text("hub.rules")) {
                VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                    Text(verbatim: texts.text("hub.steps"))
                    Text(verbatim: texts.text("hub.settle"))
                }
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .tint(CouliColor.brandEmphasis)
            .couliFont(.footnote, weight: .couliMedium)
            .accessibilityIdentifier("hub.rules")
            heroActions
        }
        .padding(CouliSpacing.s4)
        .background {
            LinearGradient(colors: [CouliColor.brandSubtle, CouliColor.brandSubtle.opacity(0.75)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .background(CouliColor.brandPrimary.opacity(0.32))
                .clipShape(RoundedRectangle(cornerRadius: CouliSpacing.s5, style: .continuous))
        }
        .couliShadow(.card)
    }

    @ViewBuilder private var heroActions: some View {
        let orders = me.availableRoutes().contains("OrderList")
        let earnings = PromotionEntry.available(me, route: MeView.earnings)
        if orders || earnings {
            Divider()
            let layout = size >= .xxLarge
                ? AnyLayout(VStackLayout(spacing: 0))
                : AnyLayout(HStackLayout(spacing: CouliSpacing.s2))
            layout {
                if orders {
                    CouliButton(texts.text("hub.orders"), kind: .text, size: .compact,
                                fillsWidth: true, leadingIcon: .orders) {
                        guard me.availableRoutes().contains("OrderList") else { return }
                        me.open("OrderList", params: ["scope": "share"], from: destination.id)
                    }
                    .accessibilityIdentifier("hub.orders")
                }
                if earnings {
                    CouliButton(texts.text("hub.earnings"), kind: .text, size: .compact,
                                fillsWidth: true, leadingIcon: .barChart) {
                        guard PromotionEntry.available(me, route: MeView.earnings) else { return }
                        me.open(MeView.earnings, params: [:], from: destination.id)
                    }
                    .accessibilityIdentifier("hub.earnings")
                }
            }
        }
    }
}
