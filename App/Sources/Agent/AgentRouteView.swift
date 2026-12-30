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
    @EnvironmentObject private var clipboard: AppClipboard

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
        .background(ClipboardWindow(app: clipboard, page: destination.id).allowsHitTesting(false))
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
    @EnvironmentObject private var me: AppMe

    var body: some View {
        if let purchase = page.purchase {
            PurchasingAgent(purchase: purchase) { state in
                screen(state: state)
            }
            .purchaseOverlay(purchase, texts: search.texts, host: .search, showsTimeoutBanner: true)
        } else {
            screen(state: nil)
        }
    }

    private func screen(state: PurchaseState?) -> some View {
        let texts = search.texts
        let source = search.purchaseStatus
        let hidden = mask.hidden
        return AgentScreen(chat: page.chat, actions: AgentActions(
            text: { AgentDraftTexts.feedback[$0] ?? AgentDraftTexts.page[$0] ?? texts.text($0) },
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
            pasteResult: AnyView(SearchPasteResult(clipboard: clipboard, origin: AppClipboard.agentOrigin)),
            shortcuts: shortcuts, heroArt: heroArt, card: cards(hidden: hidden).content, similar: page.similar
        ))
    }

    // 品牌插画沿用首页查返利卡的资源；稿里的商品照片是演示样本，不入库。
    private var heroArt: AnyView {
        AnyView(Image(decorative: "rebate-ticket").resizable().scaledToFit())
    }

    private func cards(hidden: Bool) -> AgentCardBuilder {
        AgentCardBuilder(hidden: hidden, act: { action in
            guard page.canAct else { return }
            switch action {
            case .login: router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
            case .bindPhone: router.open(RouteRequest(route: RoutePolicy.bindPhone, from: .inApp))
            case .service: me.cs.open(from: AppSearchRoutes.agentChat)
            case let .order(id):
                router.open(RouteRequest(route: "OrderDetail", values: ["order_id": .string(id)], from: .inApp))
            case let .guide(route): router.open(RouteRequest(route: route, from: .agentCard))
            }
        })
    }

    private var shortcuts: [AgentShortcut] {
        [
            shortcut("agent.chip.help", title: "agent.draft.chip.help", icon: .help, route: "Help"),
            shortcut("agent.chip.wallet", title: "agent.draft.chip.wallet", icon: .wallet, route: "Wallet"),
        ]
    }

    // 只接本构建已登记的路由；登录等前置条件由路由守卫处理。
    private func shortcut(_ id: String, title: String, icon: CouliIcon, route: String) -> AgentShortcut {
        AgentShortcut(id: id, title: AgentDraftTexts.page[title] ?? "", icon: icon) {
            guard page.canAct else { return }
            router.open(RouteRequest(route: route, from: .inApp))
        }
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
    /// 快捷入口整行禁用（发送中、待同意）时也跟着禁用。
    @Environment(\.isEnabled) private var rowEnabled

    var body: some View {
        let active = enabled && rowEnabled
        let hint = AppSearchTexts().text("clipboard.paste_hint.agent")
        // 系统粘贴控件的文字与点按区由系统定（「粘贴」）：胶囊只框住系统控件，整颗胶囊都能点；
        // 说明文字放在胶囊外当普通说明（次要色、不像按钮），读屏隐藏，含义由控件的读屏提示补全，只读一项。
        HStack(spacing: CouliSpacing.s1) {
            SystemPasteControl(style: .capsule, isEnabled: active, identifier: "agent.paste",
                               accessibilityHint: hint) {
                begin()
            }
            .fixedSize()
            .padding(CouliComponentMetric.controlBorderWidth)
            .background(Capsule().strokeBorder(CouliColor.borderSubtle,
                                               lineWidth: CouliComponentMetric.controlBorderWidth))
            Text(verbatim: hint)
                .couliFont(.footnote)
                .foregroundColor(active ? CouliColor.textSecondary : CouliColor.token("button.primary.disabled.text"))
                .lineLimit(1)
                .padding(.trailing, CouliSpacing.s2)
                .accessibilityHidden(true)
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
