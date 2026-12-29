import Foundation
import ProductSearch

/// BR-PRICE-08、14。历史卡不改动，操作只持有搜索所需的商品身份与标题。
public struct AgentProductNotice: Identifiable, Sendable {
    public let id = UUID()
    public let messageKey: String
    public let searchKey: String
    public let showsRefresh: Bool
    public let platform: String?
    public let title: String?
    let stop: ProductStop?
    private(set) var sourceID: String?

    init(stop: ProductStop, quote: Bool, sourceID: String? = nil) {
        self.sourceID = sourceID
        self.stop = stop
        messageKey = stop.reason.messageKey
        searchKey = stop.searchKey
        showsRefresh = !quote
        platform = stop.platform
        title = stop.title
    }

    init(initial: ProductStop.Reason, item: [String: Any]) {
        messageKey = initial.messageKey
        showsRefresh = false
        platform = (item["platform"] as? String).flatMap { SearchTabs.candidates.contains($0) ? $0 : nil }
        title = (item["title"] as? String).flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
        searchKey = title == nil ? "clipboard.search_by_name" : "btn.search_similar"
        stop = platform == nil ? nil : ProductStop(item: item, reason: initial, duringPurchase: false)
    }
}

public extension AgentChatController {
    /// 只过滤本轮刚到的商品，历史顺序、编号及老链接的比较基准不变。
    internal func liveCard(_ source: ChatCard) -> ChatCard {
        guard let productSession else { return source }
        var card = source
        if let status = card.productNotice?.stop {
            card.productNotice = AgentProductNotice(stop: productSession.record(status), quote: true)
        }
        if let first = source.products.first, source.isQuote, let status = productSession.stop(first.fields) {
            card.productNotice = AgentProductNotice(stop: status, quote: true)
        }
        card.products.removeAll { productSession.stop($0.fields) != nil }
        if !source.products.isEmpty, card.products.isEmpty {
            card.filtered = true
        }
        return card
    }

    /// 点击时所属的商品实例必须仍在本会话中，且平台与商品号完全一致。
    func appendPurchaseNotice(_ status: ProductStop, instance: UUID) {
        guard !invalid, !messages.isEmpty else { return }
        for message in messages {
            for card in message.cards {
                guard let product = card.products.first(where: {
                    $0.instance == instance || $0.noticeInstance == instance
                }),
                    product.platform == status.platform,
                    product.fields["product_key"] as? String == status.productKey else { continue }
                let notice = AgentProductNotice(stop: status, quote: card.isQuote, sourceID: message.id)
                let last = messages.count - 1
                if let previous = messages[last].purchaseNotices.last,
                   previous.stop == status, previous.showsRefresh == notice.showsRefresh {
                    messages[last].purchaseNotices.removeLast()
                }
                messages[last].purchaseNotices.append(notice)
                return
            }
        }
    }

    func noticeActive(_ notice: AgentProductNotice) -> Bool {
        !invalid && messages.contains { message in
            message.purchaseNotices.contains { $0.id == notice.id } ||
                message.cards.contains { $0.productNotice?.id == notice.id }
        }
    }

    /// 只取对应查返利回复紧邻的用户输入做本地预填，不能拿后来的一轮聊天内容填搜索框。
    func pastedSource(for notice: AgentProductNotice) -> String? {
        guard !invalid, !notice.showsRefresh, notice.title == nil else { return nil }
        var previous: String?
        for message in messages {
            if message.fromUser {
                previous = message.text
            }
            if message.cards.contains(where: { $0.productNotice?.id == notice.id }) {
                return previous
            }
            if message.id == notice.sourceID {
                return previous
            }
        }
        return nil
    }

    func canRefresh(_ notice: AgentProductNotice) -> Bool {
        notice.showsRefresh && noticeActive(notice) && canStart && !expired && pending == nil &&
            !waitingForReply && !requireNewConversation && quotaReset == nil && draft.isEmpty
    }

    func refreshBatch(_ notice: AgentProductNotice, message: String) async {
        guard canRefresh(notice), !message.isEmpty else { return }
        await submit(message)
    }
}
