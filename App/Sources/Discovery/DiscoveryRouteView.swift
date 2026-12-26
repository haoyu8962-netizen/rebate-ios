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

struct DiscoveryRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject var me: AppMe
    @EnvironmentObject var config: AppConfig
    @EnvironmentObject private var search: AppSearch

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
                DiscoveryShoppingPage(destination: destination, platforms: platforms, initial: selected,
                                      me: me, search: search)
            }
        }
        .navigationTitle(ranked ? DiscoveryTexts.rank : DiscoveryTexts.saved)
        .navigationBarTitleDisplayMode(.inline)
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
    @EnvironmentObject var me: AppMe
    @EnvironmentObject var config: AppConfig
    @EnvironmentObject var clipboard: AppClipboard
    @Environment(\.scenePhase) private var scene
    @ObservedObject var gate: RetryAfterGate
    let choose: ((DiscoveryFeed.Row) -> Void)?
    let shopping: DiscoveryShopping?
    @EnvironmentObject var search: AppSearch
    @State var selection = FavoriteSelection()
    @State var confirming = false
    @State var toast: CouliToastMessage?
    @State var didDelete = false
    @State var revision: UInt64?
    @State private var filter = FavoriteFilter()
    @State private var unavailablePlatforms = Set<String>()

    var retryOffered: Bool {
        guard let platform = feed.platform else { return true }
        return !unavailablePlatforms.contains(platform)
    }

    @State private var expired = false
    @State var feed: DiscoveryFeed
    @State private var request = UUID()
    @State var error: String?
    @State var loading = true
    @State var loaded = false
    let texts = AppSearchTexts()

    init(destination: RouteDestination, owner: MeIdentity, platforms: [String], initial: String?,
         gate: RetryAfterGate, shopping: DiscoveryShopping? = nil, choose: ((DiscoveryFeed.Row) -> Void)? = nil) {
        self.gate = gate
        self.choose = choose
        self.shopping = shopping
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
                if manager, !unavailable.isEmpty {
                    FavoritesBanner(count: unavailable.count, enabled: canChange) {
                        ask(.unavailable)
                    }
                }
                if choose != nil {
                    FavoriteRows(rows: visible, filter: $filter, expired: $expired)
                } else {
                    ForEach(Array(visible.enumerated()), id: \.offset) { index, row in
                        item(row, index: index)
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
            if selection.managing {
                FavoriteManagementBar(selection: $selection, rows: visible, disabled: !canChange) {
                    ask(.selected)
                }
            } else if let choose, let row = filter.selection(in: visible) {
                FavoriteCommit(row: row, cancel: { filter.selected = nil }, confirm: {
                    guard current, row.isFreshFavorite(), filter.selection(in: visible)?.id == row.id else {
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
        .navigationBarBackButtonHidden(selection.busy)
        .toolbar { toolbar }
        .modifier(FavoriteDeleteAlert(show: $confirming, selection: $selection))
        .couliToast($toast)
        .task(id: selection.deleting.first?.id) { await deleteFirst() }
        .onReceive(search.products.changes) { _ in
            feed.refresh(using: search.products)
            selection.reconcile(visible)
        }
        .onAppear {
            feed.refresh(using: search.products)
            shopping?.binding = $feed
            refreshFavorites()
        }
    }

    @ViewBuilder
    private func filters(_ platform: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: CouliSpacing.s2) {
                ForEach(platforms.filter { !unavailablePlatforms.contains($0) }, id: \.self) { code in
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
                if retryOffered {
                    CouliButton(DiscoveryTexts.retry, kind: .secondary, isEnabled: !gate.blocked) { fetch() }
                }
            } else if loaded, feed.cursor != nil {
                CouliButton(DiscoveryTexts.more, kind: .secondary) { fetch() }
            } else if loaded, manager, feed.rows.isEmpty {
                FavoritesEmpty {
                    guard current, !selection.busy else { return }
                    me.router.open(RouteRequest(route: RoutePolicy.home, from: .inApp))
                }
            } else if loaded, visible.isEmpty, feed.platform != nil {
                Text(verbatim: DiscoveryTexts.text("rank.empty.title")).couliFont(.body, weight: .couliSemibold)
                Text(verbatim: DiscoveryTexts.text("rank.empty.desc")).couliFont(.footnote)
                if feed.category != nil {
                    category(nil, DiscoveryTexts.text("rank.empty.all_categories"))
                }
            } else if loaded, visible.isEmpty, choose != nil {
                Text(verbatim: texts.text("favorites.empty"))
            } else if loaded {
                Text(verbatim: DiscoveryTexts.refreshed).couliFont(.footnote)
            }
        }
        .frame(maxWidth: .infinity)
        .foregroundColor(CouliColor.textSecondary)
        .padding(.vertical, CouliSpacing.s4)
    }

    var current: Bool {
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
        return owner.member && !destination.readonly && destination.route == DiscoveryFeed.favorites
            && me.availableRoutes().contains(DiscoveryFeed.favorites)
    }

    func reset(_ platform: String?) {
        guard current, !gate.active, !selection.busy else { return }
        selection = FavoriteSelection()
        filter = FavoriteFilter()
        expired = false
        feed = DiscoveryFeed(platform: platform)
        fetch(again: true)
    }

    private func fetch(again: Bool = false) {
        guard current, !gate.active, !selection.busy else { return }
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
                feed.refresh(using: search.products)
                if feed.platform == nil {
                    revision = search.favorites.revision
                }
                loaded = true
            } else {
                error = DiscoveryTexts.error
            }
        case let .failure(code, _, data, _, _, _):
            loadFailed(code, data: data)
        default: error = DiscoveryTexts.error
        }
    }
}

extension DiscoveryList {
    private func loadFailed(_ code: Int, data: Data?) {
        let obj = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        guard code == 50304, let platform = feed.platform else {
            error = DiscoveryTexts.error
            return
        }
        let name = texts.text("platform.tag." + platform)
        error = texts.format("error.50304.rank_unavailable", ["platform_name": name])
        if obj?["reason"] as? String == "rank_unavailable" {
            unavailablePlatforms.insert(platform)
            feed = DiscoveryFeed(platform: platform)
        }
    }

    func open(_ row: DiscoveryFeed.Row) {
        guard current, !selection.busy, !selection.managing,
              let live = visible.first(where: { $0.id == row.id && $0.rank == row.rank }),
              live.detail == row.detail, live.keyword == row.keyword else { return }
        if let params = row.detail {
            me.open("ProductDetail", params: params, from: destination.id)
        } else if let keyword = row.keyword, SearchTabs.resolve(config.searchStatusLayers()).contains(row.platform) {
            me.open("Search", params: ["platform": row.platform, "q": keyword], from: destination.id)
        }
    }
}
