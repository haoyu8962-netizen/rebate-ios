import AgentCore
import DesignSystem
import SwiftUI

struct AgentMessageRow: View {
    @ObservedObject var chat: AgentChatController
    let actions: AgentActions
    let message: ChatMessage
    let report: () -> Void

    private var text: (String) -> String {
        actions.text
    }

    var body: some View {
        if message.fromUser {
            Text(verbatim: message.text)
                .padding(CouliSpacing.s3)
                .background(CouliColor.brandSubtle, in: RoundedRectangle(cornerRadius: CouliRadius.card))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("agent.message.user")
        } else {
            VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                AiLabel(message.aiLabel.isEmpty ? text("ai_label") : message.aiLabel)
                if !message.text.isEmpty {
                    Text(verbatim: message.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(message.cards) { card in
                    if card.products.isEmpty {
                        let notice = card.noticeKey.map(text) ?? ""
                        Text(verbatim: notice.isEmpty ? card.fallback : notice)
                            .couliFont(.footnote).foregroundColor(CouliColor.textSecondary)
                        if !chat.busy, !chat.expired {
                            ForEach(Array(card.actions.enumerated()), id: \.offset) { _, option in
                                Button(option.title) { Task { await chat.submit(option.message) } }
                            }
                        }
                    } else {
                        ForEach(card.products) { product in AgentProductRow(product: product, actions: actions) }
                        Text(verbatim: text("agent.disclaimer.commission"))
                            .couliFont(.caption).foregroundColor(CouliColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if message.stopped {
                    Text(verbatim: text("agent.cancelled")).couliFont(.caption)
                }
                if !chat.busy, !chat.expired, !message.text.isEmpty || !message.cards.isEmpty {
                    responseActions
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("agent.message.assistant")
        }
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
            Button(text(reported ? "agent.report.reported" : "agent.report.entry"), action: report)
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
                image: { ProductRemoteImage(url: ProductImageSource.url(fields["image"])) }
            )
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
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
