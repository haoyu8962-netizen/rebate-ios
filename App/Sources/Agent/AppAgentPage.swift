import AgentCore
import Clipboard
import CouliNetwork
import Foundation
import ProductSearch
import Router
import Trade

@MainActor
final class AppAgentPage: ObservableObject {
    let chat: AgentChatController
    let purchase: OpenPurchaseController?
    private let owner: RequestOwnership
    private weak var trade: AppTrade?
    private let entryID: UUID
    // 本机写回定位。相同商品在多轮对话中可出现多次，不能按 product_key 一起替换。
    static let instanceKey = "_agent_instance"
    private static let noticeKey = "_agent_notice_instance"

    init(
        session: AppAgentSession, client: ApiClient, owner: RequestOwnership,
        availability: AgentAvailability, entry: RouteDestination, trade: AppTrade?
    ) {
        let chat = session.resolve(client: client, owner: owner, availability: availability, entry: entry)
        chat.productSession = trade?.products
        self.chat = chat
        self.owner = owner
        self.trade = trade
        entryID = entry.id
        purchase = availability.available ? trade?.makePurchase(
            for: entry,
            stopped: { [weak chat] stop, target in
                guard let raw = target[Self.noticeKey] as? String, let id = UUID(uuidString: raw) else { return }
                chat?.appendPurchaseNotice(stop, instance: id)
            },
            updateCard: { [weak chat] target, transform in
                guard let id = Self.instance(target) else { return }
                chat?.replaceProduct(id, transform: transform)
            },
            refetchCard: { [weak chat] target, expected, merge in
                guard let id = Self.instance(target), let key = target["product_key"] as? String,
                      !key.isEmpty, let expected, owner == expected else { return }
                let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
                let query = (target["item_ref"] as? String)?.addingPercentEncoding(withAllowedCharacters: safe)
                let call = ApiCall(operationId: "getProduct", pathParams: ["product_key": key],
                                   query: query.map { "item_ref=" + $0 })
                Task { [weak chat] in
                    guard chat != nil else { return }
                    let result = await client.send(call, isValid: { !Task.isCancelled }, sendAllowed: { true },
                                                   expected: expected)
                    guard case let .success(data, _, _) = result, let data,
                          let fresh = try? JSONSerialization.jsonObject(with: data) as? TradeObject else { return }
                    chat?.replaceProduct(id) { merge($0, fresh) }
                }
            }
        ) : nil
    }

    static func instance(_ target: TradeObject?) -> UUID? {
        (target?[instanceKey] as? String).flatMap(UUID.init(uuidString:))
    }

    var canAct: Bool {
        trade?.isPageVisible(entryID) == true && trade?.requestOwnership() == owner && !chat.unavailable
    }

    func buy(_ product: ChatProduct) {
        var item = product.fields
        guard canAct, item["availability"] as? String != "off_shelf",
              chat.messages.contains(where: { message in
                  message.cards
                      .contains {
                          $0.products.contains { $0.instance == product.instance && $0.payload == product.payload }
                      }
              }) else { return }
        if let stopped = trade?.products.stop(item) {
            chat.appendPurchaseNotice(stopped, instance: product.instance)
            return
        }
        item[Self.instanceKey] = product.instance.uuidString
        item[Self.noticeKey] = product.noticeInstance.uuidString
        purchase?.buy(item, spm: "AgentChat.card.buy")
    }
}

extension AppAgentPage {
    func similar(_ notice: AgentProductNotice) {
        guard canAct, chat.noticeActive(notice) else { return }
        var params: TradeObject = [:]
        params["platform"] = notice.platform
        params["title"] = notice.title ?? ClipboardText.productTitleHint(chat.pastedSource(for: notice))
        purchase?.similar(params)
    }
}
