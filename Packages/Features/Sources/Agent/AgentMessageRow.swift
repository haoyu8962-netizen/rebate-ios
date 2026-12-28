import AgentCore
import DesignSystem
import SwiftUI

struct AgentMessageRow: View {
    @ObservedObject var chat: AgentChatController
    let actions: AgentActions
    let message: ChatMessage
    let compact: Bool
    let report: () -> Void

    private var text: (String) -> String {
        actions.text
    }

    var body: some View {
        if message.fromUser {
            Text(verbatim: message.text)
                .couliFont(.body)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, CouliSpacing.s3)
                .padding(.vertical, compact ? CouliSpacing.s2 : CouliSpacing.s3)
                .background(CouliColor.brandSubtle,
                            in: RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous))
                .padding(.leading, CouliSpacing.s8)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("agent.message.user")
        } else {
            VStack(alignment: .leading, spacing: compact ? CouliSpacing.s1 : CouliSpacing.s2) {
                if !message.text.isEmpty {
                    Text(verbatim: message.text)
                        .couliFont(.body)
                        .foregroundColor(CouliColor.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, CouliSpacing.s3)
                        .padding(.vertical, compact ? CouliSpacing.s2 : CouliSpacing.s3)
                        .background(CouliColor.backgroundSurface,
                                    in: RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous))
                        .padding(.trailing, CouliSpacing.s4)
                }
                ForEach(message.cards) { card in
                    if let status = card.productNotice {
                        AgentUnavailableProduct(chat: chat, actions: actions, notice: status)
                    } else if card.filtered {
                        EmptyView()
                    } else if let content = card.info.flatMap(actions.card) {
                        AgentInfoCardView(content: content)
                    } else if card.products.isEmpty {
                        notice(card)
                    } else {
                        ForEach(card.products) { product in AgentProductRow(product: product, actions: actions) }
                        Text(verbatim: text("agent.disclaimer.commission"))
                            .couliFont(.caption).foregroundColor(CouliColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if message.stopped {
                    HStack(spacing: CouliSpacing.s1) {
                        Image(systemName: "stop.circle").accessibilityHidden(true)
                        Text(verbatim: text("agent.cancelled"))
                    }
                    .couliFont(.caption)
                    .foregroundColor(CouliColor.textSecondary)
                }
                byline
                if !chat.busy, !chat.expired, !message.text.isEmpty || !message.cards.isEmpty {
                    responseActions
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("agent.message.assistant")
        }
    }

    // 每条回答都带 AI 生成标识（BR-TEXT-16），新稿放在回答下方。
    private var byline: some View {
        HStack(spacing: CouliSpacing.s1) {
            CouliIconView(.chat, size: CouliComponentMetric.iconSmall)
            Text(verbatim: message.aiLabel.isEmpty ? text("ai_label") : message.aiLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .couliFont(.caption)
        .foregroundColor(CouliColor.textSecondary)
        .accessibilityElement(children: .combine)
    }

    private func notice(_ card: ChatCard) -> some View {
        let notice = card.noticeKey.map(text) ?? ""
        return VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            Text(verbatim: notice.isEmpty ? card.fallback : notice)
                .couliFont(.footnote).foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if !chat.busy, !chat.expired, !card.actions.isEmpty {
                CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s2) {
                    ForEach(Array(card.actions.enumerated()), id: \.offset) { _, option in
                        CouliButton(option.title, kind: .secondary, size: .compact) {
                            Task { await chat.submit(option.message) }
                        }
                    }
                }
            }
        }
        .couliCard(padding: CouliSpacing.s3)
    }

    private var responseActions: some View {
        HStack(spacing: CouliSpacing.s4) {
            ForEach([true, false], id: \.self) { positive in
                let selected = chat.feedbackStatus[message.id] == positive
                let symbol = positive ? "hand.thumbsup" : "hand.thumbsdown"
                Button {
                    Task { await chat.feedback(message: message.id, positive: positive) }
                } label: {
                    Image(systemName: selected ? symbol + ".fill" : symbol)
                        .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                }
                .accessibilityLabel(Text(verbatim: text(positive ? "agent.draft.like" : "agent.draft.dislike")))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            let reported = chat.reported.contains(message.id)
            Button(action: report) {
                Text(verbatim: text(reported ? "agent.report.reported" : "agent.report.entry"))
                    .couliHitTarget()
            }
            .disabled(reported)
        }
        .foregroundColor(CouliColor.textSecondary)
    }
}

private struct AgentProductRow: View {
    let product: ChatProduct
    @State private var showBasis = false
    @AccessibilityFocusState private var infoFocused: Bool
    let actions: AgentActions

    var body: some View {
        let fields = product.fields
        let offShelf = fields["availability"] as? String == "off_shelf"
        let mapped = ProductCardMapper.map(fields, texts: actions.text, buyEnabled: !offShelf)
        let data = actions.prepare(product, mapped.data)
        let presentation = AgentProductPresentation(
            data: data, shopType: fields["shop_type"] as? String,
            match: fields["match_tag"] as? String, spec: fields["spec_text"] as? String
        )
        let open = { actions.open(product) }
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            ProductCard(
                data, agent: presentation,
                onBuy: {
                    if !offShelf, data.buyState == .normal {
                        actions.buy(product)
                    }
                },
                onDisclaimer: { showBasis = true },
                disclaimerFocus: $infoFocused,
                onOpen: open,
                opensContent: true,
                image: { ProductImage(url: ProductImageSource.url(fields["image"])) }
            )
            .accessibilityIdentifier("agent.product")
            .couliProbe("agent.product." + product.id, role: "card")
            .sheet(isPresented: $showBasis, onDismiss: { infoFocused = true }, content: {
                AgentDisclaimer(lines: mapped.disclaimerLines, texts: actions.text)
                    .presentationDetents([.medium, .large])
            })
            if let label = (fields["ad_label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !label.isEmpty {
                CouliTag(label, style: .neutralInfo)
            }
        }
    }
}
