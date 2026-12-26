import CryptoKit
import Foundation

/// 03 §5.3 调用去重。作用域为当前文档和登录会话。只在内存保留响应、方法名和参数摘要，换文档即清。
@MainActor
struct BridgeCompletedCalls {
    private static let sensitive = Set(["net.signedRequest", "trade.authorize", "trade.convertAndOpen"])
    private struct Entry {
        let method: String
        let origin: String
        let digest: Data
        let outcome: BridgeOutcome
    }

    /// 调用通过全部守卫后才允许复用。拒绝、冲突或复用已有响应不会覆盖原记录。
    @MainActor
    final class Ticket {
        let previous: BridgeOutcome?
        private let record: (BridgeOutcome) -> Void
        private var dispatched = false

        init(previous: BridgeOutcome?, record: @escaping (BridgeOutcome) -> Void = { _ in }) {
            self.previous = previous
            self.record = record
        }

        func begin() {
            dispatched = true
        }

        func finish(_ outcome: BridgeOutcome) {
            if dispatched {
                record(outcome)
            }
        }
    }

    /// 页面失效时整个字典连同归属一起丢弃。旧调用持有的回写不能污染新文档。
    private final class Session {
        var entries: [String: Entry] = [:]
    }

    private var session = Session()
    private var owner: String?

    mutating func ticket(
        id: String, method: String, params: [String: Any], origin: String, account: String?
    ) -> Ticket? {
        if owner != account {
            owner = account
            session = Session()
        }
        let existing = session.entries[id]
        guard existing != nil || Self.sensitive.contains(method) else { return nil }
        guard let bytes = try? JSONSerialization.data(withJSONObject: params, options: [
            .sortedKeys, .withoutEscapingSlashes,
        ]) else { return Ticket(previous: .fail(BridgeCode.invalidParams)) }
        let source = BridgeProtocol.normalizeOrigin(origin) ?? origin
        let digest = Data(SHA256.hash(data: bytes))
        if let existing {
            guard existing.method == method, existing.origin == source, existing.digest == digest else {
                return Ticket(previous: BridgeOutcome(
                    code: BridgeCode.invalidParams, data: ["reason": "request_id_conflict"]
                ))
            }
            return Ticket(previous: existing.outcome)
        }
        return Ticket(previous: nil) { [weak session] result in
            session?.entries[id] = Entry(method: method, origin: source, digest: digest, outcome: result)
        }
    }
}
