import ClientCore
import Foundation
import Generated
import XCTest

/// 联网上报（契约 POST /v1/events）：受理才删，按账号分批，同一时刻只报一批，作废之后的结果不写回。
final class TrackerUploaderTests: XCTestCase {
    private struct Sent {
        let events: [String]
        let ticket: TrackerUploadTicket
        let done: (Bool) -> Void
    }

    private final class Server {
        var sent: [Sent] = []

        func upload(_ events: [String], _ ticket: TrackerUploadTicket, _ done: @escaping (Bool) -> Void) {
            sent.append(Sent(events: events, ticket: ticket, done: done))
        }
    }

    private var account: String?

    private func makeQueue(_ file: MemoryFile, _ upload: @escaping TrackerQueue.Uploader) -> TrackerQueue {
        TrackerQueue(
            readFile: file.read, writeFile: file.write, sink: { _ in false }, privacy: TrackerQueue.consented,
            userId: { self.account }, currentDeviceId: { "device-t" }, platform: "ios", appVersion: "1.2.0",
            channel: "appstore", sessionId: "session-t", clock: { 1_790_661_600_000 }, canUpload: { true },
            uploader: upload, clientTicket: { 7 }
        )
    }

    private func track(_ queue: TrackerQueue, _ count: Int) {
        for _ in 0..<count {
            XCTAssertTrue(queue.track(event: ClientEvents.appLaunch(page: "Home")))
        }
    }

    private func field(_ name: String, _ packets: [String]) throws -> [String?] {
        try packets.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])[name] as? String
        }
    }

    func testEventsLeaveTheQueueOnlyAfterTheServerAccepts() throws {
        let (file, server) = (MemoryFile(), Server())
        let queue = makeQueue(file, server.upload)
        track(queue, 2)
        queue.flush()
        XCTAssertEqual(server.sent.count, 1)
        XCTAssertEqual(queue.queueSize, 2, "结果没回来之前留在队列里")
        XCTAssertNotNil(file.value)

        server.sent[0].done(false)
        XCTAssertEqual(queue.queueSize, 2, "失败原样留着")
        XCTAssertEqual(server.sent.count, 1, "失败不立刻重发，等下一次触发")

        queue.flush()
        XCTAssertEqual(
            try field("event_id", server.sent[1].events), try field("event_id", server.sent[0].events),
            "重发沿用原 event_id"
        )
        server.sent[1].done(true)
        XCTAssertEqual(queue.queueSize, 0)
        XCTAssertNil(file.value)
        XCTAssertEqual(queue.outstandingTickets, 0)
    }

    func testOneBatchAtATimeAndAcceptedBatchesContinue() {
        let server = Server()
        let queue = makeQueue(MemoryFile(), server.upload)
        track(queue, 25)
        queue.flush()
        XCTAssertEqual(server.sent.count, 1, "上一批没有结果之前不报下一批")
        XCTAssertEqual(server.sent[0].events.count, TrackerQueue.batchSize)

        server.sent[0].done(true)
        XCTAssertEqual(server.sent.count, 2, "受理后接着报")
        server.sent[0].done(true)
        XCTAssertEqual(queue.queueSize, 15, "重复回报不多删")
        server.sent[1].done(true)
        server.sent[2].done(true)
        XCTAssertEqual(server.sent.map(\.events.count), [10, 10, 5])
        XCTAssertEqual(queue.queueSize, 0)
    }

    func testEventsTrackedDuringUploadSurvive() {
        let server = Server()
        let queue = makeQueue(MemoryFile(), server.upload)
        track(queue, 1)
        queue.flush()
        track(queue, 1)
        server.sent[0].done(true)
        XCTAssertEqual(server.sent.count, 2, "上报期间新记的事件不随上一批删掉，接着报")
        XCTAssertEqual(queue.queueSize, 1)
    }

    /// 服务端只按令牌认人：一批只放同一个账号，别的账号的事件等它再登录。
    func testBatchesNeverMixAccounts() throws {
        let server = Server()
        let queue = makeQueue(MemoryFile()) { events, ticket, done in
            server.upload(events, ticket, done)
            done(true)
        }
        track(queue, 2)
        account = "user-a"
        track(queue, 3)
        account = "user-b"
        track(queue, 1)
        queue.flush()

        XCTAssertEqual(server.sent.map(\.ticket.account), [nil, "user-b"])
        XCTAssertEqual(try field("user_id", server.sent[0].events), [nil, nil])
        XCTAssertEqual(try field("user_id", server.sent[1].events), ["user-b"])
        XCTAssertEqual(queue.queueSize, 3, "user-a 的留着，也不挡后面的")

        account = "user-a"
        queue.flush()
        XCTAssertEqual(server.sent.last?.ticket.account, "user-a")
        XCTAssertEqual(queue.queueSize, 0)
    }

    /// 队列满了：先腾掉别的账号最旧的，当前账号和游客照常记；没有可腾的才拒收。
    func testAnotherAccountsBacklogNeverBlocksNewEvents() throws {
        let file = MemoryFile()
        let queue = makeQueue(file) { _, _, done in done(false) }
        track(queue, 1)
        account = "user-a"
        track(queue, TrackerQueue.capacity - 1)
        XCTAssertFalse(queue.track(event: ClientEvents.appLaunch(page: "Home")), "全是自己和游客的：照旧拒收")

        account = "user-b"
        track(queue, 2)
        account = nil
        track(queue, 1)
        XCTAssertEqual(queue.queueSize, TrackerQueue.capacity)

        let saved = try XCTUnwrap(file.value)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(saved.utf8)) as? [String: Any])
        let users = try field("user_id", XCTUnwrap(root["events"] as? [String]))
        XCTAssertEqual(users.count, TrackerQueue.capacity)
        XCTAssertEqual(users.first, .some(nil), "游客的不腾")
        XCTAssertEqual(users.filter { $0 == "user-a" }.count, TrackerQueue.capacity - 4)
        XCTAssertEqual(Array(users.suffix(3)), ["user-b", "user-b", nil])
    }

    func testWithdrawalCancelsTheUploadAndIgnoresItsLateResult() {
        let server = Server()
        let queue = makeQueue(MemoryFile(), server.upload)
        track(queue, 1)
        queue.flush()
        let cancelled = Counter()
        server.sent[0].ticket.onCancel { _ = cancelled.next() }

        queue.onPrivacyChanged(state: "basic_mode")
        XCTAssertFalse(server.sent[0].ticket.isValid)
        XCTAssertEqual(cancelled.next(), 2, "在途请求被取消一次")
        XCTAssertEqual(queue.queueSize, 0)

        queue.onPrivacyChanged(state: TrackerQueue.consented)
        track(queue, 1)
        server.sent[0].done(true)
        XCTAssertEqual(queue.queueSize, 1, "撤回前那一批的迟到结果不影响新队列")
        queue.flush()
        XCTAssertEqual(server.sent.count, 2, "作废的批次不再占着上报")
    }
}
