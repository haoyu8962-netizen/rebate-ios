@testable import Couli
import CouliNetwork
import CryptoKit
import Foundation
import Router
import Wallet
import WalletCore
import XCTest

/// 劳务协议接真实接口（BR-WDR-31）：正文按服务端下发的地址取回并核对摘要，签署原样回传版本与摘要。
/// 真实 ApiClient + 本地假服务；全文由 `LaborTextStub` 回答，不连任何地址。
@MainActor
final class LaborRemoteFundsTests: WalletFlowTestCase {
    private static let text = "推广服务劳务协议 第三版"
    private static let read = "GET /v1/me/labor-agreement"
    private static let signPath = "/v1/me/labor-agreement/sign"

    /// 页面只弱持有钱包（`WalletDeps.env` 是 unowned）：整条用例期间留住组合，同 App 里 AppWallet 的生命周期。
    private var fixture: WalletAppFixture?

    private var signs: [WalletStubProtocol.Recorded] {
        WalletStubProtocol.requests("POST", Self.signPath)
    }

    override func tearDown() {
        fixture = nil
        LaborTextStub.reset()
        super.tearDown()
    }

    private func agreement(sha: String = LaborTextStub.sha(LaborRemoteFundsTests.text)) -> String {
        "{\"version\":3,\"text_url\":\"https://cdn.example.invalid/labor.txt\",\"text_sha256\":\"\(sha)\","
            + "\"need_sign\":true,\"signed_version\":null,\"signed_at\":null}"
    }

    /// 生产后端，只把取全文的传输层换成本地回答。
    private func open() async throws -> LaborAgreementController {
        let fixture = make()
        self.fixture = fixture
        fixture.wallet.installBackends(realname: nil, labor: ApiLaborBackend(
            api: fixture.api, readGate: fixture.wallet.gates.read, signGate: fixture.wallet.gates.labor,
            fetchText: { await LaborTextStub.fetcher.fetch($0, expectedSha256: $1) }
        ))
        await verifyRealname(fixture)
        let page = try XCTUnwrap(fixture.open(WalletRoutes.laborAgreement)?.controller as? LaborAgreementController)
        page.load()
        await waitUntil("协议没有读完") { page.state.phase != .loading }
        return page
    }

    private func sign(_ page: LaborAgreementController) async {
        let count = signs.count
        LaborActions.make(page, page.state).sign()
        await waitUntil("签署没有发出") { self.signs.count > count }
        await waitUntil("签署没有结束") { !page.state.signing }
    }

    func testProductionWiringUsesTheContractBackend() {
        XCTAssertTrue(make().wallet.deps.labor is ApiLaborBackend)
    }

    func testShowsDeliveredTextAndSignsExactlyThatVersion() async throws {
        script.ok(Self.read, agreement())
        LaborTextStub.answer(body: Data(Self.text.utf8), type: "text/plain; charset=utf-8")
        let page = try await open()
        XCTAssertEqual(page.state.phase, .content)
        XCTAssertEqual(page.state.version, "3")
        XCTAssertEqual(page.state.text, Self.text)
        XCTAssertFalse(page.state.checked, "默认不勾选")
        LaborActions.make(page, page.state).sign()
        await settle()
        XCTAssertTrue(signs.isEmpty, "不勾选不签署")
        LaborActions.make(page, page.state).toggle()
        await sign(page)
        let sent = try XCTUnwrap(signs.first)
        XCTAssertEqual(signs.count, 1)
        XCTAssertEqual(sent.json["version"] as? Int, 3)
        XCTAssertEqual(sent.json["text_sha256"] as? String, LaborTextStub.sha(Self.text))
        XCTAssertEqual(sent.json["agreed"] as? Bool, true)
        XCTAssertEqual(sent.json.count, 3)
        XCTAssertNotNil(sent.header("Idempotency-Key"))
        XCTAssertNotNil(sent.header("X-Sign"))
        XCTAssertNil(page.state.error)
        XCTAssertTrue(posts.isEmpty, "签署不重放提现")
        // 取全文的请求不带登录令牌与设备标识
        for name in ["Authorization", "X-Device-Id", "X-Sign", "Cookie"] {
            XCTAssertNil(LaborTextStub.requests.first?.value(forHTTPHeaderField: name), name)
        }
    }

    func testMismatchedOrMissingTextCannotBeSigned() async throws {
        script.ok(Self.read, agreement(sha: String(repeating: "0", count: 64)))
        LaborTextStub.answer(body: Data(Self.text.utf8), type: "text/plain")
        let page = try await open()
        XCTAssertEqual(page.state.phase, .error, "摘要不符不显示正文")
        XCTAssertNil(page.state.text)
        LaborActions.make(page, page.state).toggle()
        LaborActions.make(page, page.state).sign()
        await settle()
        XCTAssertTrue(signs.isEmpty)
        // 后台改好后点【重试】即可读到
        script.ok(Self.read, agreement())
        LaborActions.make(page, page.state).retry()
        await waitUntil("重试没有读到") { page.state.phase == .content }
    }

