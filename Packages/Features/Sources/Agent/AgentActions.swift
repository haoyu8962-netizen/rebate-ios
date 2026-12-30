import AgentCore
import DesignSystem
import SwiftUI

/// 输入区上方的快捷入口（由 App 按已登记的路由给出）。
public struct AgentShortcut {
    public let id: String
    public let title: String
    public let icon: CouliIcon
    public let action: () -> Void

    public init(id: String, title: String, icon: CouliIcon, action: @escaping () -> Void) {
        self.id = id
        self.title = title
        self.icon = icon
        self.action = action
    }
}

public struct AgentActions {
    public var text: (String) -> String
    public var search: (String?) -> Void
    public var quota: (String) -> Void
    public var open: (ChatProduct) -> Void
    public var buy: (ChatProduct) -> Void
    public var similar: (AgentProductNotice) -> Void
    public var prepare: (ChatProduct, ProductCardData) -> ProductCardData
    public var consent: [String: String]
    public var paste: AnyView?
    public var pasteResult: AnyView?
    public var shortcuts: [AgentShortcut]
    public var heroArt: AnyView?
    /// 订单、收益、登录、客服、页面引导卡的显示内容；nil 时整卡只显示服务端降级文案。
    public var card: (AgentInfoCard) -> AgentCardContent?

    public init(
        text: @escaping (String) -> String, search: @escaping (String?) -> Void, quota: @escaping (String) -> Void,
        open: @escaping (ChatProduct) -> Void,
        buy: @escaping (ChatProduct) -> Void,
        prepare: @escaping (ChatProduct, ProductCardData) -> ProductCardData,
        consent: [String: String], paste: AnyView? = nil, pasteResult: AnyView? = nil,
        shortcuts: [AgentShortcut] = [], heroArt: AnyView? = nil,
        card: @escaping (AgentInfoCard) -> AgentCardContent? = { _ in nil },
        similar: @escaping (AgentProductNotice) -> Void = { _ in }
    ) {
        self.text = text
        self.search = search
        self.quota = quota
        self.open = open
        self.buy = buy
        self.similar = similar
        self.prepare = prepare
        self.consent = consent
        self.paste = paste
        self.pasteResult = pasteResult
        self.shortcuts = shortcuts
        self.heroArt = heroArt
        self.card = card
    }
}
