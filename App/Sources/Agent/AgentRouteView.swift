import Agent
import AgentCore
import ClientCore
import Clipboard
import CouliNetwork
import DesignSystem
import Privacy
import ProductSearch
import Purchase
import Router
import SwiftUI
import Trade

@MainActor
struct AgentRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var config: AppConfig
    @EnvironmentObject private var privacy: PrivacyController
    @EnvironmentObject private var environment: EnvironmentStore
    @EnvironmentObject private var login: AppLogin
    @EnvironmentObject private var me: AppMe
    @EnvironmentObject private var search: AppSearch
    @EnvironmentObject private var session: AppAgentSession

    private struct PageID: Hashable {
        let entry: UUID
        let session: Int
        let environment: Int
        let availability: AgentAvailability
    }

    var body: some View {
        let readable = privacy.state.decision == .consented && PrivacyWithdrawalCleanup.runner.credentialsReadable
        let availability = readable && !destination.readonly ? config.agentAccess : AgentAvailability(config: "{}")
        let owner = login.client.currentOwnership(credentialsReadable: readable)
        AgentRouteContent(
            page: AppAgentPage(session: session, client: login.client, owner: owner, availability: availability,
                               entry: destination, trade: search.trade),
            mask: me.mask
        )
        .id(PageID(entry: destination.id, session: login.sessionVersion,
                   environment: environment.switchAttempts, availability: availability))
    }
}

@MainActor
private struct AgentRouteContent: View {
    @StateObject var page: AppAgentPage
    @ObservedObject var mask: AmountMaskStore
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var clipboard: AppClipboard
    @EnvironmentObject private var search: AppSearch

    var body: some View {
        if let purchase = page.purchase {
            PurchasingAgent(purchase: purchase) { state in
                screen(state: state)
            }
            .purchaseOverlay(purchase, texts: search.texts, host: .search)
        } else {
            screen(state: nil)
        }
    }

    private func screen(state: PurchaseState?) -> some View {
        let texts = search.texts
        let source = search.purchaseStatus
        let hidden = mask.hidden
        return AgentScreen(chat: page.chat, actions: AgentActions(
            text: { AgentDraftTexts.feedback[$0] ?? texts.text($0) },
            search: { query in
                let values: [String: JSONValue] = query.map { ["q": .string($0)] } ?? [:]
                router.open(RouteRequest(route: AppSearchRoutes.search, values: values, from: .inApp))
            },
            quota: { action in
                guard page.canAct else { return }
                switch action {
                case "agent.login": router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
                case "agent.bind_phone": router.open(RouteRequest(route: RoutePolicy.bindPhone, from: .inApp))
                default: break
                }
            },
            open: { product in
                let values = product.fields
                guard page.canAct, let platform = values["platform"] as? String,
                      let key = values["product_key"] as? String else { return }
                var params: [String: JSONValue] = ["platform": .string(platform), "product_key": .string(key)]
                if let item = values["item_ref"] as? String, !item.isEmpty {
                    params["item_ref"] = .string(item)
                }
                router.open(RouteRequest(route: AppSearchRoutes.productDetail, values: params, from: .inApp))
            },
            buy: { product in
                guard source.purchase(platform: product.platform).allowsBuy else { return }
                page.buy(product)
            },
            prepare: { product, data in
                let platform = product.platform
                var card = ProductCardMapper.applyPurchaseStatus(
                    data, statusRaw: source.purchaseStatus(platform: platform), texts: texts.text
                )
                card.amountHidden = hidden || data.amountHidden
                if state == nil {
                    card.buyState = .disabled
                }
                if state?.phase == .loading, AppAgentPage.instance(state?.card) == product.instance {
                    card.buyState = .loading
                }
                return card
            },
            consent: AgentDraftTexts.consent,
            paste: AnyView(AgentPasteEntry(clipboard: clipboard)),
            pasteResult: AnyView(SearchPasteResult(clipboard: clipboard, origin: AppClipboard.agentOrigin))
        ))
    }
}

struct AgentPasteEntry: View {
    @ObservedObject var clipboard: AppClipboard

    var body: some View {
        AgentPasteControl(enabled: clipboard.pasteEnabled, begin: clipboard.beginAgentLookup)
    }
}

struct AgentPasteControl: View {
    let enabled: Bool
    let begin: @MainActor () -> PasteDelivery?

    var body: some View {
        HStack(spacing: CouliSpacing.s2) {
            SystemPasteControl(style: .tinted, isEnabled: enabled, identifier: "agent.paste") {
                begin()
            }
            Text(verbatim: AppSearchTexts().text("clipboard.paste_hint.agent"))
                .couliFont(.caption).foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PurchasingAgent<Content: View>: View {
    @ObservedObject var purchase: OpenPurchaseController
    @ViewBuilder let content: (PurchaseState) -> Content

    var body: some View {
        content(purchase.state)
    }
}
