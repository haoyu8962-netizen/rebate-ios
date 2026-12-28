import DesignSystem
import OrderCore
import SwiftUI

/// 列表卡（第 4 批新稿「我的订单」）：首行 状态圆点 + 状态文字，右侧「尾号 xxxx」（分享单写服务端脱敏号原样）→ 64 商品图 + 右列
/// （平台实底标签 + 标题两行 → 付款时间）→ 末行一个金额（预估返 / 实返 / 返利 / 推广收益；已付定金写定金；本单无返利与未知状态不写金额）+ ›。
/// 实付、件数、完整单号不在卡上显示，进详情看（整卡读屏仍按原读法读出，`OrderCardSpeech`）。
/// 整卡是一个打开详情的目标、读屏一项；自购单的完整单号复制收进长按菜单与读屏自定义动作（分享单不可复制，长按也不出菜单）。
struct OrderCard: View {
    let item: OrderSummary
    let texts: OrderTexts
    let hidden: Bool
    let now: Int64
    let onOpen: () -> Void
    let onCopy: (String) -> Void
    let retryAmount: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var probe: String {
        "order.card.\(item.orderId)"
    }

    var body: some View {
        let number = OrderNumberDisplay.view(item)
        let amounts = OrderAmountProjection(item, surface: .list)
        VStack(spacing: 0) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                    header(number)
                    product
                    if !amounts.failed {
                        footer
                    }
                }
                .padding(CouliSpacing.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.card))
            // 只读整卡摘要。长按与旁白自定义动作共用复制回调，分享单不提供该动作。
            .accessibilityLabel(Text(verbatim: OrderCardSpeech.label(item, texts: texts, hidden: hidden)))
            .modifier(OrderCopyAction(number: number, texts: texts, onCopy: onCopy))
            .accessibilityIdentifier(number.copyable ? "order.number" : "order.maskedNumber")
            .modifier(OrderCopyMenu(number: number, texts: texts, onCopy: onCopy))
            if amounts.failed {
                OrderAmountFailure(texts: texts, retry: retryAmount)
                    .padding([.horizontal, .bottom], CouliSpacing.s4)
            }
        }
        .couliCard(padding: 0)
        .couliProbe(probe, role: "card")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(probe)
    }

    /// 首行：状态点 + 状态文字（部分扣回的 {z} 与隐藏规则同原状态文案）；右侧单号尾号。放不下时尾号换到下一行（不截断）。
    private func header(_ number: OrderNumberView) -> some View {
        let tailText = OrderCardTail.text(number, texts: texts)
        return CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
            HStack(alignment: .center, spacing: CouliSpacing.s2) {
                Circle()
                    .fill(OrderTone.color(item.displayStatus))
                    .frame(width: CouliSpacing.s2, height: CouliSpacing.s2)
                    .couliProbe(probe + ".status.icon", role: "icon")
                OrderProbedText(OrderStatusLine.label(item, texts: texts, hidden: hidden), style: .footnote,
                                weight: .couliSemibold, probeID: probe + ".status.label")
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .couliProbe(probe + ".status", role: "status")
            if let tailText {
                OrderProbedText(tailText, style: .caption, monospacedDigits: true, probeID: probe + ".number")
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize()
                    .couliFlowPushTrailing(.always)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var product: some View {
        let title = OrderTitleImage.view(item)
        let platform = texts.pick("platform.tag." + item.platform, or: "platform." + item.platform)
        return HStack(alignment: .top, spacing: CouliSpacing.s3) {
            OrderImage(url: title.imageUrl, texts: texts, otherProduct: item.isOtherProduct, probe: probe)
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                if let text = title.title ?? title.titleKey.map(texts.text) {
                    let color = item.isOtherProduct ? CouliColor.textSecondary : CouliColor.textPrimary
                    Group {
                        if platform.isEmpty {
                            Text(verbatim: text)
                                .couliFont(.footnote, weight: .couliSemibold)
                                .foregroundColor(color)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            BadgedTitle(platform: platform, platformCode: item.platform, title: text, style: .footnote,
                                        weight: .couliSemibold, lineLimit: 2, solidBadge: true, color: color)
                        }
                    }
                    .couliProbe(probe + ".title", role: "text")
                } else if !platform.isEmpty {
                    PlatformBadge(platform, platformCode: item.platform)
                        .couliProbe(probe + ".badge", role: "badge")
                }
                if let paid = OrderFormat.paidMillis(item) {
                    let time = CouliFormat.timeListPast(epochMillis: paid, nowEpochMillis: now)
                    OrderProbedText(texts.format(OrderKeys.paidAt, ["time": time]).nonEmpty ?? time, style: .caption,
                                    monospacedDigits: true, probeID: probe + ".time")
                        .foregroundColor(CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 末行：一个金额（`OrderAmountLine`：放不下时金额换行或框内横滑，不截断）+ 行尾 ›（辅助字号档不画 ›，整行留给金额）。
    private var footer: some View {
        HStack(alignment: .center, spacing: CouliSpacing.s2) {
            if let primary = OrderPrimaryAmount.cell(item) {
                let slots = OrderAmountProjection(item, surface: .list)
                OrderAmountLine(
                    label: texts.text(primary.cell.labelKey),
                    amount: OrderListAmountText.display(
                        primary.cell, hidden: hidden, expected: primary.rebate ? slots.rebate : slots.paid
                    ),
                    style: .body, weight: .couliSemibold,
                    probe: probe + ".amount." + (primary.rebate ? "right" : "left")
                )
                .foregroundColor(OrderPrimaryAmount.color(primary.cell, rebate: primary.rebate, hidden: hidden,
                                                          status: item.displayStatus,
                                                          expected: primary.rebate ? slots.rebate : slots.paid))
            }
            if dynamicTypeSize.isAccessibilitySize {
                // 辅助字号档不画行尾 ›（它随字号放大后占掉约 45pt，320 宽下金额会被挤进横滑并渐隐尾数）；整卡本来就是一个点击目标
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: CouliSpacing.s2)
                CouliIconView(.chevron, size: CouliComponentMetric.iconInline, relativeTo: .body)
                    .foregroundColor(CouliColor.textSecondary)
            }
        }
    }
}

/// 卡上右上角的单号：自购单「尾号 {后 4 位}」；分享单写服务端脱敏号原样（不再截取，BR-TEXT-02 细则「订单号的显示」）；坏数据不写。
@MainActor
enum OrderCardTail {
    static func text(_ number: OrderNumberView, texts: OrderTexts) -> String? {
        guard let raw = number.text else { return nil }
        guard number.copyable else { return raw }
        let tail = String(raw.suffix(4))
        return texts.format(OrderKeys.tail, ["tail": tail]).nonEmpty
            ?? texts.format(OrderKeys.ledgerTail, ["tail": tail]).nonEmpty ?? tail
    }
}

/// 自购单的长按菜单「复制订单号」（完整单号，经页面的复制票据核对后写剪贴板）；分享单与坏数据不加菜单。
struct OrderCopyMenu: ViewModifier {
    let number: OrderNumberView
    let texts: OrderTexts
    let onCopy: (String) -> Void

    func body(content: Content) -> some View {
        if number.copyable, let raw = number.text {
            content.contextMenu {
                Button {
                    onCopy(raw)
                } label: {
                    Label {
                        Text(verbatim: texts.format(OrderKeys.copySpoken, ["no": raw]))
                    } icon: {
                        // 同 CouliIcon.copy（系统菜单里只认 Image）
                        Image(systemName: "doc.on.doc")
                    }
                }
                .accessibilityIdentifier("order.copy")
            }
        } else {
            // 没有菜单时，长按抬手也不能当作轻点进入详情。
            content.highPriorityGesture(LongPressGesture().onEnded { _ in })
        }
    }
}

/// 读屏的「复制订单号 {no}」自定义动作（只给可复制的自购单）。
struct OrderCopyAction: ViewModifier {
    let number: OrderNumberView
    let texts: OrderTexts
    let onCopy: (String) -> Void

    func body(content: Content) -> some View {
        if number.copyable, let raw = number.text {
            content.accessibilityAction(named: Text(verbatim: texts.format(OrderKeys.copySpoken, ["no": raw]))) {
                onCopy(raw)
            }
        } else {
            content
        }
    }
}

extension String {
    /// 空串为 nil（新稿文案键取不到时退回原写法用）。
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
