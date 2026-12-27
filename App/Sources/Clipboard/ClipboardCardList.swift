import Clipboard
import DesignSystem
import ProductSearch
import SwiftUI

/// 识别卡半屏（HomeClipboardCard-v3；APP-11v-b）：只有 1 张商品卡时无标题，只有把手与右上关闭（标题只作半屏容器的读屏名），
/// 卡下一句价格口径（只看显示了价格的卡）。多卡弹层（G09，没有专稿）：底部半屏「识别到的商品」，按搜索卡样式列出；点卡片或购买按钮都以这张卡为种子打开详情（A03 同口径）；
/// 行内 error_code 的那条置灰、写该码文案（30132 另给【用商品名搜索】，5xxxx 带 trace6）。42901 共享禁用期内卡片、购买按钮、
/// 【用商品名搜索】一并置灰（执行层 openCard / searchByName 另拦，共性第 31 条）。平台购买状态与搜索卡同一映射（`cardMapping`，R3-01）。
struct ClipboardCardList: View {
    @ObservedObject var clipboard: AppClipboard
    let id: Int64
    let rows: [ParseRow]
    let traceId: String?

    /// 只有 1 张商品卡（HomeClipboardCard-v3）：不画标题。
    private var single: Bool {
        rows.count == 1 && (rows[0].card != nil || clipboard.productIssue(rows[0]) != nil)
    }

    /// 卡下的价格口径句（显示了价格的卡才算；④ 查不到价格不配「券后价按单件计算…」）。
    private var footer: String? {
        let priced = rows.compactMap(clipboard.availableCard).filter { !ProductCardMapper.priceUnavailable($0) }
        guard let key = ProductDisclaimers.footerKeys(priced).first(where: {
            $0.hasPrefix(ProductDisclaimers.priceBasis)
        }) else { return nil }
        let text = AppSearchTexts().text(key)
        return text.isEmpty ? nil : text
    }

    var body: some View {
        CouliSheet(
            title: ClipboardDraftTexts.text("clipboard.card_list.title"),
            closeLabel: ClipboardDraftTexts.text("clipboard.card_list.close"),
            showsTitle: !single,
            closeID: "clipboard.cards.close",
            alwaysScrollBody: true,
            systemPresentation: true,
            onClose: { clipboard.dismissResult(id) },
            content: {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if let issue = clipboard.productIssue(row) {
                        ClipboardProductIssueView(
                            issue: issue,
                            multiple: !single,
                            index: index,
                            enabled: !clipboard.blocked
                        ) {
                            clipboard.searchSimilar(id, row: index)
                        }
                    } else if let card = clipboard.availableCard(row) {
                        let mapping = clipboard.cardMapping(card)
                        ProductCard(
                            mapping.data,
                            onBuy: { clipboard.openCard(id, card: card) },
                            onOpen: { clipboard.openCard(id, card: card) },
                            opensContent: true,
                            framed: !single,
                            image: {
                                ProductImage(url: ProductImageSource.url(card["image"]))
                            }
                        )
                        .disabled(clipboard.blocked)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("clipboard.card.\(index)")
                    } else {
                        errorRow(row, index: index)
                    }
                }
                if let footer {
                    Text(verbatim: footer)
                        .couliFont(.caption)
                        .foregroundColor(CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("clipboard.cards.footer")
                }
            }, actions: {
                EmptyView()
            }
        )
        .accessibilityIdentifier("clipboard.cardList")
    }

    private func errorRow(_ row: ParseRow, index: Int) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            if let source = row.sourceCaption {
                Text(verbatim: source)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text(verbatim: AppClipboard.rowText(row, traceId: traceId))
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
            if row.errorCode == ParseResultAction.unrecognized {
                Button {
                    clipboard.searchByName(id, prefill: row.searchHint)
                } label: {
                    Text(verbatim: ClipboardDraftTexts.text("clipboard.search_by_name"))
                        .couliFont(.footnote, weight: .couliSemibold)
                        .foregroundColor(clipboard.blocked ? CouliColor.textSecondary : CouliColor.textLink)
                        .frame(minHeight: CouliHitTarget.minimum, alignment: .leading)
                }
                .buttonStyle(CouliPlainButtonStyle())
                .disabled(clipboard.blocked)
            }
        }
        .padding(CouliSpacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous)
                .fill(CouliColor.backgroundMuted)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("clipboard.cardError.\(index)")
    }
}

extension AppClipboard {
    /// 多卡弹层商品卡的展示映射（R3-01，共性第 32 条，APP-06a 共性第 31 条）：与搜索卡同一映射——先 ProductCardMapper.map，再按本平台的
    /// 购买状态 applyPurchaseStatus（not_launched 隐藏返利金额、预估返后及其读屏金额，按钮置灰「{平台}返利即将开放」；maintenance 按钮置灰
    /// 「稍后再试」）。每次现取状态；配置变化经 `purchaseRevision` 发布重画。单卡结果打开的详情页由 ProductDetailController 用同一来源。
    func cardMapping(_ card: [String: Any], texts: (String) -> String = AppSearchTexts().text) -> ProductCardMapping {
        var mapping = ProductCardMapper.map(card, texts: texts)
        let platform = card["platform"] as? String ?? ""
        mapping.data = ProductCardMapper.applyPurchaseStatus(
            mapping.data, statusRaw: purchaseSource?.purchaseStatus(platform: platform), texts: texts
        )
        if blocked {
            mapping.data.buyState = .disabled
        }
        return mapping
    }
}

extension View {
    /// 多卡弹层盖在整个导航栈上：发起页仍是当前页时显示（结果绑定发起页）。
    func clipboardCardSheet(_ clipboard: AppClipboard) -> some View {
        modifier(ClipboardCardSheet(clipboard: clipboard))
    }
}

private struct ClipboardCardSheet: ViewModifier {
    @ObservedObject var clipboard: AppClipboard

    private struct Listing: Identifiable {
        let id: Int64
        let rows: [ParseRow]
        let traceId: String?
    }

    private var list: Listing? {
        guard let result = clipboard.result, clipboard.current(result.id) != nil,
              case let .cardList(rows, traceId) = result.kind
        else { return nil }
        return Listing(id: result.id, rows: rows, traceId: traceId)
    }

    func body(content: Content) -> some View {
        let list = list
        let draft = clipboard.lookup.flatMap { !$0.selectingShare && $0.origin == clipboard.currentOrigin() ? $0 : nil }
        // 用户下滑时只关闭开始展示的那次识别，不能清除随后到达的新结果。
        let cards = Binding(get: { list }, set: { next in
            if next == nil, let list {
                clipboard.dismissResult(list.id)
            }
        })
        content.sheet(item: cards) { active in
            ClipboardCardList(clipboard: clipboard, id: active.id, rows: active.rows, traceId: active.traceId)
        }
        .sheet(item: Binding(get: { draft }, set: { next in
            // 系统下滑是放弃草稿。因跳转详情而收起时，保留原查询供返回后继续查看。
            guard next == nil, let draft, !draft.returningFromDetail,
                  draft.origin == clipboard.currentOrigin() else { return }
            clipboard.closeLookup(draft)
        })) { active in
            RebateLookupView(clipboard: clipboard, draft: active)
        }
    }
}
