import Foundation
import Generated

/// 只消费服务端的条件标记和金额。标签、读屏和按钮共享一份投影。
public struct AgentProductPresentation: Sendable {
    let platform: String
    let code: String?
    let condition: String
    let matchKind: MatchBadge.Kind
    let lines: [String]
    let speech: String
    let buttonBase: String
    let hideRebate: Bool
    let rebate: RebateTagContent

    var buttonTitle: String {
        BuyButtonModel.text(base: buttonBase, rebate: rebate, amountHidden: hideRebate, context: "agent")
    }

    private static func kind(_ match: String?) -> MatchBadge.Kind {
        switch match {
        case "matched": .matched
        case "relaxed": .relaxed
        default: .specUnconfirmed
        }
    }

    public init(data: ProductCardData, shopType: String? = nil, match: String? = nil, spec: String? = nil) {
        let brand = data.platformCode == "taobao" && shopType == "tmall" ? "tmall" : data.platformCode
        code = brand
        platform = brand.flatMap { DefaultTexts.text("platform.tag." + $0) } ?? data.platformName
        matchKind = Self.kind(match)
        if let match, ["matched", "relaxed", "spec_unconfirmed"].contains(match) {
            condition = DefaultTexts.text("agent.match." + match) ?? ""
        } else {
            condition = ""
        }
        var details = data.notes
        if let unavailable = data.priceUnavailableText {
            details.insert(unavailable, at: 0)
        }
        if data.showsRebate, data.rebate.kind == .unknown {
            details.append(data.rebate.text)
        }
        if !condition.isEmpty, let spec, !spec.isEmpty,
           let format = DefaultTexts.text("agent.match.title_shows") {
            details.append(format.replacingOccurrences(of: "{spec}", with: spec))
        }
        if data.price.presaleLabel != nil {
            details.append(PriceTerms.presalePriceNote)
        }
        lines = details
        var parts = [platform, data.title] + data.allTags.map(\.text)
        if !data.hidesPrice {
            parts.append(data.price.mainAccessibilityText)
        }
        parts += [condition] + details
        speech = parts.filter { !$0.isEmpty }.joined(separator: PriceTerms.spokenPause)

        rebate = data.rebate
        hideRebate = data.amountHidden || data.buyState != .normal || !data.showsRebate || data.rebate.kind != .amount
        if data.showsRebate, data.rebate.kind == .login {
            buttonBase = data.rebate.text
        } else if hideRebate, data.buyBase.contains(PriceTerms.yuanSign) {
            // 旧卡的服务端动词可能已经展开金额，禁止带到隐藏态或非正常状态。
            buttonBase = DefaultTexts.text(ProductCardKeys.buyFallback) ?? ""
        } else {
            buttonBase = data.buyBase
        }
    }
}
