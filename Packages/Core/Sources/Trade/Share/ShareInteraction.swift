import Foundation

/// 只描述客户端能确定的用户动作。这里没有可放入原始文案、图片、口令或链接的字段。
public enum ShareInteraction: Equatable, Sendable {
    public enum CopyKind: Equatable, Sendable {
        case fullText, tpwdOnly, linkOnly
    }

    public enum Stage: String, Sendable {
        case generate, edit, handoff
    }

    case generated(success: Bool)
    case copied(CopyKind)
    case handoff(ShareHandoffOutcome)
    case cancelled(Stage)
}

public extension ShareController {
    enum Phase: Equatable, Sendable {
        case generating
        case failed(ShareFailure)
        case ready
    }

    /// 生成失败的分类（页面据此选文案与按钮）。
    enum ShareFailure: Equatable, Sendable {
        /// 30101 / 30111：先完成平台授权；之后的重试用新键。
        case authRequired(code: Int)
        /// 服务端明确拒绝（3xxxx 等；同键会被原样重放，重试换新键）。
        case refused(code: Int, reason: String?)
        /// 暂时失败或结果未明（5xxxx、42901、传输失败、本地拒绝、回包解析不了）：本页重试沿用原键。
        case unavailable(code: Int?, reason: String?)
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

    /// 先执行已有的剪贴板写入口，实际写入成功才发事件。文案和链接始终取自当前生成的物料。
    func copyToClipboard(fullText: Bool, write: (String) -> Bool) -> Bool {
        guard canAct, let materials else { return false }
        let value = fullText ? text : code
        guard !value.isEmpty, write(value) else { return false }
        let kind: ShareInteraction.CopyKind = fullText ? .fullText : (materials.tpwd == nil ? .linkOnly : .tpwdOnly)
        if sessionCurrent {
            onInteraction(.copied(kind))
        }
        return true
    }

    func cancelGeneration() {
        guard phase == .generating, sessionCurrent else { return }
        onInteraction(.cancelled(.generate))
        leave()
    }
}
