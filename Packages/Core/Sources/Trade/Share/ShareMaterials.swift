import Foundation

/// createShare（POST /v1/shares）的 operationId 与本页用到的错误码（契约 x-error-codes）。
public enum ShareOperations {
    public static let createShare = "createShare"
    /// 淘宝未授权（带 auth_url / state / auth_methods）。
    public static let taobaoAuth = 30101
    /// 拼多多未备案（带 auth_jump）。
    public static let pddAuth = 30111
}

/// 分享文案的段（契约 ShareCopyParts）。客户端按这里的声明顺序逐行拼接（BR-TEXT-20 细则「分享页文案」）。
public enum ShareCopyPart: String, CaseIterable, Sendable {
    case title
    case priceLine = "price_line"
    case preCouponLine = "pre_coupon_line"
    case couponLine = "coupon_line"
    case tpwdLine = "tpwd_line"
    case linkLine = "link_line"

    /// 末尾固定段（口令行 / 链接行）：不能取消勾选、不能编辑、不能删除（ProductShare-v2「淘口令（必选）」，ProductShareEdit-v2 锁定区）。
    public var isFixed: Bool {
        self == .tpwdLine || self == .linkLine
    }
}

/// 本次分享的预估推广收益（契约 ShareEstPromo，buy_type=share 报价；只在本页给分享者看，不进文案、图片）。
public struct ShareEstPromo: Equatable, Sendable {
    public let minFen: Int64
    public let maxFen: Int64
    public let basis: String
}

/// 一格素材（网格与大图预览同序）：poster_url 非空时第 1 格是海报（含二维码），其后是 images[] 原样顺序。
public struct ShareMaterial: Equatable, Sendable, Identifiable {
    public let index: Int
    public let url: String
    public let isPoster: Bool

    public var id: Int {
        index
    }
}

/// createShare 的 data（契约 ShareMaterials）。复制、预览、系统分享都用这一份（同一个 link）。
public struct ShareMaterials: Equatable, Sendable {
    public let linkId: String
    public let shareUrl: String
    /// 淘宝口令（淘宝必有；京东、拼多多为 nil）。
    public let tpwd: String?
    public let posterUrl: String?
    public let imageUrls: [String]
    /// 本次返回的段（null 与缺失同样不出现，契约 ShareCopyParts）。
    public let parts: [ShareCopyPart: String]
    /// 默认勾选的段（只含本次返回的段）。
    public let includeDefault: Set<ShareCopyPart>
    public let defaultText: String
    public let estPromo: ShareEstPromo?
    public let quotedAt: String?

    public init(
        linkId: String, shareUrl: String, tpwd: String?, posterUrl: String?, imageUrls: [String],
        parts: [ShareCopyPart: String], includeDefault: Set<ShareCopyPart>, defaultText: String,
        estPromo: ShareEstPromo?, quotedAt: String?
    ) {
        self.linkId = linkId
        self.shareUrl = shareUrl
        self.tpwd = tpwd
        self.posterUrl = posterUrl
        self.imageUrls = imageUrls
        self.parts = parts
        self.includeDefault = includeDefault
        self.defaultText = defaultText
        self.estPromo = estPromo
        self.quotedAt = quotedAt
    }

    /// 解析外壳里的 data；必填项缺失或类型不对返回 nil（按生成失败处理，不拼半份物料）。
    public static func parse(_ data: Data?) -> ShareMaterials? {
        guard let object = TJSON.parse(data),
              let linkId = TJSON.string(object["link_id"]), !linkId.isEmpty,
              let shareUrl = TJSON.string(object["share_url"]), !shareUrl.isEmpty,
              let copy = TJSON.object(object["copy"]),
              let defaultText = TJSON.string(copy["default_text"])
        else { return nil }
        let rawParts = TJSON.object(copy["parts"]) ?? [:]
        var parts: [ShareCopyPart: String] = [:]
        for part in ShareCopyPart.allCases {
            if let text = TJSON.string(rawParts[part.rawValue]), !text.isEmpty {
                parts[part] = text
            }
        }
        let include = Set(TJSON.strings(copy["include_default"]).compactMap(ShareCopyPart.init(rawValue:)))
            .filter { parts[$0] != nil }
        let images = TJSON.objects(object["images"]).compactMap { TJSON.string($0["url"]) }
        let promo = TJSON.object(object["est_promo"]).flatMap { promo -> ShareEstPromo? in
            guard let min = TJSON.fen(promo["rebate_min_fen"]), let max = TJSON.fen(promo["rebate_max_fen"]) else {
                return nil
            }
            return ShareEstPromo(minFen: min, maxFen: max, basis: TJSON.string(promo["rebate_basis"]) ?? "")
        }
        return ShareMaterials(
            linkId: linkId, shareUrl: shareUrl, tpwd: TJSON.string(object["tpwd"]).flatMap { $0.isEmpty ? nil : $0 },
            posterUrl: TJSON.string(object["poster_url"]).flatMap { $0.isEmpty ? nil : $0 }, imageUrls: images,
            parts: parts, includeDefault: include, defaultText: defaultText, estPromo: promo,
            quotedAt: TJSON.string(object["quoted_at"])
        )
    }

    /// 素材格（网格与预览同一份、同一顺序）。
    public var materials: [ShareMaterial] {
        var urls: [(String, Bool)] = []
        if let posterUrl {
            urls.append((posterUrl, true))
        }
        urls += imageUrls.map { ($0, false) }
        return urls.enumerated().map { ShareMaterial(index: $0.offset, url: $0.element.0, isPoster: $0.element.1) }
    }

    /// 本次返回、有勾选框的段（声明顺序；固定段不在内）。
    public var optionalParts: [ShareCopyPart] {
        ShareCopyPart.allCases.filter { !$0.isFixed && parts[$0] != nil }
    }

    /// 本次返回的固定段（口令行 / 链接行，声明顺序）。
    public var fixedParts: [ShareCopyPart] {
        ShareCopyPart.allCases.filter { $0.isFixed && parts[$0] != nil }
    }

    /// 有券（返回了券前价或券面额段）：口径末句与「券后价 / 售价」勾选名据此区分（BR-PRICE-17）。
    public var hasCoupon: Bool {
        parts[.couponLine] != nil || parts[.preCouponLine] != nil
    }

    /// 价格口径末句：default_text 里按顺序去掉各段之后剩下的行（服务端已按有券 / 无券选好 price_basis / price_basis.general）；
    /// 取不出时为 nil，由调用方按文案键补。
    public var basisLine: String? {
        var lines = defaultText.components(separatedBy: "\n")
        let values = ShareCopyPart.allCases.compactMap { parts[$0] }
        lines.removeAll { values.contains($0) }
        let rest = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        return rest.isEmpty ? nil : rest
    }
}
