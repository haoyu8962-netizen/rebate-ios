import BridgeHost
import Clipboard
import Foundation
import Generated
import Privacy
import ProductSearch
import Router

/// 只交给搜索已确认属于该件商品的名称和平台。未找到名称时打开空白输入态。
struct LookupCorrection {
    let title: String?
    let platform: String?
    let productKey: String?
    let actionTitle: String

    init(title: String?, platform: String?, fromCard: Bool = false, productKey: String? = nil) {
        let name = ClipboardText.productName(title)
        self.title = name
        self.productKey = fromCard ? productKey : nil
        actionTitle = ClipboardDraftTexts.text(fromCard && name != nil
            ? "btn.search_similar" : "clipboard.search_by_name")
        self.platform = platform.flatMap { code in
            Platform.allCases.contains { $0.rawValue == code } ? code : nil
        }
    }

    @MainActor var query: String {
        String((title ?? "").prefix(AppClipboard.searchQueryMax))
    }
}

/// 失败行保留自己的位置和平台。平台级停用不提供另一次购买或相似商品入口。
struct LookupProblem {
    let message: String
    let canSearch: Bool

    @MainActor init(_ key: String, platform: String? = nil) {
        if let platform {
            let name = AppSearchTexts().text("platform." + platform)
            message = ClipboardDraftTexts.format(key, ["platform_name": name])
            canSearch = false
        } else {
            message = ClipboardDraftTexts.text(key)
            canSearch = true
        }
    }
}

extension AppClipboard {
    static func searchableError(_ code: Int?) -> Bool {
        code == ParseResultAction.unrecognized || code == ParseResultAction.unsupported
            || code == ParseResultAction.offShelf
    }

    /// 同一判定覆盖直达、结果卡、分享选品以及按钮回调。每次操作前都重读平台状态。
    func lookupProblem(_ card: [String: Any]) -> LookupProblem? {
        guard let code = card["platform"] as? String, Platform.allCases.contains(where: { $0.rawValue == code }),
              let key = card["product_key"] as? String, !key.isEmpty else { return LookupProblem("error.30131") }
        if let known = productUpdates()?.problem(for: key) {
            return LookupProblem(known == .offShelf ? "error.30141" : "no_rebate.notice")
        }
        if let status = purchaseSource?.purchaseStatus(platform: code), status != PlatformPurchase.on.rawValue {
            let message = status == PlatformPurchase.maintenance.rawValue
                ? "error.50301.maintenance" : "platform_no_rebate"
            return LookupProblem(message, platform: code)
        }
        if let raw = card["availability"] {
            switch (raw as? String).flatMap(Availability.init(rawValue:)) {
            case .ok: break
            case .offShelf: return LookupProblem("error.30141")
            case .priceUnavailable: return LookupProblem("agent.notice.price_unavailable")
            case .couponGone: return LookupProblem("agent.coupon_gone")
            default: return LookupProblem("error.30143")
            }
        }
        return rebateProblem(card)
    }

    private func rebateProblem(_ card: [String: Any]) -> LookupProblem? {
        if let raw = card["rebate_basis"] {
            switch (raw as? String).flatMap(RebateBasis.init(rawValue:)) {
            case .amountUnknown, .priceCompareRisk, .loginRequired:
                // 特殊口径不能从缺省金额、占位零值推断无返利。
                return nil
            case .normal: break
            case .noRebate: return LookupProblem("no_rebate.notice")
            default: return LookupProblem("error.30132")
            }
        }
        let amounts = ["rebate_min_fen", "rebate_max_fen"].compactMap { card[$0] }
        if amounts.isEmpty {
            // 只有路由信息的旧卡片种子交详情读取；普通报价不能拿缺失或错误的金额作返利。
            return card["rebate_basis"] == nil && card["availability"] == nil ? nil : LookupProblem("error.30132")
        }
        return amountProblem(amounts)
    }

    private func amountProblem(_ amounts: [Any]) -> LookupProblem? {
        var last: Int64 = 0
        for raw in amounts {
            guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                  !CFNumberIsFloatType(value), value.int64Value >= last else { return LookupProblem("error.30132") }
            last = value.int64Value
        }
        return last > 0 ? nil : LookupProblem("no_rebate.notice")
    }

    func applyCorrection(_ correction: LookupCorrection, origin: String) {
        guard origin == currentOrigin(), deps.privacy() == .consented, overlayClear(), !blockActive else { return }
        let query = correction.query
        if let top = path.last, top.id.uuidString == origin, let fill = fills[top.id] {
            fill(query, correction.platform, correction.productKey)
            return
        }
        var params: [String: JSONValue] = query.isEmpty ? [:] : ["q": .string(query)]
        if let platform = correction.platform {
            params["platform"] = .string(platform)
        }
        let previous = path.last?.id
        if open(Self.searchRoute, params), let id = path.last?.id, id != previous {
            rememberSearchExclusion(correction.productKey, for: id)
        }
    }

