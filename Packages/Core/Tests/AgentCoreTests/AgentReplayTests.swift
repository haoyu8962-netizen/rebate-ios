@testable import AgentCore
import CouliNetwork
import Foundation
import XCTest

// Fixtures 为 contract.lock 所指 rebate-platform 提交的 contracts/fixtures/agent-streams 原件。
@MainActor
final class AgentReplayTests: XCTestCase {
    private let enabled =
        AgentAvailability(
            config: """
            {"agent":{"enabled":true,"whitelist_only":false},
             "features":{"flags":{"agent.entry.visible":true}}}
            """
        )
    private let meta = #"""
    {"session_id":"s","message_id":"m",
    "ai_label":"AI","run_id":"r","model_label":"m","prompt_version":"1"}
    """#
    private let terminal = #"{"finish_reason":"stop","quota_left":10}"#
    private let history = #"{"items":[],"expired":false}"#

    private func ok(_ data: String) -> ApiResult {
        .success(data: Data(data.utf8), traceId: nil, idempotencyKey: nil)
    }

    private func frame(_ id: Int, _ event: String, _ json: String) -> AgentDelivery {
        .frame(AgentFrame(id: id, event: event, data: Data(json.utf8)))
    }

    private func send(
        _ deliveries: [AgentDelivery], session: String = "s", page: String? = nil
    ) async -> (AgentChatController, FakeAgent) {
        let remote = FakeAgent()
        remote.answers = [ok(#"{"session_id":"\#(session)"}"#), ok(page ?? history)]
        remote.turns = [deliveries]
        let controller = AgentChatController(remote: remote, availability: enabled)
        await controller.submit("查找")
        XCTAssertEqual(remote.exchanges.count, 1)
        XCTAssertFalse(controller.busy)
        return (controller, remote)
    }

    func testDuplicatesAndUnknownEventsDoNotRestartOrLoseText() async {
        let card = #"{"seq":3,"card_id":"c1","type":"other","schema_version":1,"data":{},"fallback_text":"old"}"#
        let (chat, remote) = await send([
            frame(1, "meta", meta),
            frame(2, "text.delta", #"{"seq":2,"delta":"a"}"#),
            frame(2, "text.delta", #"{"seq":2,"delta":"discard"}"#),
            frame(3, "card", card),
            frame(4, "future", "{}"),
            frame(
                5,
                "card",
                card.replacingOccurrences(of: ":3,", with: ":5,").replacingOccurrences(of: "old", with: "new")
            ),
            frame(6, "text.delta", #"{"seq":6,"delta":"b"}"#),
            frame(7, "done", terminal),
        ])
        XCTAssertEqual(chat.messages.last?.text, "ab")
        XCTAssertEqual(chat.messages.last?.cards.map(\.fallback), ["old"])
        XCTAssertNil(chat.problem)
        XCTAssertEqual(remote.operations, ["createAgentSession"])
    }

    func testInterruptedGETWithoutTheCurrentAnswerKeepsPartialAndShowsRefresh() async {
        for page in [history, #"""
        {"items":[{"message_id":"old",
        "role":"assistant","text":"other"}],"expired":false}
        """#] {
            let (chat, remote) = await send([
                frame(1, "meta", meta),
                frame(2, "text.delta", #"{"seq":2,"delta":"partial"}"#),
                frame(4, "text.delta", #"{"seq":4,"delta":"lost"}"#),
                frame(5, "done", terminal),
            ], page: page)
            XCTAssertEqual(chat.messages.last?.text, "partial")
            XCTAssertEqual(chat.problem, "agent.disconnected")
            XCTAssertEqual(remote.operations, ["createAgentSession", "listAgentSessionMessages"])
        }
    }

    func testCompletedHistoryReplacesBrokenStreamWithoutAnotherSend() async {
        let (chat, remote) = await send([
            frame(1, "meta", meta), frame(2, "text.delta", #"{"seq":2,"delta":"partial"}"#), .malformed,
        ],
        page: #"""
        {"items":[{"message_id":"m","role":"assistant",
        "text":"complete","finish_reason":"stop"}],"expired":false}
        """#)
        XCTAssertEqual(chat.messages.map(\.text), ["complete"])
        XCTAssertNil(chat.problem)
        XCTAssertEqual(remote.exchanges.count, 1)
    }

    func testFallbackAndSplitAssistantTextRemoveLinksAndPasswordsWithoutChangingUserInput() async {
        let (chat, _) = await send([
            frame(1, "meta", meta),
            frame(2, "text.delta", #"{"seq":2,"delta":"a https:/"}"#),
            frame(3, "text.delta", #"{"seq":3,"delta":"/example.org/a b ￥ABCDEF1234￥ c"}"#),
            frame(
                4,
                "card",
                #"""
                {"seq":4,"card_id":"c1","type":"future","schema_version":4,
                "data":{},"fallback_text":"d www.example.org e /CZ1234 aB345678/ f"}
                """#
            ),
            frame(5, "done", terminal),
        ])
        XCTAssertEqual(chat.messages.last?.text.split(separator: " "), ["a", "b", "c"])
        XCTAssertEqual(chat.messages.last?.cards.first?.fallback.split(separator: " "), ["d", "e", "f"])
        let user = ChatMessage(history: ["role": "user", "message_id": "u", "text": "https://example.org"])
        XCTAssertEqual(user?.text, "https://example.org")
        let reply = ChatMessage(history: ["role": "assistant", "message_id": "m", "text": "https://example.org"])
        XCTAssertEqual(reply?.text, "")
    }

    func testContentLimitsUseScalarsAndCountSuggestions() async {
        let big = String(repeating: "🐾", count: 10_000)
        let text = [frame(1, "meta", meta)] + (2...4).map {
            frame($0, "text.delta", #"{"seq":\#($0),"delta":"\#(big)"}"#)
        }
        let (long, _) = await send(text)
        XCTAssertEqual(long.messages.last?.text.unicodeScalars.count, 20_000)
        XCTAssertEqual(long.problem, "agent.limited")
        let cards = (2...14).map {
            frame(
                $0,
                "card",
                #"""
                {"seq":\#($0),"card_id":"c\#($0)",
                "type":"future","schema_version":1,"data":{},"fallback_text":"x"}
                """#
            )
        }
        let (full, _) = await send([frame(1, "meta", meta)] + cards)
        XCTAssertEqual(full.messages.last?.cards.count, 12)
        XCTAssertEqual(full.problem, "agent.limited")
        let chips = (2...401).map { frame($0, "suggestions", #"{"items":[{"text":"t","send_text":"x"}]}"#) }
        let (many, _) = await send([frame(1, "meta", meta)] + chips + [
            frame(402, "text.delta", #"{"seq":402,"delta":"over"}"#), frame(403, "done", terminal),
        ])
        XCTAssertEqual(many.messages.last?.text, "")
        XCTAssertEqual(many.problem, "agent.limited")
    }
}

extension AgentReplayTests {
    private func read(_ url: URL) throws -> [AgentFrame] {
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        var bytes = Data()
        for line in lines {
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            if object["comment"] != nil {
                bytes.append(Data(": ping\n\n".utf8))
                continue
            }
            let id = try XCTUnwrap(object["id"] as? Int)
            let event = try XCTUnwrap(object["event"] as? String)
            let data = try XCTUnwrap(object["data"] as? [String: Any])
            bytes.append(Data("id: \(id)\nevent: \(event)\ndata: ".utf8))
            bytes.append(try JSONSerialization.data(withJSONObject: data))
            bytes.append(Data("\n\n".utf8))
        }
        var decoder = AgentStreamDecoder()
        var frames: [AgentFrame] = []
        while !bytes.isEmpty {
            frames += try decoder.feed(bytes.prefix(37))
            bytes.removeFirst(min(37, bytes.count))
        }
        return frames
    }

    func testPinnedContractStreams() async throws {
        let urls = try XCTUnwrap(Bundle.module.urls(forResourcesWithExtension: "ndjson", subdirectory: "Fixtures"))
        XCTAssertEqual(urls.count, 15)
        for url in urls {
            let name = url.deletingPathExtension().lastPathComponent
            let frames = try read(url)
            let first = try XCTUnwrap(frames.first)
            let data = try XCTUnwrap(AgentChatController.dictionary(first.data))
            if name == "normal-earnings-history" {
                XCTAssertEqual(ChatCard(data)?.id, "c1")
                continue
            }
            let session = try XCTUnwrap(data["session_id"] as? String)
            let (chat, remote) = await send(frames.map(AgentDelivery.frame), session: session)
            if name.hasPrefix("duplicate-") {
                XCTAssertTrue(chat.messages.isEmpty, name)
                XCTAssertEqual(remote.operations.last, "listAgentSessionMessages", name)
                continue
            }
            XCTAssertEqual(chat.messages.count, 2, name)
            let answer = try XCTUnwrap(chat.messages.last)
            XCTAssertEqual(answer.cards.count, frames.filter { $0.event == "card" }.count, name)
            XCTAssertEqual(answer.stopped, name == "cancelled", name)
            if name == "normal" {
                XCTAssertEqual(answer.cards.flatMap(\.products).map(\.id), ["c2", "c3", "c5"])
                XCTAssertFalse(chat.suggestions.isEmpty)
            }
            if name == "unknown-card" {
                XCTAssertFalse(answer.cards.first?.fallback.isEmpty ?? true)
                XCTAssertTrue(answer.cards.first?.actions.isEmpty == true)
            }
            switch name {
            case "disconnected": XCTAssertEqual(chat.problem, "agent.disconnected")
            case "error", "error-search-fallback": XCTAssertEqual(chat.problem, "error.50302")
            default: XCTAssertNil(chat.problem, name)
            }
        }
    }
}

extension AgentReplayTests {
    func testInvalidProductSuppressesWholeListWhileUnknownKeysAndNewVersionsAreAccepted() throws {
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: "normal",
            withExtension: "ndjson",
            subdirectory: "Fixtures"
        ))
        let frames = try read(url)
        let raw = try XCTUnwrap(frames.first { $0.event == "card" })
        var card = try XCTUnwrap(AgentChatController.dictionary(raw.data))
        var body = try XCTUnwrap(card["data"] as? [String: Any])
        var products = try XCTUnwrap(body["items"] as? [[String: Any]])
        products[1]["new_field"] = true
        card["schema_version"] = 2
        body["items"] = products
        card["data"] = body
        XCTAssertEqual(ChatCard(card)?.products.map(\.id), ["c2", "c3"])
        card["schema_version"] = 1
        for (key, invalid) in [
            ("final_price_fen", nil as Any?), ("price_fen", true), ("coupon_fen", 3.5),
            ("link_id", nil), ("cta", "buy"), ("availability", 12), ("match_tag", "fake"),
            ("benefit_tags", "fake"), ("stale", 1), ("shop_type", false), ("card_id", "c2"),
        ] as [(String, Any?)] {
            var changed = products
            changed[1][key] = invalid
            body["items"] = changed
            card["data"] = body
            let fallback = try XCTUnwrap(ChatCard(card))
            XCTAssertTrue(fallback.products.isEmpty, key)
            XCTAssertTrue(fallback.actions.isEmpty, key)
            XCTAssertFalse(fallback.fallback.isEmpty, key)
        }
    }

    func testMalformedNoticeCannotCreateAnAction() {
        let card: [String: Any] = [
            "card_id": "c1", "schema_version": 1, "type": "notice", "fallback_text": "read only",
            "data": ["text_key": "agent.name", "level": "warn", "actions": [["text": "A", "send_text": "B"]]],
        ]
        XCTAssertNil(ChatCard(card)?.noticeKey)
        XCTAssertTrue(ChatCard(card)?.actions.isEmpty == true)
    }

    func testSearchFallbackDoesNotAutoNavigateOrReuseAcceptedClientID() async {
        let (chat, remote) = await send([frame(1, "meta", meta),
                                         frame(
                                             2,
                                             "error",
                                             #"""
                                             {"code":50302,"msg":"x","fallback":"search_page",
                                             "fallback_q":"牛奶","retryable":true}
                                             """#
                                         )])
        XCTAssertTrue(chat.offerSearch)
        XCTAssertEqual(chat.searchTerm, "牛奶")
        XCTAssertEqual(remote.operations, ["createAgentSession"])
        remote.turns = [[
            frame(1, "meta", meta.replacingOccurrences(of: #""message_id":"m""#, with: #""message_id":"m2""#)),
            frame(2, "done", terminal),
        ]]
        await chat.submit("查找")
        XCTAssertNotEqual(remote.exchanges.first?.1, remote.exchanges.last?.1)
        XCTAssertFalse(chat.offerSearch)
        XCTAssertNil(chat.searchTerm)
    }

    func testQuotaIsAccountScopedAndSurvivesNewConversation() async {
        for (next, button) in [("login", "agent.login"), ("bind_phone", "agent.bind_phone"), ("none", nil)] {
            let remote = FakeAgent()
            let json = #"{"reset_at":"2099-01-01T00:00:00+08:00","next":"\#(next)"}"#
            remote.answers = [ok(#"{"session_id":"s"}"#)]
            remote.turns = [[.end(.failure(code: 30502, msg: "", data: Data(json.utf8), traceId: nil,
                                           effect: ErrorEffect(code: 30502, kind: .consent), idempotencyKey: nil))]]
            let chat = AgentChatController(remote: remote, availability: enabled)
            await chat.submit("a")
            XCTAssertNotNil(chat.quotaReset)
            XCTAssertTrue(chat.offerSearch)
            XCTAssertEqual(chat.quotaAction, button)
            chat.newConversation()
            await chat.submit("b")
            XCTAssertEqual(remote.exchanges.count, 1)
            XCTAssertNotNil(chat.quotaReset)
        }
    }
}

extension AgentReplayTests {
    func testBlockedGuideReportsAtIngestionAndOnceAcrossReconnect() async {
        let card = #"""
        {"seq":2,"card_id":"c","type":"page_guide","schema_version":1,"fallback_text":"说明",
         "data":{"route":"Wallet","text_key":"agent.guide.Wallet","url":"not-an-event-field"}}
        """#
        let page = #"""
        {"items":[{"message_id":"m","role":"assistant","cards":[\#(card)]}],"expired":false}
        """#
        let remote = FakeAgent()
        remote.answers = [ok(#"{"session_id":"s"}"#), ok(page), ok(page)]
        remote.turns = [[
            frame(1, "meta", meta), frame(2, "card", card), frame(3, "done", terminal),
        ]]
        let chat = AgentChatController(remote: remote, availability: enabled)
        var routes: [String] = []
        chat.onBlockedGuide = { routes.append($0) }
        await chat.submit("查询")
        XCTAssertEqual(routes, ["Wallet"])
        XCTAssertNil(chat.messages.last?.cards.first?.info)
        await chat.refresh()
        await chat.refresh()
        XCTAssertEqual(chat.messages.last?.cards.first?.fallback, "说明")
        XCTAssertEqual(routes, ["Wallet"])
        XCTAssertEqual(remote.operations.filter { $0 == "listAgentSessionMessages" }.count, 2)
    }

    func testOnlyKnownProhibitedGuidesInValidHistoryAreReported() async {
        let page = #"""
        {"items":[{"message_id":"m1","role":"assistant","cards":[
         {"card_id":"c1","type":"page_guide","schema_version":1,"fallback_text":"a",
          "data":{"route":"Withdraw","text_key":"agent.guide.Withdraw"}},
         {"card_id":"c2","type":"page_guide","schema_version":1,"fallback_text":"b",
          "data":{"route":"not-a-route","text_key":"agent.guide.Withdraw"}},
         {"card_id":"c3","type":"page_guide","schema_version":1,"fallback_text":"c",
          "data":{"route":"Wallet","text_key":"agent.guide.Wallet"}},
         {"card_id":"c4","type":"page_guide","schema_version":1,"fallback_text":"d",
          "data":{"route":"OrderList","text_key":"wrong"}},
         {"card_id":"c5","type":"other","schema_version":1,"fallback_text":"e",
          "data":{"route":"Settings","text_key":"agent.guide.Settings"}}]}],"expired":false}
        """#
        let remote = FakeAgent()
        remote.answers = [ok(#"{"session":{"session_id":"s"}}"#), ok(page)]
        let chat = AgentChatController(remote: remote, availability: enabled)
        var routes: [String] = []
        chat.onBlockedGuide = { routes.append($0) }
        await chat.open()
        XCTAssertEqual(routes, ["Withdraw"])
        XCTAssertEqual(
            chat.messages.last?.cards.compactMap(\.info),
            [.guide(route: "Wallet", textKey: "agent.guide.Wallet")]
        )
        chat.newConversation()
        remote.answers = [ok(#"{"session_id":"s"}"#), ok(page)]
        remote.turns = [[frame(1, "meta", meta), frame(2, "done", terminal)]]
        await chat.submit("查询")
        await chat.refresh()
        XCTAssertEqual(routes, ["Withdraw", "Withdraw"])
    }
}