    func testKeyIsReusedOnlyWhileTheOutcomeIsUnknown() async throws {
        script.ok(Self.read, agreement())
        LaborTextStub.answer(body: Data(Self.text.utf8), type: "text/plain")
        script.on("POST \(Self.signPath)", .disconnect, .envelope(code: 50001, data: "null", headers: [:]),
                  .envelope(code: 10004, data: "{\"consent_type\":\"labor_agreement\"}", headers: [:]),
                  .envelope(code: 0, data: "{}", headers: [:]))
        let page = try await open()
        LaborActions.make(page, page.state).toggle()
        for _ in 0..<4 {
            await sign(page)
        }
        let keys = signs.map { $0.header("Idempotency-Key") }
        XCTAssertEqual(Set(keys.dropLast()).count, 1, "断连后重试与随后的 50001 沿用原键")
        XCTAssertNotEqual(keys.last, keys.first, "10004 之后用新键")
    }

    func testFetcherRejectsUnsafeOrOversizedAnswers() async {
        let body = Data(Self.text.utf8)
        let sha = LaborTextStub.sha(Self.text)
        let refused = ["http://cdn.example.invalid/a", "https://user:pw@cdn.example.invalid/a", "file:///etc/hosts", ""]
        for address in refused {
            XCTAssertNil(LaborTextFetcher.allowed(address), address)
        }
        let url = "https://cdn.example.invalid/a"
        LaborTextStub.answer(status: 404, body: body, type: "text/plain")
        var result = await LaborTextStub.fetcher.fetch(url, expectedSha256: sha)
        XCTAssertNil(result, "只收 200")
        LaborTextStub.answer(status: 302, body: body, type: "text/plain", location: "https://other.example.invalid/")
        result = await LaborTextStub.fetcher.fetch(url, expectedSha256: sha)
        XCTAssertNil(result, "不跟随重定向")
        XCTAssertFalse(LaborTextStub.requests.contains { $0.url?.host == "other.example.invalid" })
        let large = String(repeating: "a", count: LaborTextFetcher.maxBytes + 1)
        LaborTextStub.answer(body: Data(large.utf8), type: "text/plain")
        result = await LaborTextStub.fetcher.fetch(url, expectedSha256: LaborTextStub.sha(large))
        XCTAssertNil(result, "超过 1 MiB 不收")
        LaborTextStub.answer(body: body, type: "text/plain")
        result = await LaborTextStub.fetcher.fetch(url, expectedSha256: sha)
        XCTAssertEqual(result, Self.text)
    }

    func testHtmlBecomesReadablePlainText() {
        let html = """
        <!doctype html><html><head><title>隐藏</title><style>p{color:red}</style></head><body>
        <h1>劳务协议</h1><p>甲方&nbsp;&amp;&#20057;方<br>金额 &lt; 800 元</p><!-- 内部备注 -->
        <ul><li>第一条</li><li><b>第二条</b></li></ul><script>alert(1)</script></body></html>
        """
        let shown = LaborText.display(Data(html.utf8), mimeType: "text/html", charset: "utf-8")
        XCTAssertEqual(shown, "劳务协议\n\n甲方 &乙方\n金额 < 800 元\n\n• 第一条\n• 第二条")
        XCTAssertEqual(LaborText.plain("<p>&amp;lt;保留&amp;gt; &unknown;</p>"), "&lt;保留&gt; &unknown;", "实体只还原一次")
        XCTAssertNil(LaborText.display(Data("<html><body> </body></html>".utf8), mimeType: nil, charset: nil))
        XCTAssertEqual(LaborText.display(Data("比例 < 5%".utf8), mimeType: "text/plain", charset: nil), "比例 < 5%")
    }
}

/// 取全文的本地回答（只接管测试给 `LaborTextFetcher` 的会话）。
final class LaborTextStub: URLProtocol, @unchecked Sendable {
    private struct Answer {
        let status: Int
        let body: Data
        let headers: [String: String]
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var next: Answer?
    private nonisolated(unsafe) static var seen: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.withLock { seen }
    }

    static let fetcher = LaborTextFetcher(configuration: {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LaborTextStub.self]
        return config
    })

    static func answer(status: Int = 200, body: Data, type: String, location: String? = nil) {
        var headers = ["Content-Type": type]
        headers["Location"] = location
        lock.withLock { next = Answer(status: status, body: body, headers: headers) }
    }

    static func reset() {
        lock.withLock {
            next = nil
            seen = []
        }
    }

    nonisolated static func sha(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let answer = Self.lock.withLock {
            Self.seen.append(request)
            return Self.next
        }
        guard let answer, let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
