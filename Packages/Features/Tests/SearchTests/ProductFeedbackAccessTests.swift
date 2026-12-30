import CouliNetwork
import Foundation
import ProductSearch
import Session
import XCTest

/// 商品反馈的开关、归属与离开页面（BR-ID-02、BR-ID-11）。前半用假接口，后半走真实 ApiClient + 本机假服务。
@MainActor
final class ProductFeedbackAccessTests: XCTestCase {
    private let api = FeedbackApi()
    private var allowed = true

    override func tearDown() async throws {
        api.sent.forEach { assertFeedbackContract($0.call) }
        api.drain()
    }

    private func subject(
        _ source: SearchApi? = nil,
        expected: RequestOwnership = RequestOwnership(account: nil, generation: 3, epoch: 5)
    ) -> ProductFeedbackController {
        ProductFeedbackController(
            api: source ?? api, platform: "taobao", productKey: FeedbackFixtures.productKey, expected: expected,
            canSubmit: { [weak self] in self?.allowed == true }
        )
    }

    private func fill(_ model: ProductFeedbackController) {
        model.open(FeedbackFixtures.product())
        model.select(.price)
        model.setNote("旧说明")
    }

    private func assertDiscarded(_ model: ProductFeedbackController, line: UInt = #line) {
        XCTAssertEqual(model.state, .idle, line: line)
        XCTAssertNil(model.reason, line: line)
        XCTAssertEqual(model.note, "", line: line)
        XCTAssertEqual(model.noteCount, 0, line: line)
        XCTAssertFalse(model.canSubmit, line: line)
    }

    // MARK: - 能否提交

    func testDisabledShowsNoEntryAndSendsNothing() async {
        allowed = false
        let model = subject()
        XCTAssertFalse(model.canOpen(FeedbackFixtures.product()))
        XCTAssertFalse(model.checkAccess())
        fill(model)
        model.submit()
        await settle()
        XCTAssertEqual(model.state, .idle)
        XCTAssertFalse(model.canSubmit)
        XCTAssertTrue(api.sent.isEmpty)
    }

    func testRevokedWhileEditingSendsNothingAndDropsTheDraft() async {
        let model = subject()
        fill(model)
        XCTAssertTrue(model.checkAccess())
        XCTAssertTrue(model.canSubmit)
        allowed = false
        XCTAssertFalse(model.canSubmit, "每次读取当前条件")
        model.submit()
        await settle()
        XCTAssertTrue(api.sent.isEmpty)
        XCTAssertFalse(model.checkAccess())
        assertDiscarded(model)
        allowed = true
        model.open(FeedbackFixtures.product())
        XCTAssertEqual(model.state, .editing, "条件恢复后可以重新填写")
        XCTAssertNil(model.reason)
        XCTAssertEqual(model.note, "")
    }

    func testRevokedInFlightNeverShowsTheResult() async {
        for (index, result) in [FeedbackFixtures.success, FeedbackFixtures.failure(50001)].enumerated() {
            allowed = true
            let model = subject()
            fill(model)
            model.submit()
            await eventually { self.api.sent.count == index + 1 }
            allowed = false
            api.answer(index, with: result)
            await eventually { model.state == .idle }
            assertDiscarded(model)
        }
    }

    // MARK: - 归属

    func testPinnedOwnershipIsPassedUnchangedOnEveryAttempt() async {
        let owners = [
            RequestOwnership(account: nil, generation: 1, epoch: 2),
            RequestOwnership(account: "user-7788", generation: 8, epoch: 9),
        ]
        for (index, owner) in owners.enumerated() {
            let model = subject(expected: owner)
            fill(model)
            model.submit()
            await eventually { self.api.sent.count == index * 2 + 1 }
            api.answer(index * 2, with: FeedbackFixtures.transport("timeout"))
            await eventually { model.state != .submitting }
            model.submit()
            await eventually { self.api.sent.count == index * 2 + 2 }
        }
        XCTAssertEqual(api.sent.map(\.expected), [owners[0], owners[0], owners[1], owners[1]])
        for item in api.sent {
            XCTAssertFalse(item.call.requiresSession, "游客也能提交")
            XCTAssertFalse(item.call.sendsWhenIdentityUnknown, "身份读不出时不当游客发出")
            XCTAssertFalse((item.call.body ?? "").contains("user-7788"), "账号不进请求体")
        }
    }

    func testIdentityRejectionIsNotSuccessAndIsNotResent() async {
        let reasons = [LocalRejectReason.sessionChanged, LocalRejectReason.accountMismatch]
        for (index, reason) in reasons.enumerated() {
            allowed = true
            let model = subject()
            fill(model)
            model.submit()
            await eventually { self.api.sent.count == index + 1 }
            // 生产接入里身份换代会同时让 canSubmit 变为 false
            allowed = false
            api.answer(index, with: .localReject(reason: reason))
            await eventually { model.state == .idle }
            assertDiscarded(model)
            await settle()
            XCTAssertEqual(api.sent.count, index + 1)
        }
    }

    // MARK: - 关闭与离开

    func testCloseDiscardsTheDraft() {
        let model = subject()
        fill(model)
        model.close()
        assertDiscarded(model)
        model.open(FeedbackFixtures.product())
        XCTAssertNil(model.reason)
        XCTAssertEqual(model.note, "")
        XCTAssertTrue(api.sent.isEmpty)
    }

