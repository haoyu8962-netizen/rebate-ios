import CouliNetwork
import DesignSystem
import MeCore
import ProductSearch
import Router
import SwiftUI

/// 无新运营字段。沿用当前下发的有效 features，缺失时不猜榜源。
extension AppMe {
    var rankPlatforms: [String] {
        DiscoveryFeed.platforms(configObject("features") as? [String: Any])
    }
}

enum DiscoveryTexts {
    static let rank = "平台热销榜"
    static let saved = "我的收藏"
    static let all = "全部"
    static let more = "加载更多"
    static let retry = "重试"
    static let empty = "暂无上榜商品"
    static let error = "暂时加载失败"
    static let absent = "当前平台暂无可用榜单"
    static let similar = "找相似"
    static let retryLater = "请求频繁，请稍后重试"
    static let reload = "重新加载"
    static let refreshed = "已加载全部"
}

struct HomeRankEntry: View {
    @ObservedObject var config: AppConfig
    @EnvironmentObject private var me: AppMe
    var body: some View {
        if me.availableRoutes().contains(DiscoveryFeed.ranking), !me.rankPlatforms.isEmpty {
            CouliButton(DiscoveryTexts.rank, kind: .secondary, fillsWidth: true, leadingIcon: .barChart) {
                guard me.router.path.isEmpty, me.router.tabRoot.route == "Home", me.sceneActive,
                      me.availableRoutes().contains(DiscoveryFeed.ranking), !me.rankPlatforms.isEmpty else { return }
                me.open(DiscoveryFeed.ranking, params: [:], from: nil)
            }
            .accessibilityIdentifier("home.hotRank")
        }
    }
}

struct DiscoveryRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var me: AppMe
    @EnvironmentObject private var config: AppConfig
    private var ranked: Bool {
        destination.route == DiscoveryFeed.ranking
    }

    var body: some View {
        let platforms = ranked ? me.rankPlatforms : []
        let initial = destination.params["platform"]?.stringValue
        let selected = initial.map { platforms.contains($0) ? $0 : nil } ?? platforms.first
        Group {
            if ranked, selected == nil {
                Text(verbatim: DiscoveryTexts.absent)
            } else if !canShow {
                Text(verbatim: AppShareTexts().text("hub.session"))
            } else {
                DiscoveryList(destination: destination, owner: me.currentIdentity, platforms: platforms,
                              initial: selected, gate: ranked ? me.rankReadGate : me.favoriteReadGate)
                    .id(me.currentIdentity.key + "|" + platforms.joined(separator: ","))
            }
        }
        .navigationTitle(ranked ? DiscoveryTexts.rank : DiscoveryTexts.saved)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier(ranked ? "discovery.rank" : "discovery.favorites")
    }

    private var canShow: Bool {
        guard !destination.readonly, let route = destination.route, me.availableRoutes().contains(route),
              !me.routing.mustShowForceUpdate, me.currentIdentity.level != MeLevel.basic else { return false }
        return me.currentIdentity.member ? me.sessionScope() == "full" : ranked
    }
}

struct DiscoveryList: View {
    let destination: RouteDestination
    let owner: MeIdentity
    let platforms: [String]
    @EnvironmentObject private var me: AppMe
    @EnvironmentObject private var config: AppConfig
    @EnvironmentObject private var clipboard: AppClipboard
    @Environment(\.scenePhase) private var scene
    @ObservedObject var gate: RetryAfterGate
    let choose: ((DiscoveryFeed.Row) -> Void)?
    @State private var filter = FavoriteFilter()
    @State private var expired = false
    @State private var feed: DiscoveryFeed
    @State private var request = UUID()
    @State private var error: String?
    @State private var loading = true
    @State private var loaded = false
    private let texts = AppSearchTexts()

