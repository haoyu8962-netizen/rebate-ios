import Combine
import CouliNetwork
import DesignSystem
import ProductSearch
import Router
import SwiftUI

@MainActor
final class FavoriteUpdates: ObservableObject {
    @Published private(set) var revision: UInt64 = 0
    private var owner: RequestOwnership?
    private var states: [FavoriteTarget: (saved: Bool, revision: UInt64)] = [:]
    let writeGate = RetryAfterGate()
    private var observations = Set<AnyCancellable>()

    /// 只有收藏请求产生过状态时才检查会话世代，不在启动时读取凭据。
    func attach(login: AppLogin, routing: AppRouting, client: ApiClient) {
        let check: @MainActor () -> Void = { [weak self] in
            guard let self, let owner,
                  owner.sessionOnly != client.currentOwnership(credentialsReadable: false).sessionOnly else { return }
            reset(ifDifferent: nil)
        }
        login.$sessionVersion.dropFirst().sink { _ in
            MainActor.assumeIsolated { check() }
        }.store(in: &observations)
        routing.environment.$switchAttempts.dropFirst().sink { _ in
            MainActor.assumeIsolated { check() }
        }.store(in: &observations)
        routing.privacy.observeState { [weak self] state in
            if state.decision != .consented {
                self?.reset(ifDifferent: nil)
            }
        }
    }

    func reset(ifDifferent current: RequestOwnership?) {
        guard owner != current else { return }
        owner = current
        writeGate.reset()
        states = [:]
        revision &+= 1
    }

    func record(_ items: [FavoriteTarget], saved: Bool, expected: RequestOwnership) {
        reset(ifDifferent: expected)
        for item in items {
            states[item] = (saved, revision &+ 1)
        }
        revision &+= 1
    }

    func saved(_ target: FavoriteTarget, since: UInt64, expected: RequestOwnership?) -> Bool? {
        guard owner == expected, let change = states[target], change.revision > since else { return nil }
        return change.saved
    }
}

struct FavoriteDeleteAlert: ViewModifier {
    @Binding var show: Bool
    @Binding var selection: FavoriteSelection

    func body(content: Content) -> some View {
        let prompt = DiscoveryTexts.text("favorites.delete_confirm.title")
            .replacingOccurrences(of: "{n}", with: String(selection.count))
        return content.alert(Text(verbatim: prompt), isPresented: $show, presenting: selection.confirmation) { plan in
            Button(DiscoveryTexts.text("favorites.cancel"), role: .cancel) { selection.cancel() }
            Button(DiscoveryTexts.text("favorites.delete"), role: .destructive) { selection.confirm(plan) }
        }
    }
}

extension DiscoveryList {
    var manager: Bool {
        choose == nil && feed.platform == nil
    }

    var canChange: Bool {
        manager && !selection.busy && !loading && !gate.blocked
    }

    var visible: [DiscoveryFeed.Row] {
        feed.rows.filter { !$0.unavailable }
    }

    var unavailable: [DiscoveryFeed.Row] {
        feed.rows.filter(\.unavailable)
    }

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            if manager, !visible.isEmpty {
                Button(DiscoveryTexts.text(selection.managing ? "favorites.done" : "favorites.manage")) {
                    guard current, !selection.busy else { return }
                    selection.toggleMode()
                }
                .disabled(selection.busy || loading)
                .accessibilityIdentifier("favorites.manage")
            }
            if !selection.managing, retryOffered {
                Button(DiscoveryTexts.reload) { reset(feed.platform) }
                    .disabled(loading || gate.blocked || selection.busy)
                    .accessibilityLabel(DiscoveryTexts.reload)
            }
        }
    }

    @ViewBuilder func item(_ row: DiscoveryFeed.Row, index: Int) -> some View {
        let offersShare = manager && !selection.managing && row.isFreshFavorite() && search.share.shareable(row.card)
        let card = DiscoveryCard(
            row: row, status: clipboard.purchaseSource?.purchaseStatus(platform: row.platform),
            framed: !offersShare, open: { open(row) }, buy: buyAction(row)
        )
        if selection.managing {
            let selected = selection.selected.contains(row.id)
            Button {
                guard current else { return }
                selection.toggle(row)
            } label: {
                HStack(alignment: .center, spacing: CouliSpacing.s2) {
                    FavoriteTick(selected: selected)
                    card.allowsHitTesting(false).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.card))
            .accessibilityLabel(Text(verbatim: row.title))
            .accessibilityIdentifier("favorites.select.\(index)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .disabled(selection.busy)
        } else if offersShare {
            VStack(alignment: .trailing, spacing: CouliSpacing.s1) {
                card.accessibilityIdentifier("discovery.row.\(index)")
                CouliButton(DiscoveryTexts.text("favorites.share"), kind: .secondary, size: .compact) {
                    guard current, !selection.busy, row.isFreshFavorite(),
                          feed.rows.contains(where: { $0.id == row.id && !$0.unavailable }) else { return }
                    _ = search.share.open(from: row.card, origin: destination.id)
                }
                .accessibilityIdentifier("favorites.share.\(index)")
            }
            .couliCard(padding: CouliSpacing.s3)
        } else {
            card.accessibilityIdentifier("discovery.row.\(index)")
        }
    }

    private func buyAction(_ row: DiscoveryFeed.Row) -> (() -> Void)? {
        guard let shopping, shopping.purchase != nil, !selection.managing else { return nil }
        return {
            guard current, !selection.busy, !selection.managing, !row.unavailable,
                  clipboard.purchaseSource?.purchaseStatus(platform: row.platform) == "on" else { return }
            shopping.buy(row)
        }
    }

    func ask(_ intent: FavoriteSelection.Intent) {
        guard current, canChange else { return }
        selection.ask(intent, in: feed.rows)
        didDelete = false
        confirming = !selection.confirmation.isEmpty
    }

    /// 返回列表时仅在详情页改过收藏才重读。当前列表自行删除不额外刷新，保留分页位置和选中项。
    func refreshFavorites() {
        guard feed.platform == nil, let revision, revision != search.favorites.revision,
              !selection.busy, !loading, current else { return }
        reset(nil)
    }

    func deleteFirst() async {
        guard let batch = selection.deleting.first else { return }
        guard current, manager, !gate.active, !loading, let expected = owner.request, let call = batch.call else {
            failed(batch)
            return
        }
        let result = await me.client.send(call, isValid: { !Task.isCancelled },
                                          sendAllowed: gate.sendAllowed, expected: expected)
        guard selection.deleting.first == batch else { return }
        guard !Task.isCancelled, current else {
            selection.finish(batch, success: false)
            return
        }
        switch result {
        case .success:
            feed.removeFavorites(batch.items)
            selection.finish(batch, success: true)
            search.favorites.record(batch.items, saved: false, expected: expected)
            revision = search.favorites.revision
            didDelete = true
            if !selection.busy {
                if visible.isEmpty, selection.managing {
                    selection.toggleMode()
                }
                toast = CouliToastMessage(DiscoveryTexts.text("favorite.removed"))
            }
        case let .failure(42901, _, _, _, effect, _):
            gate.start(effect.disableMillis ?? 5000)
            failed(batch)
        default:
            failed(batch)
        }
    }

    private func failed(_ batch: FavoriteBatch) {
        selection.finish(batch, success: false)
        let key = didDelete ? "favorites.delete_partial" : "favorites.delete_failed"
        toast = CouliToastMessage(gate.blocked ? DiscoveryTexts.retryLater : DiscoveryTexts.text(key), icon: .warning)
    }
}