    func handleSingleProduct(_ action: ParseAction, origin: String, retry: ParseRetry?) {
        guard let original = action.card else { return }
        let updates = productUpdates()
        updates?.rememberEntry(original)
        let card = updates?.applyingQuote(to: original) ?? original
        if let problem = lookupProblem(card) {
            let correction = LookupCorrection(
                title: ClipboardText.productName(card["title"] as? String) ?? retry?.title,
                platform: card["platform"] as? String, fromCard: true, productKey: card["product_key"] as? String
            )
            show(origin, .notice(problem.message), correction: problem.canSearch ? correction : nil)
            return
        }
        if origin == Self.agentOrigin || !openDetail(card) {
            show(origin, .cardList([ParseRow(card: card, errorCode: nil, hitRaw: nil)], traceId: action.traceId))
        }
    }

    /// 按结果编号和行号回查纠错目标，不信任按钮回传的自由文本。
    func searchByName(_ id: Int64, prefill _: String?, row index: Int? = nil) {
        guard let result = current(id), overlayClear(), !blockActive, !busy else { return }
        let correction: LookupCorrection
        if case let .cardList(rows, _) = result.kind, let index, rows.indices.contains(index) {
            let row = rows[index]
            if let card = row.card {
                guard lookupProblem(card)?.canSearch == true else { return }
                correction = LookupCorrection(title: card["title"] as? String, platform: card["platform"] as? String,
                                              fromCard: true, productKey: card["product_key"] as? String)
            } else {
                guard Self.searchableError(row.errorCode) else { return }
                correction = LookupCorrection(title: nil, platform: row.hitPlatform)
            }
        } else if let valid = result.correction {
            correction = valid
        } else if case .unrecognized = result.kind {
            correction = LookupCorrection(title: nil, platform: nil)
        } else {
            return
        }
        self.result = nil
        applyCorrection(correction, origin: result.origin)
    }

    /// 单件错误只复用本次已通过本地准入的标题。多件时没有确切对应关系，留空。
    func failedCorrection(_ action: ParseAction, retry: ParseRetry?) -> LookupCorrection {
        let hit = action.failedHit
        let items = ClipboardText.productCandidates(retry?.upload ?? "")
        let matches = hit?.hitRaw.map { ClipboardText.productCandidates($0).map(\.value) }
        let belongs = items.count == 1 && (matches == nil || matches == items.map(\.value))
        return LookupCorrection(title: belongs ? retry?.title : nil, platform: hit?.hitPlatform)
    }
}

/// 未识别的外域也保留原文选区，供用户在本机修改。只有明确的平台才可用于搜索回落。
struct LookupRejection: Equatable {
    let platform: String?
}

/// 所有手动入口（包括重试）都在发送前核对本次目标，不从标题、路径中的平台名或嵌套参数推断归属。
struct LookupAdmission {
    private let patterns: LinkPatterns
    private let flags: [String: Any]

    init(config: [String: Any] = [:]) {
        patterns = LinkPatterns.parse(config["link_patterns"] as? [String: Any]) ?? .empty
        flags = (config["features"] as? [String: Any])?["flags"] as? [String: Any] ?? [:]
    }

    func rejection(_ candidate: String) -> LookupRejection? {
        guard let code = platform(for: candidate) else { return LookupRejection(platform: nil) }
        guard let flag = flags["clipboard.enabled." + code] as? NSNumber,
              CFGetTypeID(flag) == CFBooleanGetTypeID(), !flag.boolValue else { return nil }
        return LookupRejection(platform: code)
    }

    private func platform(for candidate: String) -> String? {
        // 输入来自 productCandidates，除了 http(s) 只有符合语法的淘口令。
        guard candidate.contains("://") else { return Platform.taobao.rawValue }
        // G03 也能提取 HTTP。仅借 HTTPS 的主机及路径解析规则核对开关，传输时不改用户提供的原始链接。
        let lookup = candidate.lowercased()
            .hasPrefix("http://") ? "https://" + String(candidate.dropFirst(7)) : candidate
        guard let url = NormalizedURL.parse(lookup) else { return nil }
        if patterns.isEmpty {
            return Self.productHosts.first { $0.value.contains(url.host) }?.key
        }
        let matches = patterns.matches(url)
            .filter { $0.category == LinkCategory.product || $0.category == LinkCategory.promo }
        let codes = Set(matches.map(\.platform))
        guard codes.count == 1, let code = codes.first,
              Platform.allCases.contains(where: { $0.rawValue == code }) else { return nil }
        return code
    }

    // 形态表 v0 为空时只接受已知商品和推广主机，不放行同域的登录、邮箱、文档等网页。
    private static let productHosts: [String: Set<String>] = [
        "taobao": ["e.tb.cn", "m.tb.cn", "item.taobao.com", "item.m.taobao.com", "s.click.taobao.com",
                   "detail.tmall.com", "detail.m.tmall.com", "detail.tmall.hk", "h5.m.taobao.com"],
        "jd": ["item.jd.com", "item.m.jd.com", "item.jd.hk", "item.m.jd.hk", "u.jd.com", "3.cn", "union-click.jd.com"],
        "douyin": ["v.douyin.com", "haohuo.jinritemai.com"],
        "pdd": ["mobile.yangkeduo.com", "p.pinduoduo.com", "m.pinduoduo.com"],
    ]
}