    init(destination: RouteDestination, owner: MeIdentity, platforms: [String], initial: String?,
         gate: RetryAfterGate, choose: ((DiscoveryFeed.Row) -> Void)? = nil) {
        self.gate = gate
        self.choose = choose
        self.destination = destination
        self.owner = owner
        self.platforms = platforms
        _feed = State(initialValue: DiscoveryFeed(platform: initial))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: CouliSpacing.s3) {
                if let platform = feed.platform {
                    filters(platform)
                }
                if choose != nil {
                    FavoriteRows(rows: feed.rows, filter: $filter, expired: $expired)
                } else {
                    ForEach(Array(feed.rows.enumerated()), id: \.offset) { index, row in
                        DiscoveryCard(
                            row: row,
                            status: clipboard.purchaseSource?.purchaseStatus(platform: row.platform),
                            canSearch: SearchTabs.resolve(config.searchStatusLayers()).contains(row.platform)
                        ) {
                            open(row)
                        }
                        .accessibilityIdentifier("discovery.row.\(index)")
                    }
                }
                footer
            }
            .frame(maxWidth: 600)
            .padding(CouliSpacing.s4)
            .frame(maxWidth: .infinity)
        }
        .background(CouliColor.backgroundCanvas)
        .safeAreaInset(edge: .bottom) {
            if let choose, let row = filter.selection(in: feed.rows) {
                FavoriteCommit(row: row, cancel: { filter.selected = nil }, confirm: {
                    guard current, row.isFreshFavorite(), filter.selection(in: feed.rows)?.id == row.id else {
                        filter.selected = nil
                        expired = true
                        return
                    }
                    choose(row)
                })
            }
        }
        .task(id: request) {
            if loading {
                await load(request)
            }
        }
        .onChange(of: scene) { phase in
            if phase == .active, loading {
                request = UUID()
            }
        }
        .toolbar {
            Button(DiscoveryTexts.reload) { reset(feed.platform) }
                .disabled(loading || gate.blocked)
                .accessibilityLabel(DiscoveryTexts.reload)
        }
    }

    @ViewBuilder
    private func filters(_ platform: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: CouliSpacing.s2) {
                ForEach(platforms, id: \.self) { code in
                    let label = texts.text("platform.tag." + code)
                    CouliButton(label.isEmpty ? code : label, kind: platform == code ? .primary : .secondary,
                                size: .compact, isEnabled: !gate.blocked) {
                        if code != feed.platform {
                            reset(code)
                        }
                    }
                    .accessibilityAddTraits(code == platform ? .isSelected : [])
                    .accessibilityIdentifier("discovery.platform." + code)
                }
            }
        }
        if !feed.categories.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: CouliSpacing.s1) {
                    category(nil, DiscoveryTexts.all)
                    ForEach(feed.categories) { item in category(item.id, item.name) }
                }
            }
        }
        Text(verbatim: texts.text("rank.notice")).couliFont(.footnote).foregroundColor(CouliColor.textSecondary)
    }

    private func category(_ id: String?, _ label: String) -> some View {
        CouliButton(label, kind: feed.category == id ? .secondary : .text, size: .compact, isEnabled: !gate.blocked) {
            guard current, feed.category != id else { return }
            feed.select(id)
            fetch(again: true)
        }
        .accessibilityAddTraits(feed.category == id ? .isSelected : [])
    }

    private var footer: some View {
        VStack(spacing: CouliSpacing.s2) {
            if loading {
                ProgressView()
            } else if let error {
                Text(verbatim: gate.blocked ? DiscoveryTexts.retryLater : error)
                CouliButton(DiscoveryTexts.retry, kind: .secondary, isEnabled: !gate.blocked) { fetch() }
            } else if loaded, feed.cursor != nil {
                CouliButton(DiscoveryTexts.more, kind: .secondary) { fetch() }
            } else if loaded, feed.rows.isEmpty {
                Text(verbatim: feed.platform == nil ? texts.text("favorites.empty") : DiscoveryTexts.empty)
            } else if loaded {
                Text(verbatim: DiscoveryTexts.refreshed).couliFont(.footnote)
            }
        }
        .frame(maxWidth: .infinity)
        .foregroundColor(CouliColor.textSecondary)
        .padding(.vertical, CouliSpacing.s4)
    }

    private var current: Bool {
        guard me.router.path.last?.id == destination.id, me.sceneActive, !me.routing.mustShowForceUpdate,
              me.isCurrent(owner), owner.request != nil,
              !owner.member || me.sessionScope() == "full" else { return false }
        if let platform = feed.platform {
            return me.rankPlatforms.contains(platform)
        }
        if choose != nil {
            return destination.route == AppShare.hub && !destination.readonly && me.canPromote
                && PromotionEntry.available(me, route: AppShare.hub) && me.availableRoutes()
                .contains(DiscoveryFeed.favorites)
        }
        return owner.member && destination.route == DiscoveryFeed.favorites
    }

    private func reset(_ platform: String?) {
        guard current, !gate.active else { return }
        filter = FavoriteFilter()
        expired = false
        feed = DiscoveryFeed(platform: platform)
        fetch(again: true)
    }

    private func fetch(again: Bool = false) {
        guard current, !gate.active else { return }
        if again {
            loaded = false
        }
        loading = true
        error = nil
        request = UUID()
    }

    private func load(_ stamp: UUID) async {
        guard !Task.isCancelled, stamp == request else { return }
        guard current, !gate.active, let expected = owner.request else {
            loading = false
            error = DiscoveryTexts.error
            return
        }
        let result = await me.client.send(feed.call(), isValid: { !Task.isCancelled },
                                          sendAllowed: gate.sendAllowed, expected: expected)
        if case let .failure(42901, _, _, _, effect, _) = result, me.isCurrent(owner) {
            gate.start(effect.disableMillis ?? 5000)
        }
        guard !Task.isCancelled, request == stamp else { return }
        loading = false
        guard current else {
            error = DiscoveryTexts.error
            return
        }
        switch result {
        case let .success(data, _, _):
            if feed.append(data) {
                loaded = true
            } else {
                error = DiscoveryTexts.error
            }
        case let .failure(code, _, data, _, _, _):
            let obj = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            error = code == 50304 && obj?["reason"] as? String == "rank_unavailable" ? DiscoveryTexts
                .absent : DiscoveryTexts.error
        default: error = DiscoveryTexts.error
        }
    }

    private func open(_ row: DiscoveryFeed.Row) {
        guard current, let live = feed.rows.first(where: { $0.id == row.id && $0.rank == row.rank }),
              live.detail == row.detail, live.keyword == row.keyword else { return }
        if let params = row.detail {
            me.open("ProductDetail", params: params, from: destination.id)
        } else if let keyword = row.keyword, SearchTabs.resolve(config.searchStatusLayers()).contains(row.platform) {
            me.open("Search", params: ["platform": row.platform, "q": keyword], from: destination.id)
        }
    }
}