    func testLateReplyAfterCloseDoesNotTouchTheNextForm() async {
        let model = subject()
        fill(model)
        model.submit()
        await eventually { self.api.sent.count == 1 }
        model.close()
        assertDiscarded(model)
        model.open(FeedbackFixtures.product())
        model.select(.info)
        model.submit()
        await eventually { self.api.sent.count == 2 }
        api.answer(0, with: FeedbackFixtures.success)
        await settle()
        XCTAssertEqual(model.state, .submitting, "旧响应不结算新的提交")
        api.answer(1, with: FeedbackFixtures.failure(50001))
        await eventually { model.state != .submitting }
        guard case .failed = model.state else { return XCTFail("只看自己的响应") }
        XCTAssertEqual(model.reason, .info)
    }

    func testLeaveInvalidatesTheRequestAndIsFinal() async {
        for (index, result) in [FeedbackFixtures.success, FeedbackFixtures.failure(42901)].enumerated() {
            let model = subject()
            fill(model)
            model.submit()
            await eventually { self.api.sent.count == index + 1 }
            XCTAssertTrue(api.sent[index].isValid())
            model.leave()
            XCTAssertFalse(api.sent[index].isValid(), "网络层据此不再写出或重试")
            assertDiscarded(model)
            api.answer(index, with: result)
            await settle()
            assertDiscarded(model)
            XCTAssertFalse(model.retryBlocked)
            XCTAssertFalse(model.canOpen(FeedbackFixtures.product()))
            fill(model)
            model.submit()
            await settle()
            XCTAssertEqual(model.state, .idle)
            XCTAssertEqual(api.sent.count, index + 1)
        }
    }

    func testLeaveInTheSameTurnAsSubmitSendsNothingValid() async {
        let model = subject()
        fill(model)
        model.submit()
        model.leave()
        await settle()
        XCTAssertTrue(api.sent.allSatisfy { !$0.isValid() })
        assertDiscarded(model)
    }

    // MARK: - 真实 ApiClient

    private func client(tokens: MemorySessionTokens, privacy: String = PrivacyRaw.full) -> ApiClient {
        FeedbackStubProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FeedbackStubProtocol.self]
        return ApiClient(
            identity: ClientIdentity(platform: "ios", appVersion: "9.9.9", build: "1", channel: "appstore"),
            context: {
                NetworkContext(
                    privacy: privacy, environmentSettled: true, credentialsReadable: true,
                    update: UpdateRaw.supported, apiBaseURL: URL(string: "https://api.test.invalid")
                )
            },
            device: SearchStubDevice(), tokens: tokens,
            pendingKeys: PendingKeyStore(backend: MemoryPendingKeyBackend(), clock: { 0 }), configuration: config
        )
    }

    private func member() -> MemorySessionTokens {
        MemorySessionTokens(access: "access-1", refresh: "refresh-1", scope: "full", account: "user-7788")
    }

    func testGuestIsSentWithoutAuthorizationAndMemberWithIt() async throws {
        for (tokens, authorization) in [(MemorySessionTokens(), nil), (member(), "Bearer access-1")] {
            let source = client(tokens: tokens)
            let model = subject(source, expected: source.currentOwnership(credentialsReadable: true))
            fill(model)
            model.submit()
            await eventually { model.state == .sent }
            XCTAssertEqual(FeedbackStubProtocol.requests.count, 1)
            let request = try XCTUnwrap(FeedbackStubProtocol.requests.first)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/products/tb:milk/feedback")
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(request.value(forHTTPHeaderField: HeaderNames.authorization), authorization)
            XCTAssertEqual(request.value(forHTTPHeaderField: HeaderNames.deviceId), "dev-1")
            XCTAssertNotNil(request.value(forHTTPHeaderField: HeaderNames.sign))
            XCTAssertNotNil(request.value(forHTTPHeaderField: HeaderNames.idempotencyKey))
        }
    }

    func testSignOutAfterOpeningSendsNothing() async {
        let source = client(tokens: member())
        let model = subject(source, expected: source.currentOwnership(credentialsReadable: true))
        fill(model)
        source.signOut()
        // 故意保持 canSubmit 为 true，证明网络层的固定归属也会拦下
        model.submit()
        await eventually { model.state != .submitting }
        await settle()
        XCTAssertNotEqual(model.state, .sent)
        XCTAssertTrue(FeedbackStubProtocol.requests.isEmpty, "不改按游客发出")
    }

    func testBasicModeIsAlsoStoppedByTheNetworkLayer() async {
        let source = client(tokens: MemorySessionTokens(), privacy: PrivacyRaw.basic)
        let model = subject(source, expected: source.currentOwnership(credentialsReadable: true))
        fill(model)
        model.submit()
        await eventually { model.state != .submitting }
        await settle()
        XCTAssertNotEqual(model.state, .sent)
        XCTAssertTrue(FeedbackStubProtocol.requests.isEmpty)
    }
}

/// 记录完整请求头的假服务，一律返回提交成功（SearchStubProtocol 不记录请求头）。
private final class FeedbackStubProtocol: URLProtocol {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var recorded: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.withLock { recorded }
    }

    static func reset() {
        lock.withLock { recorded = [] }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.withLock { Self.recorded.append(request) }
        guard let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:]
        ) else { return }
        let body = SearchFixtures.envelope(0, data: "{\"feedback_id\":\"0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5b10\"}")
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
