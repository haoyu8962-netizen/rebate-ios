@testable import AgentCore
import CouliNetwork
import Foundation
import XCTest

/// 沿用 AgentCore 的 AgentServing 边界。页面、历史合并、帧序号检查和回合生命周期均走实际代码。
@MainActor
final class ChatProgressStream: AgentServing {
    enum Phase: String {
        case end, failed

        var label: String {
            self == .end ? "已查询京东商品" : "京东商品查询暂不可用"
        }
    }

    static let first = "正在查询京东商品"
    static let second = "正在按关键词查询商品"
    static let marker = "再看看"
    static let anchor = "先看看保温杯"
    static let oldLabels = [first, Phase.end.label, Phase.failed.label]
    private let history: Bool
    private var pending: AsyncStream<AgentDelivery>.Continuation?
    private(set) var sessions: [String] = []
    private(set) var olderPages = 0

    init(history: Bool) {
        self.history = history
    }

    func request(_ call: ApiCall) async -> ApiResult {
        switch call.operationId {
        case "getCurrentAgentSession":
            let restore = history && sessions.isEmpty
            return success(restore ? #"{"session":{"session_id":"existing"}}"# : #"{"session":null}"#)
        case "listAgentSessionMessages" where history && call.query == nil:
            return success("""
            {"expired":false,"next_cursor":"before","items":[
            {"message_id":"q2","role":"user","text":"\(Self.anchor)"},
            {"message_id":"a2","role":"assistant","text":"可以比较容量。"}]}
            """)
        case "listAgentSessionMessages" where history && call.query == "cursor=before":
            olderPages += 1
            return success("""
            {"expired":false,"items":[
            {"message_id":"q1","role":"user","text":"看看杯子"},
            {"message_id":"a1","role":"assistant","text":"你喜欢哪种杯子？"}]}
            """)
        case "createAgentSession":
            return success(#"{"session_id":"fresh"}"#)
        default:
            XCTFail("不应产生额外请求 \(call.operationId)")
            return .localReject(reason: "unexpected")
        }
    }

    private func success(_ json: String) -> ApiResult {
        .success(data: Data(json.utf8), traceId: nil, idempotencyKey: nil)
    }

    func replies(session: String, body _: String) -> AsyncStream<AgentDelivery> {
        XCTAssertNil(pending)
        sessions.append(session)
        let pair = AsyncStream.makeStream(of: AgentDelivery.self)
        pending = pair.continuation
        let turn = sessions.count
        pair.continuation.yield(frame(1, "meta", """
        {"session_id":"\(session)","run_id":"run-\(turn)","message_id":"answer-\(turn)",
        "prompt_version":"demo-prompt-v1","model_label":"演示模型","ai_label":"内容由 AI 生成，仅供参考"}
        """))
        let label = turn == 1 ? Self.first : Self.second
        pair.continuation.yield(frame(2, "tool.status", """
        {"seq":2,"tool":"search_products","phase":"start","display_text":"\(label)"}
        """))
        return pair.stream
    }

    /// suggestions 在生成中不展示。观察它被接收，可确认第 3 帧已处理，无需猜测主队列延迟。
    func resolve(_ phase: Phase) throws {
        let target = try XCTUnwrap(pending)
        target.yield(frame(3, "tool.status", """
        {"seq":3,"tool":"search_products","phase":"\(phase.rawValue)","display_text":"\(phase.label)"}
        """))
        target.yield(frame(4, "suggestions", """
        {"items":[{"text":"\(Self.marker)","send_text":"\(Self.marker)"}]}
        """))
    }

    func finish() throws {
        let target = try XCTUnwrap(pending)
        target.yield(frame(5, "text.delta", #"{"seq":5,"delta":"已完成本次比较。"}"#))
        target.yield(frame(6, "done", #"{"finish_reason":"stop","quota_left":3}"#))
        target.finish()
    }

    /// 先排入合法后续帧，同一个 MainActor 回合立即作废。避免测试只向已关闭的流投递。
    func queueBeforeInvalidation() throws {
        let target = try XCTUnwrap(pending)
        target.yield(frame(5, "text.delta", #"{"seq":5,"delta":"旧会话的迟到回复"}"#))
        target.yield(frame(6, "done", #"{"finish_reason":"stop","quota_left":3}"#))
    }

    func cancelReply() {
        pending?.finish()
        pending = nil
    }

    private func frame(_ id: Int, _ event: String, _ body: String) -> AgentDelivery {
        .frame(AgentFrame(id: id, event: event, data: Data(body.utf8)))
    }
}

extension ChatProgressStream {
    func deliverNormal(_ ids: ClosedRange<Int>) throws {
        let target = try XCTUnwrap(pending)
        for delivery in try ChatProgressNormal.deliveries(ids) {
            target.yield(delivery)
        }
    }
}
