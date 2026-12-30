import Foundation
import Generated
import XCTest

/// 04 §6.5，Limit 缺省 20 条，BR-AI-15 单会话最多 30 轮。各页内部从早到晚。
enum ReflowHistory {
    static let session = "019a0000-0000-7000-8000-000000000100"
    static let current = "/v1/agent/sessions/current"
    static let messages = "/v1/agent/sessions/\(session)/messages"

    static func id(_ index: Int) -> String {
        String(format: "019a0000-0000-7000-8000-%012d", index)
    }

    static func question(_ round: Int) -> String {
        let title = "历史提问第\(round)轮"
        switch round {
        case 5, 22: return title + "，怎样管理淘宝授权？"
        case 11, 27: return title + "，上次查询的收益是多少？"
        case 16: return title + "，之前查过的收益和提现记录要到哪里查看，请一起说说两个入口的区别。"
        default: return title + String(repeating: "，还想看看不同的颜色", count: round < 11 ? round % 4 : 0)
        }
    }

    static func answer(_ round: Int) -> String {
        switch round {
        case 5, 22: return "可以在授权管理页查看。"
        case 11, 16, 27: return "可以在钱包页核对最新情况。"
        default:
            let length = round <= 10 ? 1 : round <= 20 ? round % 4 : 6 + round % 5
            return "历史回答第\(round)轮。" + String(repeating: "可以先比较容量和重量，再看清洗是否方便。", count: length)
        }
    }

    /// 沿用 AgentCardTests 中的 AuthManage 引导卡、只有 as_of 与 actions 的历史收益卡。
    private static func cards(_ round: Int) -> String {
        let rounds = [5, 11, 16, 22, 27]
        guard let index = rounds.firstIndex(of: round) else { return "[]" }
        let guide = round == 5 || round == 22
        let key = guide ? "agent.guide.AuthManage" : "agent.earnings.fallback"
        let fallback = DefaultTexts.text(key) ?? ""
        let data = guide ? #"{"route":"AuthManage","text_key":"agent.guide.AuthManage"}"# : """
        {"as_of":"2026-10-06T10:00:\(String(format: "%02d", round * 2 - 1))+08:00",
         "actions":[{"route":"Wallet","text_key":"agent.earnings.open_wallet"},
                    {"route":"WithdrawRecords","text_key":"agent.earnings.open_records"}]}
        """
        return """
        [{"card_id":"c\(index + 1)","type":"\(guide ? "page_guide" : "earnings_summary")","schema_version":1,
          "fallback_text":"\(fallback)","data":\(data)}]
        """
    }

    private static func page(_ rounds: ClosedRange<Int>, before: String?) -> String {
        let rows = rounds.flatMap { round in
            [round * 2 - 1, round * 2].map { index in
                let user = index % 2 == 1
                let second = String(format: "%02d", index - 1)
                return """
                {"message_id":"\(id(index))","role":"\(user ? "user" : "assistant")",
                 "created_at":"2026-10-06T10:00:\(second)+08:00","cards":\(user ? "[]" : cards(round)),
                 "text":"\(user ? question(round) : answer(round))","finish_reason":\(user ? "null" : "\"stop\"")}
                """
            }
        }
        let cursor = before.map { "\"\($0)\"" } ?? "null"
        return #"{"items":[\#(rows.joined(separator: ","))],"expired":false,"next_cursor":\#(cursor)}"#
    }

    static func install() {
        let sessionData = """
        {"session":{"session_id":"\(session)","started_at":"2026-10-06T10:00:00+08:00",
         "last_active_at":"2026-10-06T10:00:58+08:00"}}
        """
        let replies = [
            current: sessionData,
            messages: page(21...30, before: "middle"),
            messages + "?cursor=middle": page(11...20, before: "early"),
            messages + "?cursor=early": page(1...10, before: nil),
        ]
        WalletStubProtocol.install { request in
            let path = request.path + (request.query.isEmpty ? "" : "?" + request.query)
            guard request.method == "GET", let data = replies[path] else {
                return .http(status: 400, body: "{}", headers: [:])
            }
            return .envelope(code: 0, data: data, headers: [:])
        }
    }

    static func checkRequests() {
        let calls = WalletStubProtocol.requests
        XCTAssertEqual(calls.map(\.method), ["GET", "GET", "GET", "GET"])
        XCTAssertEqual(calls.map(\.path), [current, messages, messages, messages])
        XCTAssertEqual(calls.map(\.query), ["", "", "cursor=middle", "cursor=early"])
    }
}
