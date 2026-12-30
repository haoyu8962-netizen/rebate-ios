import Foundation
import XCTest

/// 钱包本地假服务的轮次隔离：上一轮创建的会话在 `reset()` 与新脚本安装之后才发出请求（旧组合的传输晚到），
/// 不能写进新一轮的记录、占用新脚本或请求序号；同一轮的多个会话仍共用脚本与记录。
/// 每一步都等上一个请求结束再继续，不靠等待时长；域名只用 .invalid。
@MainActor
final class WalletStubIsolationTests: XCTestCase {
    private static let key = "GET /v1/me"
    private static let oldHost = "old.wallet-stub.invalid"
    private static let newHost = "new.wallet-stub.invalid"
    private static let otherHost = "other.wallet-stub.invalid"

    private var sessions: [URLSession] = []

    override func setUp() {
        WalletStubProtocol.reset()
    }

    override func tearDown() {
        for session in sessions {
            session.invalidateAndCancel()
        }
        sessions = []
        WalletStubProtocol.reset()
    }

    /// 旧请求赶在新一轮第一个请求之前到达。
    func testLateRequestBeforeFirstReplyLeavesNewRoundUntouched() async throws {
        let old = try await finishedRoundSession()
        let script = WalletScript()
        script.on(Self.key, reply("first"), reply("second"))
        startRound(script)
        let current = makeSession()

        let late = try await fetch(old, host: Self.oldHost)
        assertNotFromNewRound(late)
        XCTAssertEqual(WalletStubProtocol.requests.count, 0, "旧请求写进了新一轮的记录")

        let first = try await fetch(current, host: Self.newHost)
        let second = try await fetch(current, host: Self.newHost)
        XCTAssertEqual(first, "first", "新会话没有收到第一条回答")
        XCTAssertEqual(second, "second", "新会话没有收到第二条回答")
        assertRecorded(hosts: [Self.newHost, Self.newHost])
    }

    /// 旧请求夹在新一轮的两个请求之间到达。
    func testLateRequestBetweenRepliesLeavesNewRoundUntouched() async throws {
        let old = try await finishedRoundSession()
        let script = WalletScript()
        script.on(Self.key, reply("first"), reply("second"), reply("third"))
        startRound(script)
        let current = makeSession()

        let first = try await fetch(current, host: Self.newHost)
        let late = try await fetch(old, host: Self.oldHost)
        let second = try await fetch(current, host: Self.newHost)

        assertNotFromNewRound(late)
        XCTAssertEqual(first, "first", "新会话没有收到第一条回答")
        XCTAssertEqual(second, "second", "旧请求消耗了新会话的第二条回答")
        assertRecorded(hosts: [Self.newHost, Self.newHost])
    }

    /// 同一轮的两个会话按到达次序共用一份脚本、记录与序号。
    func testSessionsOfSameRoundShareScriptAndRecords() async throws {
        let script = WalletScript()
        script.on(Self.key, reply("first"), reply("second"), reply("third"))
        startRound(script)
        let one = makeSession()
        let other = makeSession()

        let first = try await fetch(one, host: Self.newHost)
        let second = try await fetch(other, host: Self.otherHost)
        let third = try await fetch(one, host: Self.newHost)

        XCTAssertEqual([first, second, third], ["first", "second", "third"], "同一轮的会话没有共用脚本")
        assertRecorded(hosts: [Self.newHost, Self.otherHost, Self.newHost])
    }

    /// 上一轮：会话在自己那一轮里正常收到回答；下一次 `startRound` 结束这一轮时，会话仍然活着。
    private func finishedRoundSession() async throws -> URLSession {
        let script = WalletScript()
        script.on(Self.key, reply("old"), reply("old-late"))
        startRound(script)
        let session = makeSession()
        let answer = try await fetch(session, host: Self.oldHost)
        XCTAssertEqual(answer, "old", "前提：旧会话在自己那一轮正常")
        assertRecorded(hosts: [Self.oldHost])
        return session
    }

    /// 开始新的一轮：清空假服务，再安装新脚本。
    private func startRound(_ script: WalletScript) {
        WalletStubProtocol.reset()
        script.install()
    }

    private func reply(_ mark: String) -> WalletStubProtocol.Reply {
        .envelope(code: 0, data: "{\"mark\":\"\(mark)\"}", headers: [:])
    }

    /// 会话由用例持有，`tearDown` 统一作废。
    private func makeSession() -> URLSession {
        let session = URLSession(configuration: WalletStubProtocol.configuration())
        sessions.append(session)
        return session
    }

    /// 发出 GET /v1/me 并等它结束；返回回答里的标记，传输失败或没有标记时为 nil。
    private func fetch(_ session: URLSession, host: String) async throws -> String? {
        let url = try XCTUnwrap(URL(string: "https://\(host)/v1/me"))
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        guard let (data, _) = try? await session.data(for: request) else { return nil }
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (object?["data"] as? [String: Any])?["mark"] as? String
    }

    private func assertNotFromNewRound(_ mark: String?, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(["first", "second", "third"].contains(mark ?? ""), "旧请求拿到了新脚本的回答",
                       file: file, line: line)
    }

    private func assertRecorded(hosts: [String], file: StaticString = #filePath, line: UInt = #line) {
        let requests = WalletStubProtocol.requests
        XCTAssertEqual(requests.map(\.host), hosts, "记录里的请求不对", file: file, line: line)
        XCTAssertEqual(requests.map(\.id), hosts.indices.map { $0 + 1 }, "请求序号不连续", file: file, line: line)
        XCTAssertEqual(WalletStubProtocol.requests("GET", "/v1/me").count, hosts.count, "GET /v1/me 的次数不对",
                       file: file, line: line)
    }
}
