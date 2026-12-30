import ProductSearch

/// 价格档位由搜索页面配置提供。边界用分表示，与筛选请求相同，两个端点都包含。
public enum SearchPricePreset: String, CaseIterable, Sendable {
    case under20 = "under_20"
    case from20To50 = "20_50"
    case from50To100 = "50_100"
    case over100 = "over_100"

    var labelKey: String {
        "search.price.preset." + rawValue
    }

    var range: SearchPriceRange {
        switch self {
        case .under20: SearchPriceRange(lower: nil, upper: 2000)
        case .from20To50: SearchPriceRange(lower: 2000, upper: 5000)
        case .from50To100: SearchPriceRange(lower: 5000, upper: 10000)
        case .over100: SearchPriceRange(lower: 10000, upper: nil)
        }
    }
}

struct SearchPriceRange: Equatable {
    let lower: Int64?
    let upper: Int64?

    var minimumText: String {
        lower.map(SearchPriceInput.yuanText) ?? ""
    }

    var maximumText: String {
        upper.map(SearchPriceInput.yuanText) ?? ""
    }

    enum Issue: Error, Equatable {
        case outOfRange(lower: Bool, upper: Bool)
        case reversed

        var messageKey: String {
            switch self {
            case .outOfRange: SearchKeys.sheetOutOfRange
            case .reversed: SearchKeys.sheetInvalid
            }
        }

        var lowerInvalid: Bool {
            if case let .outOfRange(lower, _) = self {
                return lower
            }
            return true
        }

        var upperInvalid: Bool {
            if case let .outOfRange(_, upper) = self {
                return upper
            }
            return true
        }
    }

    /// 输入过程允许空串和未输入小数部分的末尾小数点。拒绝整次非法编辑，不能把负数或粘贴的长金额截成另一笔价格。
    static func allowsEdit(_ value: String) -> Bool {
        guard value.utf8.count <= 12 else { return false }
        let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count <= 2, let whole = pieces.first, whole.utf8.count <= 9 else { return false }
        if pieces.count == 2, pieces[1].utf8.count > 2 {
            return false
        }
        return pieces.allSatisfy { part in part.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    /// BR-PRICE-15 与 BR-TEXT-14。格式或范围有错时优先提示金额错误，不能先比较大小。
    static func parse(_ minText: String, _ maxText: String) -> Result<Self, Issue> {
        let lower = SearchPriceInput.fen(fromYuan: minText)
        let upper = SearchPriceInput.fen(fromYuan: maxText)
        let lowerOK = valid(lower)
        let upperOK = valid(upper)
        guard lowerOK, upperOK, let lower, let upper else {
            return .failure(.outOfRange(lower: !lowerOK, upper: !upperOK))
        }
        if let lower, let upper, lower > upper {
            return .failure(.reversed)
        }
        return .success(Self(lower: lower, upper: upper))
    }

    private static func valid(_ field: Int64??) -> Bool {
        guard let field else { return false }
        guard let amount = field else { return true }
        return (SearchQuery.priceMinFen...SearchQuery.priceMaxFen).contains(amount)
    }
}
