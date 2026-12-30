import DesignSystem
import Generated
import OrderCore
import SwiftUI

extension OrderDetailScreen {
    // MARK: - 提示条

    /// 页面已有数据时，刷新失败保留订单。仅断网用离线提示，服务端错误沿用真实文案和追踪尾号。
    func refreshNotice(_ snapshot: OrderDetailSnapshot) -> (text: String, icon: CouliIcon)? {
        guard snapshot.detail != nil, snapshot.phase == .stale || snapshot.refreshError != nil else { return nil }
        let time = (snapshot.staleAt ?? snapshot.fetchedAt).map {
            CouliFormat.timeListPast(epochMillis: $0, nowEpochMillis: config.now())
        }
        if let error = snapshot.refreshError, error.actionRaw != OrderErrorKind.networkError {
            let reason = OrderErrorAction.message(texts, error)
            let updated = time.map { texts.format("order_detail.updated_at", ["time": $0]) }
            return ([reason, updated].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\n"), .info)
        }
        let note = time.map { texts.format(OrderKeys.staleData, ["time": $0]) }
        return (note ?? texts.text(OrderErrorAction.networkKey), .wifiOff)
    }

    func staleBanner(_ notice: (text: String, icon: CouliIcon), blocked: Bool) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            HStack(alignment: .center, spacing: CouliSpacing.s2) {
                CouliIconView(notice.icon, size: CouliComponentMetric.iconMedium, relativeTo: .footnote)
                Text(verbatim: notice.text)
                    .couliFont(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            .foregroundColor(CouliColor.statusWarningText)
            // 缓存态的刷新入口：遵守共享 42901 禁用期
            CouliButton(texts.text(OrderKeys.retry), kind: .secondary, size: .compact, isEnabled: !blocked) {
                guard !controller.snapshot.refreshing, refreshNotice(controller.snapshot) != nil else { return }
                retryFromBanner = controller.refresh()
            }
            .accessibilityFocused($retryFocused)
            .couliFocusProbe("orderDetail.staleRetry", focused: retryFocused, requests: retryFocusRequests)
            .onDisappear { retryFromBanner = false }
            .accessibilityIdentifier("orderDetail.staleRetry")
        }
        .padding(CouliSpacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                .fill(CouliColor.statusWarningBackground)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orderDetail.stale")
        .couliProbe("orderDetail.stale", role: "banner")
    }

    // MARK: - 状态卡

    /// 状态卡（第 4 批新稿）：小字「订单状态」+ 眼睛 → 状态标题 17/600 → 一个大金额（+ 实付小字）→ WAITING 的月份灰胶囊 / DEPOSIT_PAID
    /// 提示 → 说明区（其余提示、原因区、差额 / 比价行、申诉中块、卡内按钮、未知状态动作，判定不变）→ 入口行（「问 AI 这笔订单」、状态固有的
    /// 【去提现】改成「查看余额与提现」行；显示条件与去向不变，行间 1 分隔线）。
    func statusCard(_ detail: OrderDetail, actions: OrderActionsView, split: OrderDetailActionSplit,
                    snapshot: OrderDetailSnapshot) -> some View {
        let summary = detail.summary
        let lower = OrderDetailLower(detail: detail, actions: actions, split: split, texts: texts,
                                     helpLinks: config.helpLinks(), nowMs: config.now())
        let entries = entryRows(split.bar)
        return VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                statusCaptionRow(summary)
                if detail.isPriceCompare == true {
                    compareStatus(summary, withHelp: lower.helpByTag)
                } else {
                    statusTitle(summary)
                }
            }
            OrderDetailAmounts(summary: summary, texts: texts, hidden: mask.hidden)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("order.amounts")
            if let month = lower.creditMonth {
                OrderDetailMutedPill(text: texts.format(CreditPeriodText.waitingKey, ["credit_period": month]),
                                     probe: "orderDetail.creditPill")
                    .accessibilityIdentifier("orderDetail.hint")
            }
            if let hint = lower.depositHint {
                OrderProbedText(hint, style: .footnote, probeID: "orderDetail.hint")
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("orderDetail.hint")
            }
            if lower.hasContent {
                lowerSection(lower, blocked: snapshot.blocked || snapshot.refreshing)
            }
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                        if index > 0 {
                            Rectangle()
                                .fill(CouliColor.borderSubtle)
                                .frame(height: CouliComponentMetric.controlBorderWidth)
                                .accessibilityHidden(true)
                        }
                        entryRow(entry)
                    }
                }
            }
        }
        .couliCard()
        .accessibilityElement(children: .contain)
        .couliProbe("orderDetail.statusCard", role: "card")
    }

    /// 首行：小字「订单状态」（分享单写「分享订单」，同新稿分享订单详情；文案取不到时不画）+ 行尾眼睛（视觉 20、命中 44，命中区透明外扩、
    /// 不撑高本行）。
    func statusCaptionRow(_ summary: OrderSummary) -> some View {
        HStack(alignment: .center, spacing: CouliSpacing.s2) {
            let caption = summary.isShare ? texts.text(OrderKeys.tabShareOrders) : texts.text(OrderKeys.statusCaption)
            if !caption.isEmpty {
                OrderProbedText(caption, style: .caption, probeID: "orderDetail.status.caption")
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: CouliSpacing.s2)
            let inset = -max(0, (CouliHitTarget.minimum - statusIconSize) / 2)
            AmountMaskButton(mask: mask, texts: texts)
                .fixedSize()
                .padding([.vertical, .trailing], inset)
        }
    }

    /// 状态标题（部分扣回的 {z} 与隐藏规则同原状态文案）：读屏标题。
    func statusTitle(_ summary: OrderSummary) -> some View {
        OrderProbedText(OrderStatusLine.label(summary, texts: texts, hidden: mask.hidden), style: .body,
                        weight: .couliSemibold, probeID: "orderDetail.status.title")
            .foregroundColor(CouliColor.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("orderDetail.status")
    }

    /// 状态卡底部的入口行：【问问 AI】（有 AI 助手入口时，去向由 App 给，G-I02）在前，状态固有按钮（【去提现】，G-O06）在后。
    func entryRows(_ bar: [OrderActionButton]) -> [OrderDetailEntry] {
        var rows: [OrderDetailEntry] = []
        if config.showAgent, let onAskAI = config.onAskAI {
            rows.append(OrderDetailEntry(
                title: texts.pick(OrderKeys.askAIOrder, or: OrderKeys.askAI), id: "orderDetail.askAI", action: onAskAI
            ))
        }
        for button in bar {
            let title = button.actionRaw == "withdraw"
                ? texts.pick(OrderKeys.walletEntry, or: button.labelKey) : texts.text(button.labelKey)
            rows.append(OrderDetailEntry(title: title, id: "orderDetail.action.\(button.actionRaw)") {
                perform(button)
            })
        }
        return rows
    }

    /// 入口行：文字 17 + 行尾 ›，整行一个目标（≥ 44）。
    func entryRow(_ entry: OrderDetailEntry) -> some View {
        Button(action: entry.action) {
            HStack(alignment: .center, spacing: CouliSpacing.s2) {
                OrderProbedText(entry.title, style: .body, probeID: entry.id + ".label")
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: CouliSpacing.s2)
                CouliIconView(.chevron, size: CouliComponentMetric.iconInline, relativeTo: .body)
                    .foregroundColor(CouliColor.textSecondary)
            }
            .padding(.vertical, CouliSpacing.s2)
            .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
            .contentShape(Rectangle())
        }
        .buttonStyle(OrderChipButtonStyle())
        .accessibilityLabel(Text(verbatim: entry.title))
        .accessibilityIdentifier(entry.id)
        .couliProbe(entry.id, role: "row")
    }

    // MARK: - 商品

    /// 商品卡（第 4 批新稿）：64 图 + 右列（平台实底标签 + 标题 → 件数 → 单号 +【复制】，同原排法）+ 有「查看商品」时行尾 ›。
    /// 「查看商品」（F-ORD-16，只带 platform、product_key）：整卡可点，行尾 › 是读屏与可点的独立按钮；【复制】是独立目标、点击不穿透。
    /// 分享单其他商品：占位底 + 文档图标、没有「查看商品」、脱敏单号无复制。
    func productCard(_ detail: OrderDetail) -> some View {
        let summary = detail.summary
        let title = OrderTitleImage.view(summary)
        let view = ViewProductEntry.view(detail)
        // 渲染这一刻固定【复制】票据（执行器、会话、详情版本、单号；共性第 41 条）
        let ticket = controller.copyTicket()
        let titleText = title.title ?? title.titleKey.map(texts.text)
        return HStack(alignment: .top, spacing: CouliSpacing.s3) {
            OrderImage(url: title.imageUrl, texts: texts, otherProduct: summary.isOtherProduct,
                       probe: "orderDetail.product")
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                productTitle(summary, title: titleText)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: productSpeech(summary, title: titleText)))
                OrderListNumber(summary: summary, texts: texts, probe: "orderDetail.product") {
                    controller.copyOrderNo(ticket, rendered: $0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let view {
                Button {
                    config.onOpen(view)
                } label: {
                    CouliIconView(.chevron, size: CouliComponentMetric.iconInline, relativeTo: .body)
                        .foregroundColor(CouliColor.textSecondary)
                        .couliProbe("orderDetail.viewProduct.label", role: "icon")
                        .couliHitTarget()
                }
                .buttonStyle(CouliPlainButtonStyle())
                .padding(.trailing, -CouliSpacing.s3)
                .couliProbe("orderDetail.viewProduct", role: "hit")
                .accessibilityLabel(Text(verbatim: texts.text(OrderKeys.viewProduct)))
                .accessibilityIdentifier("orderDetail.viewProduct")
            }
        }
        .padding(CouliSpacing.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { productCardTap(view) }
        .couliCard(padding: 0)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orderDetail.product")
        .couliProbe("orderDetail.product", role: "card")
    }

    /// 商品卡整卡点击（界面规则 ios.md §5）：卡底是一个 Button，按下时卡面变暗（CouliPlainButtonStyle 的按下浅底）；
    /// 图与标题不接点击、点上去落到卡底；【复制】与行尾 › 是叠在上面的独立按钮。读屏仍由行尾 › 承担「查看商品」，卡底不重复进读屏。
    @ViewBuilder func productCardTap(_ view: RouteTarget?) -> some View {
        if let view {
            Button {
                config.onOpen(view)
            } label: {
                RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous)
                    .fill(Color.clear)
                    .contentShape(RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous))
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.card))
            .accessibilityHidden(true)
        }
    }

    /// 平台实底标签 + 标题（14/600，不省略）→ 件数 12。
    @ViewBuilder func productTitle(_ summary: OrderSummary, title: String?) -> some View {
        let platform = texts.pick("platform.tag." + summary.platform, or: "platform." + summary.platform)
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            if let title {
                if platform.isEmpty {
                    Text(verbatim: title)
                        .couliFont(.footnote, weight: .couliSemibold)
                        .foregroundColor(CouliColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    BadgedTitle(platform: platform, platformCode: summary.platform, title: title, style: .footnote,
                                weight: .couliSemibold, lineLimit: nil, solidBadge: true)
                }
            } else if !platform.isEmpty {
                PlatformBadge(platform, platformCode: summary.platform)
            }
            if let quantity = summary.quantity {
                Text(verbatim: texts.format(OrderKeys.quantity, ["n": String(quantity)]))
                    .couliFont(.caption)
                    .foregroundColor(CouliColor.textSecondary)
            }
        }
        .couliProbe("orderDetail.product.title", role: "text")
    }

    /// 商品块读名：平台、商品名、件数、单号（分享单脱敏号「*」读作「星号」）。
    func productSpeech(_ summary: OrderSummary, title: String?) -> String {
        var parts: [String] = []
        let platform = texts.text("platform." + summary.platform)
        if !platform.isEmpty {
            parts.append(platform)
        }
        if let title {
            parts.append(title)
        }
        if let quantity = summary.quantity {
            parts.append(texts.format(OrderKeys.quantity, ["n": String(quantity)]))
        }
        if let number = OrderNumberDisplay.view(summary).text {
            let spoken = OrderNumberDisplay.spoken(number, star: texts.text(OrderKeys.starSpoken))
            parts.append(texts.format(OrderKeys.orderNo, ["no": spoken]))
        }
        return parts.joined(separator: PriceTerms.spokenPause)
    }
}

/// 状态卡底部的一个入口行。
struct OrderDetailEntry {
    let title: String
    let id: String
    let action: () -> Void
}
