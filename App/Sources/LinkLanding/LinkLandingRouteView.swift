import CouliNetwork
import DesignSystem
import MeCore
import Product
import ProductSearch
import Purchase
import Router
import SwiftUI
import Trade

struct LinkLandingRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var me: AppMe
    @EnvironmentObject private var search: AppSearch

    var body: some View {
        LinkDestination(destination: destination, me: me, search: search)
            .navigationTitle(AppSearchTexts().text("link_landing.title"))
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LinkDestination: View {
    @StateObject private var model: AppLinkLanding
    @ObservedObject var me: AppMe
    @Environment(\.scenePhase) private var scene
    private let texts = AppSearchTexts()

    init(destination: RouteDestination, me: AppMe, search: AppSearch) {
        self.me = me
        _model = StateObject(wrappedValue: AppLinkLanding(destination: destination, search: search, me: me))
    }

    var body: some View {
        Group {
            if me.currentIdentity.level == MeLevel.basic || me.currentIdentity.member && me.sessionScope() != "full" {
                Text(verbatim: AppShareTexts().text("hub.session"))
            } else if let purchase = model.purchase, model.owner == me.currentIdentity {
                content(purchase)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if let pending = model.pending {
                            pending
                        }
                    }
                    .purchaseOverlay(purchase, texts: texts, host: .linkLanding)
            } else {
                ProgressView().accessibilityIdentifier("link.loading")
            }
        }
        .onAppear { model.appear() }
        .onChange(of: me.currentIdentity) { _ in model.appear() }
        .onChange(of: scene) {
            if $0 == .active {
                model.appear()
            }
        }
    }

    @ViewBuilder
    private func content(_ purchase: OpenPurchaseController) -> some View {
        switch model.state {
        case .loading:
            ProgressView().accessibilityIdentifier("link.loading")
        case .failed:
            LinkReadError(gate: model.gate) { model.appear(retry: true) }
        case let .invalid(reason):
            EmptyState(title: texts.text("link_landing.invalid"), message: texts.text(reason.rawValue),
                       actionTitle: texts.text("agent.search"), actionKind: .primary, action: model.openSearch)
                .accessibilityIdentifier("link.invalid")
        case let .ready(page):
            if let reason = model.stopped {
                let hasTitle = (page.card["title"] as? String)?.isEmpty == false
                EmptyState(title: texts.text(reason.messageKey),
                           actionTitle: texts.text(hasTitle ? "btn.search_similar" : "clipboard.search_by_name"),
                           actionKind: .primary, action: model.openSearch)
                    .accessibilityIdentifier("link.stopped")
            } else {
                LinkLandingContent(page: page, texts: texts, status: model.status, purchase: purchase, buy: model.buy)
            }
        }
    }
}

private struct LinkReadError: View {
    @ObservedObject var gate: RetryAfterGate
    let retry: () -> Void

    var body: some View {
        EmptyState(title: gate.blocked ? DiscoveryTexts.retryLater : DiscoveryTexts.error,
                   actionTitle: gate.blocked ? nil : DiscoveryTexts.retry, action: retry)
            .accessibilityIdentifier("link.error")
    }
}
