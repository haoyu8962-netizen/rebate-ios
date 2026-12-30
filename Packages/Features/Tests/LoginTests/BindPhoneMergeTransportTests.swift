import CouliNetwork
import Foundation
@testable import Login
import Session
import XCTest

/// 并号请求没有到达服务端，或服务端以 10002 拒绝后刷新暂时失败：并号确定没有发生，原会话要保留。
/// 请求发出后丢失响应仍按 BR-ID-06 细则「并号响应丢失」结束会话。真实 ApiClient，只换 URLSession 的应答。
@MainActor
final class BindPhoneMergeTransportTests: XCTestCase {
    override func tearDown() {
        MergeErrorProtocol.error.value = nil
        super.tearDown()
    }

    // MARK: - 确定没有并号

    func testOfflineMergeKeepsSession() async throws {
        for code in [URLError.Code.notConnectedToInternet, .dataNotAllowed] {
            let rig = try await offer()
            MergeErrorProtocol.error.value = code
            await confirm(rig)
            try checkKept(rig, access: "at-0", "离线 \(code.rawValue)")
            XCTAssertTrue(merges.isEmpty)
            rig.page.invalidate()
        }
    }

    func testRefreshDisconnectKeepsSession() async throws {
        try await checkTransientRefresh(.disconnect)
    }

    func testRefreshGatewayErrorKeepsSession() async throws {
        try await checkTransientRefresh(.json(status: 502, headers: [:], body: "<html></html>"))
    }

    /// 10002 已说明第一次没有并号，刷新后的重放又没有发出。
    func testOfflineReplayAfterRefreshKeepsRefreshedSession() async throws {
        let rig = try await offer(merge: [failReply(10002)], refresh: okReply(refreshData(scope: "full")),
                                  replayError: .notConnectedToInternet)
        defer { rig.page.invalidate() }
        await confirm(rig)
        XCTAssertEqual(merges.count, 1)
        try checkKept(rig, access: "at-2", "重放未发出")
    }

    // MARK: - 结果未知

    func testLostResponseStillEndsSession() async throws {
        for code in [URLError.Code.networkConnectionLost, .timedOut] {
            let rig = try await offer()
            MergeErrorProtocol.error.value = code
            await confirm(rig)
            try checkEnded(rig, "响应丢失 \(code.rawValue)")
            rig.page.invalidate()
        }
    }

    func testLostReplayAfterRefreshStillEndsSession() async throws {
        let rig = try await offer(merge: [failReply(10002), .disconnect], refresh: okReply(refreshData(scope: "full")))
        defer { rig.page.invalidate() }
        await confirm(rig)
        XCTAssertEqual(merges.count, 2)
        try checkEnded(rig, "重放已发出")
    }

    private func checkTransientRefresh(_ reply: LoginStubProtocol.Reply) async throws {
        let rig = try await offer(merge: [failReply(10002)], refresh: reply)
        defer { rig.page.invalidate() }
        await confirm(rig)
        XCTAssertGreaterThanOrEqual(LoginStubProtocol.requests(path: Paths.refresh).count, 1)
        XCTAssertEqual(merges.count, 1, "刷新没有成功，不能重放并号")
        try checkKept(rig, access: "at-0", "刷新暂时失败")
    }
}

private extension BindPhoneMergeTransportTests {
    static let mergePath = "/v1/auth/merge"

    @MainActor
    final class Rig {
        let tokens = MemorySessionTokens()
        let client: ApiClient
        let service: BindPhoneService
        let log = BindHooksLog()
        let page: BindPhoneController
        var merged = 0
        var lost = 0

