import Foundation

public extension ShareController {
    enum Phase: Equatable, Sendable {
        case generating
        case failed(ShareFailure)
        case ready
        case sessionChanged
    }

    /// 生成失败的分类（页面据此选文案与按钮）。
    enum ShareFailure: Equatable, Sendable {
        /// 30101 / 30102 / 30111：先完成平台授权，返回时须复核同一平台绑定后才能用新键继续。
        case authRequired(code: Int)
        /// 服务端明确拒绝（3xxxx 等；同键会被原样重放，重试换新键）。
        case refused(code: Int, reason: String?)
        /// 暂时失败或结果未明（5xxxx、42901、传输失败、本地拒绝、回包解析不了）：本页重试沿用原键。
        case unavailable(code: Int?, reason: String?)

        /// 页面按钮和执行器共用一份口径。授权、商品失效、返利停用及未成年不走普通重试。
        public var canRetry: Bool {
            switch self {
            case .authRequired: false
            case let .refused(code, _): ![30101, 30102, 30111, 30121, 30131, 30141, 30143, 30153, 30413].contains(code)
            case .unavailable: true
            }
        }
    }

    /// 本页的请求参数（路由参数 + 详情交来的 item_ref；整页固定，同键同体）。
    struct Request: Equatable, Sendable {
        public let platform: String
        public let productKey: String
        public let itemRef: String?
        public let sourceLinkId: String?

        public init(platform: String, productKey: String, itemRef: String? = nil, sourceLinkId: String? = nil) {
            self.platform = platform
            self.productKey = productKey
            self.itemRef = itemRef
            self.sourceLinkId = sourceLinkId
        }

        /// 请求体（键排序的稳定字节；同一个键重试发同一份）。
        var body: String {
            var fields: TradeObject = ["platform": platform, "product_key": productKey]
            if let itemRef, !itemRef.isEmpty {
                fields["item_ref"] = itemRef
            }
            if let sourceLinkId, !sourceLinkId.isEmpty {
                fields["source_link_id"] = sourceLinkId
            }
            return TJSON.encode(fields)
        }
    }
}

extension ShareOperations {
    /// 30102 是通用授权失效的兼容分支。京东和未知平台不能因错误码进入其他平台的授权。
    static func requiresAuthorization(_ code: Int, platform: String) -> Bool {
        (platform == "taobao" && (code == taobaoAuth || code == 30102)) || (platform == "pdd" && code == pddAuth)
    }
}
