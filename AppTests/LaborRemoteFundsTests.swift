@testable import Couli
import CouliNetwork
import CryptoKit
import Foundation
import Router
import Wallet
import WalletCore
import XCTest

/// 劳务协议接真实接口的公共部分：真实 ApiClient + 本地假服务；全文由 `LaborTextStub` 回答，不连任何地址。
@MainActor
class LaborFundsTestCase: WalletFlowTestCase {
    static let text = "推广服务劳务协议 第三版"
    static let newText = "推广服务劳务协议 第四版"
    static let read = "GET /v1/me/labor-agreement"
    static let signPath = "/v1/me/labor-agreement/sign"

    /// 页面只弱持有钱包（`WalletDeps.env` 是 unowned）：整条用例期间留住组合，同 App 里 AppWallet 的生命周期。
    private(set) var fixture: WalletAppFixture?

    var signs: [WalletStubProtocol.Recorded] {
        WalletStubProtocol.requests("POST", Self.signPath)
    }

    override func tearDown() {
        fixture = nil
        LaborTextStub.reset()
        super.tearDown()
    }

    /// `signed`：最近一次签过的版本。
    func agreement(version: Int = 3, sha: String = LaborTextStub.sha(LaborFundsTestCase.text), needSign: Bool = true,
                   signed: Int? = nil) -> String {
        "{\"version\":\(version),\"text_url\":\"https://cdn.example.invalid/labor.txt\",\"text_sha256\":\"\(sha)\","
            + "\"need_sign\":\(needSign),\"signed_version\":\(signed.map(String.init) ?? "null"),\"signed_at\":null}"
    }

    /// 生产后端，只把取全文的传输层换成本地回答。
    func open() async throws -> LaborAgreementController {
        let fixture = make()
        self.fixture = fixture
        fixture.wallet.installBackends(realname: nil, labor: ApiLaborBackend(
            api: fixture.api, readGate: fixture.wallet.gates.read, signGate: fixture.wallet.gates.labor,
            fetcher: LaborTextStub.fetcher
        ))
        await verifyRealname(fixture)
        let page = try XCTUnwrap(fixture.open(WalletRoutes.laborAgreement)?.controller as? LaborAgreementController)
        page.load()
        await waitUntil("协议没有读完") { page.state.phase != .loading }
        return page
    }

    func sign(_ page: LaborAgreementController) async {
        let count = signs.count
        LaborActions.make(page, page.state).sign()
        await waitUntil("签署没有发出") { self.signs.count > count }
        await waitUntil("签署没有结束") { !page.state.signing }
    }
}