        init() throws {
            let configuration = LoginStubProtocol.configuration()
            configuration.protocolClasses = [MergeErrorProtocol.self, LoginStubProtocol.self]
            try tokens.save(access: "at-0", refresh: "rt-0", scope: SessionScope.full, account: "u1")
            client = ApiClient(
                identity: ClientIdentity(platform: "ios", appVersion: "9.9.9", build: "1", channel: "appstore"),
                context: {
                    NetworkContext(
                        privacy: PrivacyRaw.full, environmentSettled: true, credentialsReadable: true,
                        update: UpdateRaw.supported, apiBaseURL: URL(string: "https://api.test.invalid")
                    )
                },
                device: StubDevice(), tokens: tokens,
                pendingKeys: PendingKeyStore(backend: MemoryPendingKeyBackend(), clock: { 0 }),
                configuration: configuration
            )
            let store = PhoneBindingStore()
            store.record(false, generation: client.sessionGeneration)
            service = BindPhoneService(client: client, sync: PhoneBindingSync(client: client, store: store))
            page = BindPhoneController(owner: service.identity(), entryId: UUID(), service: service,
                                       texts: BindKeyTexts(), hooks: log.hooks())
            service.onMerged = { [weak self] _, _, _ in self?.merged += 1 }
            service.onMergeSessionLost = { [weak self] _, _ in self?.lost += 1 }
        }
    }

    var merges: [LoginStubProtocol.Recorded] {
        LoginStubProtocol.requests(path: Self.mergePath)
    }

    /// 真实发码、输满六位，停在并号确认。`replayError` 从刷新时起生效。
    func offer(merge: [LoginStubProtocol.Reply] = [], refresh: LoginStubProtocol.Reply = .disconnect,
               replayError: URLError.Code? = nil) async throws -> Rig {
        MergeErrorProtocol.error.value = nil
        let queue = MutableBox(merge)
        LoginStubProtocol.install { request in
            switch request.path {
            case Paths.sms:
                return okReply(#"{"resend_after_sec":60,"expires_in_sec":300}"#)
            case Paths.bindPhone:
                return failReply(30411, data: #"{"reason":"mergeable","merge_ticket":"ticket-demo"}"#)
            case Self.mergePath:
                return queue.value.isEmpty ? failReply(50001) : queue.value.removeFirst()
            case Paths.refresh:
                MergeErrorProtocol.error.value = replayError
                return refresh
            case Paths.me:
                return okReply(meData(phoneBound: false))
            default:
                return okReply()
            }
        }
        let rig = try Rig()
        let page = rig.page
        page.appeared()
        page.setPhone("13800138000")
        page.sendCode()
        await waitUntil { page.showingCode && !page.sending }
        page.editEnteredCode("123456", form: page.formGenValue)
        await waitUntil { page.dialog != nil && !page.submitting }
        return rig
    }

    func confirm(_ rig: Rig) async {
        guard let id = rig.page.dialog?.id else { return XCTFail("没有并号确认") }
        rig.page.confirmMerge(dialogId: id)
        XCTAssertTrue(rig.page.submitting, "前提：并号已发起")
        await waitUntil { !rig.page.submitting }
    }

    func checkKept(_ rig: Rig, access: String, _ reason: String, file: StaticString = #filePath,
                   line: UInt = #line) throws {
        let session = try rig.tokens.readSession()
        XCTAssertEqual(session?.account, "u1", reason, file: file, line: line)
        XCTAssertEqual(session?.access, access, reason, file: file, line: line)
        XCTAssertEqual(rig.client.isolatedSessionScope, SessionScope.full, reason, file: file, line: line)
        XCTAssertTrue(rig.service.isCurrent(rig.page.owner), reason, file: file, line: line)
        XCTAssertEqual(rig.lost, 0, "\(reason)：不能要求重新登录", file: file, line: line)
        XCTAssertEqual(rig.merged, 0, reason, file: file, line: line)
        XCTAssertNotNil(rig.page.notice, "\(reason)：须有反馈", file: file, line: line)
    }

    func checkEnded(_ rig: Rig, _ reason: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertNil(try rig.tokens.readSession(), reason, file: file, line: line)
        XCTAssertNil(rig.client.isolatedSessionScope, reason, file: file, line: line)
        XCTAssertEqual(rig.lost, 1, reason, file: file, line: line)
        XCTAssertEqual(rig.merged, 0, reason, file: file, line: line)
    }
}

/// 只拦并号请求并以指定的系统错误结束。共用假服务只能模拟「已发出后断连」，表达不了离线。
private final class MergeErrorProtocol: URLProtocol {
    static let error = MutableBox<URLError.Code?>(nil)

    override static func canInit(with request: URLRequest) -> Bool {
        error.value != nil && request.url?.path == "/v1/auth/merge"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(Self.error.value ?? .unknown))
    }

    override func stopLoading() {}
}
