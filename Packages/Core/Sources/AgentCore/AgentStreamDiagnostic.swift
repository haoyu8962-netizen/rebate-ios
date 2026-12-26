import Foundation

/// 诊断字段来自协议头或计数，不暴露帧内容、用户输入、商品数据或客户端请求体（03 §4.7）。
public struct AgentStreamDiagnostic: Equatable, Sendable {
    public enum Limit: Sendable, Equatable {
        case text, cards, frames
    }

    public enum Issue: Sendable, Equatable {
        case sequenceGap(expected: Int, received: Int)
        case frameTooLarge
        case limit(Limit)
        case unknownEvent(String)
    }

    public let runID: String?
    public let messageID: String?
    public let issue: Issue

    init(runID: String?, messageID: String?, issue: Issue) {
        // 两个 ID 均是契约里的 entity_id，非 UUID 值不写入诊断队列。
        self.runID = Self.identifier(runID)
        self.messageID = Self.identifier(messageID)
        self.issue = issue
    }

    private static func identifier(_ raw: String?) -> String? {
        guard let raw, raw.utf8.count == 36, UUID(uuidString: raw) != nil else { return nil }
        return raw
    }

    static func typeName(_ raw: String) -> String {
        // event 只记录类型标识符。格式异常的头也不容许把链接、原文或多行数据带入事件。
        guard !raw.isEmpty, raw.utf8.allSatisfy({ byte in
            switch byte {
            case 48...57, 65...90, 97...122, 45, 46, 95: true
            default: false
            }
        }) else { return "unknown" }
        return String(raw.prefix(64))
    }
}