/// 劳务协议接真实接口（BR-WDR-31）：正文按服务端下发的地址取回并核对摘要，签署原样回传版本与摘要。
@MainActor
final class LaborRemoteFundsTests: LaborFundsTestCase {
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
        for _ in 0..<3 {
            await sign(page)
        }
        await waitUntil("10004 之后没有重新读到协议") { page.state.phase == .content }
        LaborActions.make(page, page.state).toggle()
        await sign(page)
        let keys = signs.map { $0.header("Idempotency-Key") }
        XCTAssertEqual(Set(keys.dropLast()).count, 1, "断连后重试与随后的 50001 沿用原键")
        XCTAssertNotEqual(keys.last, keys.first, "10004 之后用新键")
    }

    /// 停在签署页时后台发了新版：两种答复都换成新版正文、清空勾选、提示已更新，不代用户签署；用户再勾选后签的是新版。
    func testReplacedAgreementIsReloadedAndNeverSignedForTheUser() async throws {
        let rejections = [(10004, "{\"consent_type\":\"labor_agreement\"}"),
                          (20001, "{\"fields\":[\"text_sha256\",\"agreed\"]}")]
        for (code, data) in rejections {
            WalletStubProtocol.reset()
            script.install()
            script.ok(Self.read, agreement())
            script.on("POST \(Self.signPath)", .envelope(code: code, data: data, headers: [:]),
                      .envelope(code: 0, data: "{}", headers: [:]))
            LaborTextStub.answer(body: Data(Self.text.utf8), type: "text/plain; charset=utf-8")
            let page = try await open()
            XCTAssertNil(page.state.updateNotice, "首次进入不提示已更新")
            LaborActions.make(page, page.state).toggle()
            // 用户读着第三版时，后台发布第四版
            script.ok(Self.read, agreement(version: 4, sha: LaborTextStub.sha(Self.newText)))
            LaborTextStub.answer(body: Data(Self.newText.utf8), type: "text/plain; charset=utf-8")
            await sign(page)
            await waitUntil("\(code) 没有换成新版") { page.state.phase == .content }
            await settle()
            XCTAssertEqual(page.state.version, "4", "\(code)")
            XCTAssertEqual(page.state.text, Self.newText, "\(code)")
            XCTAssertEqual(page.state.sha256, LaborTextStub.sha(Self.newText), "\(code)")
            XCTAssertFalse(page.state.checked, "\(code) 勾选要清空")
            XCTAssertFalse(page.signEnabled, "\(code)")
            XCTAssertEqual(page.state.updateNotice?.message(WalletDraftTexts()), "劳务协议已更新，需要重新阅读并签署后才能提现")
            XCTAssertNil(page.state.error, "\(code) 不再叠一条看不懂的错误")
            LaborActions.make(page, page.state).sign()
            await settle()
            XCTAssertEqual(signs.count, 1, "\(code) 没重新勾选不能签，也不自动重签")
            LaborActions.make(page, page.state).toggle()
            await sign(page)
            XCTAssertEqual(signs.count, 2)
            XCTAssertEqual(signs.last?.json["version"] as? Int, 4)
            XCTAssertEqual(signs.last?.json["text_sha256"] as? String, LaborTextStub.sha(Self.newText))
            XCTAssertNotEqual(signs.last?.header("Idempotency-Key"), signs.first?.header("Idempotency-Key"))
        }
    }

    /// 新版正文取不到或摘要不符：旧正文不留在页面上、不能签；重试读到后仍提示已更新、仍未勾选。
    func testReplacedAgreementThatFailsTheDigestCannotBeSigned() async throws {
        script.ok(Self.read, agreement())
        script.fail("POST \(Self.signPath)", 10004, data: "{\"consent_type\":\"labor_agreement\"}")
        LaborTextStub.answer(body: Data(Self.text.utf8), type: "text/plain; charset=utf-8")
        let page = try await open()
        LaborActions.make(page, page.state).toggle()
        script.ok(Self.read, agreement(version: 4, sha: LaborTextStub.sha(Self.newText)))
        await sign(page)
        await waitUntil("没有结算为加载失败") { page.state.phase == .error }
        XCTAssertNil(page.state.text, "旧正文不能留着")
        XCTAssertNotNil(page.state.error)
        LaborActions.make(page, page.state).toggle()
        LaborActions.make(page, page.state).sign()
        await settle()
        XCTAssertEqual(signs.count, 1)
        LaborTextStub.answer(body: Data(Self.newText.utf8), type: "text/plain; charset=utf-8")
        LaborActions.make(page, page.state).retry()
        await waitUntil("重试没有读到新版") { page.state.phase == .content }
        XCTAssertEqual(page.state.version, "4")
        XCTAssertFalse(page.state.checked)
        XCTAssertNotNil(page.state.updateNotice)
        XCTAssertEqual(signs.count, 1)
    }

    /// 与协议换版无关的拒绝：留在原正文、保留勾选、照旧显示错误，不重新读取。
    func testOtherRejectionsKeepTheTextAndTheCheck() async throws {
        script.ok(Self.read, agreement())
        script.on("POST \(Self.signPath)", .envelope(code: 20001, data: "{\"fields\":[\"agreed\"]}", headers: [:]),
                  .envelope(code: 10004, data: "{\"consent_type\":\"privacy\"}", headers: [:]))
        LaborTextStub.answer(body: Data(Self.text.utf8), type: "text/plain; charset=utf-8")
        let page = try await open()
        LaborActions.make(page, page.state).toggle()
        let reads = LaborTextStub.requests.count
        for _ in 0..<2 {
            await sign(page)
            await settle()
            XCTAssertEqual(page.state.phase, .content)
            XCTAssertTrue(page.state.checked)
            XCTAssertNotNil(page.state.error)
            XCTAssertNil(page.state.updateNotice)
        }
        XCTAssertEqual(LaborTextStub.requests.count, reads)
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
        LaborTextStub.answer(status: 302, body: body, type: "text/plain", location: LaborTextStub.elsewhere)
        result = await LaborTextStub.fetcher.fetch(url, expectedSha256: sha)
        XCTAssertNil(result, "不跟随重定向")
        XCTAssertEqual(LaborTextStub.requests.map { $0.url?.absoluteString }, [url, url], "没有去重定向的地址取")
        let large = String(repeating: "a", count: 1_048_576 + 1)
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
        XCTAssertNil(LaborText.display(Data("<html><body> </body></html>".utf8), mimeType: "text/html", charset: nil))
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

    /// 重定向的目标：跟过去就会取到摘要相符的正文，所以跟了一定会被用例发现。
    static let elsewhere = "https://other.example.invalid/labor.txt"
    /// 最近一次取文用的会话配置。
    private(set) nonisolated(unsafe) static var configuration: URLSessionConfiguration?

    static let fetcher = LaborTextFetcher(configuration: {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LaborTextStub.self]
        lock.withLock { configuration = config }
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
            configuration = nil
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
        if answer.status == 302, url.absoluteString != Self.elsewhere, let target = URL(string: Self.elsewhere) {
            Self.answer(body: answer.body, type: "text/plain")
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
