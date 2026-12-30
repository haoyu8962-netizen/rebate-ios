import AgentCore
import CouliNetwork
import MeCore
import Privacy
import Router
import Search

/// 每次配置或登录身份变化时由 SearchRouteView 刷新。点击时重读发布闸和搜索页可见性。
@MainActor
struct SearchEntryBridge {
    let destination: RouteDestination
    let me: AppMe
    let session: AppAgentSession
    let config: AppConfig
    let privacy: PrivacyController
    let trade: AppTrade?
    let owner: MeIdentity

    private var visible: Bool {
        guard me.sceneActive, !me.routing.mustShowForceUpdate, !privacy.isPrompting,
              me.currentIdentity == owner, me.router.path.last?.id == destination.id,
              me.router.path.last?.route == AppSearchRoutes.search, me.clipboard?.lookup == nil,
              me.clipboard?.overlayClear() != false else { return false }
        return trade?.isPageVisible(destination.id) ?? true
    }

    private var allowsDiscovery: Bool {
        guard !destination.readonly, privacy.state.decision == .consented, me.credentialsReadable(),
              owner.level != MeLevel.basic, me.currentIdentity == owner else { return false }
        return !owner.member || me.sessionScope() == "full"
    }

    private var allowsAgent: Bool {
        allowsDiscovery && config.agentAccess.available && me.availableRoutes().contains(AppSearchRoutes.agentChat)
    }

    private var allowsRank: Bool {
        allowsDiscovery && me.availableRoutes().contains(DiscoveryFeed.ranking) && !me.rankPlatforms.isEmpty
    }

    var actions: SearchEntryActions {
        let canAsk = allowsAgent
        let rank = allowsRank ? SearchEntryActions.Ranking(SearchDraftTexts.rankEntry, open: showRank) : nil
        let examples: [SearchEntryActions.Link] = canAsk ? SearchDraftTexts.agentSearchExamples.map { example in
            SearchEntryActions.Link(example) { openAgent(example: example) }
        } : []
        let empty = canAsk ? SearchEntryActions.Link(SearchDraftTexts.emptyAgentEntry) {
            openAgent(example: nil)
        } : nil
        return SearchEntryActions(
            platformsTitle: SearchDraftTexts.browsePlatforms, ranking: rank,
            examplesTitle: SearchDraftTexts.agentSearchHeading, examples: examples, empty: empty,
            isVisible: { visible }
        )
    }

    private func showRank(_ platform: String) {
        guard visible, allowsRank, me.isCurrent(owner) else { return }
        // 榜单来源独立于可搜索平台。平台没有榜源时只打开公共入口，由榜单页选第一个有效榜源。
        let params = me.rankPlatforms.contains(platform) ? ["platform": platform] : [:]
        me.open(DiscoveryFeed.ranking, params: params, from: destination.id)
    }

    /// 只接收本地固定范例，空结果入口不传搜索词。入口没有路由参数，助手仍在用户确认后才发送。
    private func openAgent(example: String?) {
        guard visible, allowsAgent, me.isCurrent(owner) else { return }
        let router = me.router
        let access = config.agentAccess
        let identity = me.client.currentOwnership(credentialsReadable: true)
        let decision = router.open(RouteRequest(route: AppSearchRoutes.agentChat, from: .inApp))
        guard let example, SearchDraftTexts.agentSearchExamples.contains(example), decision.kind == .open,
              router.path.isEmpty, router.tabRoot.route == AppSearchRoutes.agentChat, !router.tabRoot.readonly,
              me.sceneActive, allowsAgent, config.agentAccess == access, me.isCurrent(owner),
              me.client.currentOwnership(credentialsReadable: true) == identity else { return }
        let chat = session.resolve(client: me.client, owner: identity, availability: access, entry: router.tabRoot)
        guard chat.draft.isEmpty, chat.context == nil, !chat.busy, !chat.sending, !chat.needsConsent,
              !chat.expired, !chat.waitingForReply, !chat.requireNewConversation, !chat.consentDeclined,
              !chat.unavailable, chat.problem == nil, chat.quotaReset == nil else { return }
        chat.draft = example
    }
}
