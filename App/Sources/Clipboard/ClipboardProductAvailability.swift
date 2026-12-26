import Clipboard
import DesignSystem
import Foundation
import ProductSearch
import Router
import SwiftUI
import Trade

/// 识别出来的停止状态没有购买入口，只带站内搜索要用的字段。
struct ClipboardProductIssue: Equatable {
    let reason: ProductStop.Reason
    let platform: String?
    let title: String?
    let prefill: String?

    var button: String {
        title == nil ? "clipboard.search_by_name" : "btn.search_similar"
    }

    @MainActor var search: [String: JSONValue] {
        var item: [String: Any] = [:]
        item["title"] = title ?? prefill
        item["platform"] = platform
        return OpenPurchaseController.similarParams(item).mapValues { .string($0) }
    }

    @MainActor init?(_ row: ParseRow, products: ProductSession) {
        let card = row.card ?? [:]
        let known = products.stop(card)
        let error = row.errorCode.flatMap(ProductStop.Reason.init(rawValue:))
        guard let reason = known?.reason ?? ProductStop.initialReason(card) ?? error else { return nil }
        self.reason = reason
        let raw = known?.platform ?? card["platform"] as? String ?? row.hitPlatform
        guard reason != .jdUnsupported || raw == nil || raw == "jd" else { return nil }
        platform = raw
            .flatMap { SearchTabs.candidates.contains($0) ? $0 : nil } ?? (reason == .jdUnsupported ? "jd" : nil)
        title = known?.title ?? (card["title"] as? String).flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
        prefill = title == nil ? row.searchHint : nil
    }
}

extension AppClipboard {
    /// 只在 parse 完成且归属已校验后写入会话。渲染与点击时只读，不在 SwiftUI 的 body 中发布。
    func receiveProducts(_ rows: [ParseRow]) -> [ParseRow] {
        for row in rows {
            if let item = row.card {
                _ = products.initialStop(item)
            }
        }
        return rows.map { row in
            guard let issue = productIssue(row) else { return row }
            // 不保留停购卡的报价、推广链接、图片、店铺或口令。原商品号供重新进入其他入口时查会话。
            let stripped = row.card?
                .filter { ["product_key", "platform", "title", "availability", "rebate_basis"].contains($0.key) }
            var result = ParseRow(card: stripped, errorCode: row.errorCode, hitRaw: nil, hitPlatform: issue.platform)
            result.searchHint = issue.prefill
            return result
        }
    }

    func resultRow(_ action: ParseAction, title: String?) -> ParseRow? {
        var row = ParseRow(card: action.card, errorCode: action.errorCode, hitRaw: nil, hitPlatform: action.hitPlatform)
        guard (action.actionRaw == ParseResultAction.openDetail && action.card != nil) ||
            (action.actionRaw == ParseResultAction.notice && productIssue(row) != nil) else { return nil }
        row.searchHint = ClipboardText.productTitleHint(title, extracted: true) ?? action.searchHint
        return receiveProducts([row]).first
    }

    func productIssue(_ row: ParseRow) -> ClipboardProductIssue? {
        ClipboardProductIssue(row, products: products)
    }

    func availableCard(_ row: ParseRow) -> [String: Any]? {
        guard productIssue(row) == nil, let item = row.card else { return nil }
        return products.visible(item)
    }

    func searchSimilar(_ id: Int64, row index: Int) {
        guard let result = current(id), case let .cardList(rows, _) = result.kind, rows.indices.contains(index),
              overlayClear(), !blockActive, !busy, let issue = productIssue(rows[index]) else { return }
        self.result = nil
        open(Self.searchRoute, issue.search)
    }

    func lookupSimilar(_ draft: RebateLookup, index: Int, revision: Int) {
        guard lookup === draft, !draft.returningFromDetail, draft.origin == currentOrigin(),
              draft.revision == revision, draft.rows.indices.contains(index), pasteEnabled, !blockActive,
              let issue = productIssue(draft.rows[index]) else { return }
        closeLookup(draft)
        open(Self.searchRoute, issue.search)
    }
}

struct ClipboardProductIssueView: View {
    let issue: ClipboardProductIssue
    let multiple: Bool
    let index: Int
    let enabled: Bool
    let search: () -> Void

    var body: some View {
        let texts = AppSearchTexts()
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            if multiple, let title = issue.title {
                Text(verbatim: title)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                    .lineLimit(2)
            }
            Text(verbatim: texts.text(issue.reason.messageKey))
                .couliFont(.body, weight: .couliSemibold)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundColor(CouliColor.textPrimary)
                .accessibilityIdentifier("clipboard.stopped.reason.\(index)")
            CouliButton(texts.text(issue.button), kind: .secondary, size: .compact, isEnabled: enabled, action: search)
                .accessibilityIdentifier("clipboard.stopped.search.\(index)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .couliCard(padding: CouliSpacing.s3)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("clipboard.stopped.\(index)")
    }
}

extension ParseRow {
    /// 多行解析失败时只提示已知域名或平台。原始口令、链接参数和服务端回显的其他文字不进列表或读屏。
    var sourceCaption: String? {
        if let hitRaw, let candidate = ClipboardCandidate.extract(hitRaw, rules: .defaults, shareDomains: []).first,
           candidate.raw == hitRaw {
            return candidate.display ?? ClipboardDraftTexts.text(candidate.displayKey)
        }
        guard let hitPlatform, ["taobao", "tmall", "jd", "pdd"].contains(hitPlatform) else { return nil }
        return ClipboardDraftTexts.text("platform.tag." + hitPlatform)
    }
}
