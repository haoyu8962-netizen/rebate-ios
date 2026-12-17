import DesignSystem
import MeCore
import ProductSearch
import Router
import SwiftUI

extension DiscoveryFeed.Row {
    @MainActor func isFreshFavorite(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard !invalid, rank == nil, let age = card["age_sec"] as? NSNumber,
              CFGetTypeID(age) != CFBooleanGetTypeID(), !CFNumberIsFloatType(age),
              (0...300).contains(age.intValue), now >= received, AppShare.validCard(card) else { return false }
        return now - received + age.doubleValue <= 300
    }
}

struct FavoriteFilter {
    var title = "" {
        didSet {
            if oldValue != title {
                selected = nil
            }
        }
    }

    var platform: String? {
        didSet {
            if oldValue != platform {
                selected = nil
            }
        }
    }

    var selected: String?

    func visible(_ rows: [DiscoveryFeed.Row]) -> [DiscoveryFeed.Row] {
        let query = SearchQuery.normalizeKeyword(title)
        return rows.filter {
            (platform == nil || $0.platform == platform) &&
                (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query))
        }
    }

    func selection(in rows: [DiscoveryFeed.Row]) -> DiscoveryFeed.Row? {
        guard let selected else { return nil }
        return visible(rows).first { $0.id == selected && !$0.invalid }
    }
}

/// 只在主动点「生成」之后，把选中的收藏交给商品分享页。滑动关闭、取消、仅切换选择都不会生成。
struct ShareFavoriteEntry: View {
    let destination: RouteDestination
    @EnvironmentObject private var search: AppSearch
    @EnvironmentObject private var me: AppMe
    @State private var shown = false
    @State private var owner: MeIdentity?
    @State private var confirmed: DiscoveryFeed.Row?
    @State private var rejected = false
    private let texts = AppShareTexts()

    var body: some View {
        Button {
            guard allowed else { return }
            confirmed = nil
            rejected = false
            owner = me.currentIdentity
            shown = true
        } label: {
            favoriteLabel
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hub.favorites")
        .sheet(isPresented: $shown, onDismiss: finish) {
            if let owner, me.currentIdentity == owner {
                NavigationStack {
                    DiscoveryList(
                        destination: destination,
                        owner: owner,
                        platforms: [],
                        initial: nil,
                        gate: me.favoriteReadGate
                    ) { row in
                        guard shown, allowed, me.isCurrent(owner), row.isFreshFavorite(),
                              search.share.shareable(row.card) else {
                            shown = false
                            rejected = true
                            return
                        }
                        confirmed = row
                        shown = false
                    }
                    .navigationTitle(texts.text("hub.favorites"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(texts.text("share.cancel")) { confirmed = nil; shown = false }
                        }
                    }
                }
            }
        }
        if rejected {
            Text(verbatim: texts.text("hub.expired")).couliFont(.footnote).foregroundColor(CouliColor.textSecondary)
        }
    }

    private var favoriteLabel: some View {
        HStack(spacing: CouliSpacing.s3) {
            CouliIconView(.heart, size: CouliComponentMetric.iconMedium)
                .foregroundColor(CouliColor.brandEmphasis)
                .frame(width: 40, height: 40)
                .background(CouliColor.brandSubtle, in: Circle())
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                Text(verbatim: texts.text("hub.favorites"))
                    .couliFont(.body, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textPrimary)
                Text(verbatim: texts.text("hub.favorite_hint"))
                    .couliFont(.caption).foregroundColor(CouliColor.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            CouliIconView(.chevron, size: CouliComponentMetric.iconSmall)
                .foregroundColor(CouliColor.textSecondary)
        }
        .couliCard(padding: CouliSpacing.s4)
    }

    private var allowed: Bool {
        guard !destination.readonly, me.sceneActive, !me.routing.mustShowForceUpdate,
              me.router.path.last?.id == destination.id, me.canPromote,
              PromotionEntry.available(me, route: AppShare.hub) else { return false }
        return me.availableRoutes().contains(DiscoveryFeed.favorites)
    }

    private func finish() {
        defer { confirmed = nil; owner = nil }
        guard let confirmed, let owner, me.isCurrent(owner), allowed else { return }
        rejected = !confirmed.isFreshFavorite() || !search.share.open(from: confirmed.card, origin: destination.id)
    }
}

struct FavoriteRows: View {
    let rows: [DiscoveryFeed.Row]
    @Binding var filter: FavoriteFilter
    @Binding var expired: Bool
    @EnvironmentObject private var search: AppSearch
    @EnvironmentObject private var clipboard: AppClipboard
    private let texts = AppShareTexts()

    var body: some View {
        let matches = filter.visible(rows)
        TextField(texts.text("hub.filter"), text: $filter.title)
            .padding(CouliSpacing.s3)
            .background(CouliColor.backgroundSurface, in: Capsule())
            .autocorrectionDisabled()
            .accessibilityIdentifier("hub.filter")
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                chip(nil)
                ForEach(Set(rows.map(\.platform)).sorted(), id: \.self) { chip($0) }
            }
        }
        if expired {
            Text(verbatim: texts.text("hub.expired")).couliFont(.footnote)
        }
        if matches.isEmpty, !rows.isEmpty {
            Text(verbatim: texts.text("hub.no_match")).couliFont(.body)
        }
        ForEach(matches) { row in
            let active = row.isFreshFavorite() && search.share.shareable(row.card)
            let selected = filter.selected == row.id
            Button {
                guard row.isFreshFavorite(), search.share.shareable(row.card) else { expired = true; return }
                expired = false
                filter.selected = selected ? nil : row.id
            } label: {
                HStack(spacing: CouliSpacing.s3) {
                    ProductRemoteImage(url: ProductImageSource.url(row.card["image"]))
                        .frame(width: 64, height: 64)
                        .background(CouliColor.backgroundSurface)
                        .clipShape(RoundedRectangle(cornerRadius: CouliRadius.card))
                    VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                        Text(verbatim: row.title).couliFont(.body).lineLimit(3)
                        let note = row.invalid ? "favorite.invalid" : "hub.unavailable"
                        Text(verbatim: texts.text(active ? "platform.tag." + row.platform : note))
                            .couliFont(.footnote).foregroundColor(CouliColor.textSecondary)
                    }
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(active ? CouliColor.brandEmphasis : CouliColor.textSecondary)
                }
                .padding(CouliSpacing.s3)
                .background(selected ? CouliColor.brandSubtle : CouliColor.backgroundSurface,
                            in: RoundedRectangle(cornerRadius: CouliRadius.card))
            }
            .buttonStyle(CouliPlainButtonStyle())
            .disabled(!active)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private func chip(_ code: String?) -> some View {
        CouliButton(code.map { texts.text("platform.tag." + $0) } ?? DiscoveryTexts.all,
                    kind: filter.platform == code ? .primary : .secondary, size: .compact) { filter.platform = code }
            .accessibilityAddTraits(filter.platform == code ? .isSelected : [])
    }
}

struct FavoriteCommit: View {
    let row: DiscoveryFeed.Row
    let cancel: () -> Void
    let confirm: () -> Void
    private let texts = AppShareTexts()

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            Text(verbatim: texts.text("hub.selected") + " · " + row.title).couliFont(.footnote).lineLimit(2)
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                CouliButton(texts.text("share.cancel"), kind: .secondary, action: cancel)
                CouliButton(texts.text("hub.generate"), action: confirm).accessibilityIdentifier("hub.generate")
            }
        }
        .padding(CouliSpacing.s3)
        .frame(maxWidth: .infinity)
        .background(CouliColor.backgroundSurface)
    }
}
