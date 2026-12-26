@testable import Couli
import CouliNetwork
import Foundation
import Wallet
import WalletCore
import XCTest

/// 劳务协议「只签看到的那一份、每版只签一次」的守门用例（BR-WDR-31；2026-12-22 对抗评审提出的场景）。
@MainActor
final class LaborGuardFundsTests: LaborFundsTestCase {
    /// 后台答复不合契约却带着文字版本与正文：没有取文、没有核对摘要，不能当成协议显示，更不能签。
    func testMalformedAnswerIsNeverShownOrSigned() async throws {
        let sha = LaborTextStub.sha(Self.text)
        let malformed = [
            "{\"version\":\"3\",\"text\":\"没核对过的正文\",\"text_sha256\":\"\(sha)\",\"need_sign\":true}",
            "{\"version\":\"3\",\"text\":\"没核对过的正文\",\"text_url\":\"\",\"text_sha256\":\"\(sha)\",\"need_sign\":true}",
        ]
        for data in malformed {
            script.ok(Self.read, data)
            let page = try await open()
            XCTAssertEqual(page.state.phase, .error, data)
            XCTAssertNil(page.state.text, data)
            XCTAssertEqual(page.state.error?.key, "error.50001", "照旧按坏数据显示加载失败")
            LaborActions.make(page, page.state).toggle()
            LaborActions.make(page, page.state).sign()
            await settle()
            XCTAssertTrue(signs.isEmpty, data)
            XCTAssertTrue(LaborTextStub.requests.isEmpty, "没有可取的地址")
        }
        // 契约之外多带的正文不采用：只认按地址取回、摘要相符的那一份
        script.ok(Self.read, String(agreement().dropLast()) + ",\"text\":\"没核对过的正文\"}")
        LaborTextStub.answer(body: Data(Self.text.utf8), type: "text/plain; charset=utf-8")
        let page = try await open()
        XCTAssertEqual(page.state.text, Self.text)
    }

    /// 不用再签（别的设备已签，或上次结果未知其实已签成；签过的旧版仍有效也算）：不给再签一次的机会，直接回提现页重查 rules。
    /// 不取全文：全文服务出故障也照样能回去。
    func testNothingToSignReturnsToWithdrawWithoutTheText() async throws {
        for signed in [3, 2] {
            WalletStubProtocol.reset()
            script.install()
            script.ok("GET /v1/withdrawals/rules", WalletSamples.rules(can: false, block: 10004))
            script.ok(Self.read, agreement(needSign: false, signed: signed))
            let fixture = makeWithBackend()
            let form = try await withdraw(fixture)
            let stack = fixture.router.path
            await typeAmount(form, "5")
            actions(form).guide()
            await waitUntil("协议页没有打开") { fixture.router.path.last?.route == WalletRoutes.laborAgreement }
            let page = try XCTUnwrap(fixture.page(WalletRoutes.laborAgreement)?.controller as? LaborAgreementController)
            script.ok("GET /v1/withdrawals/rules", WalletSamples.rules(net: 500))
            page.load()
            await waitUntil("没有回到提现页") { fixture.router.path.last?.route == WalletRoutes.withdraw }
            XCTAssertEqual(fixture.router.path, stack, "只关协议页，回到同一个提现页")
            await waitUntil("回来没有重查 rules") { form.state.rules?.canWithdraw == true }
            XCTAssertEqual(form.state.amountText, "5", "金额保留")
            LaborActions.make(page, page.state).toggle()
            LaborActions.make(page, page.state).sign()
            await settle(40)
            XCTAssertFalse(page.signEnabled)
            XCTAssertTrue(signs.isEmpty, "签过 \(signed)")
            XCTAssertTrue(posts.isEmpty, "不自动提交提现")
            XCTAssertTrue(LaborTextStub.requests.isEmpty, "不用取全文")
        }
    }

    /// 签署被拒后重读，后台说不用再签、全文又取不到：照样离开，不留在错误页、不重签。
    func testRejectedThenNothingToSignLeavesThePage() async throws {
        script.ok(Self.read, agreement())
        script.fail("POST \(Self.signPath)", 10004, data: "{\"consent_type\":\"labor_agreement\"}")
        LaborTextStub.answer(body: Data(Self.text.utf8), type: "text/plain; charset=utf-8")
        let page = try await open()
        LaborActions.make(page, page.state).toggle()
        script.ok(Self.read, agreement(version: 4, needSign: false, signed: 4))
        LaborTextStub.answer(status: 500, body: Data(), type: "text/plain")
        await sign(page)
        await waitUntil("没有离开签署页") { self.fixture?.router.path.last?.route != WalletRoutes.laborAgreement }
        XCTAssertEqual(signs.count, 1)
    }

    /// 签过旧版、因新版要重签而进来：一进来就提示已更新、不沿用旧勾选；从没签过的人不提示。
    func testResigningUserSeesTheUpdatedNoticeOnEntry() async throws {
        LaborTextStub.answer(body: Data(Self.newText.utf8), type: "text/plain; charset=utf-8")
        script.ok(Self.read, agreement(version: 4, sha: LaborTextStub.sha(Self.newText), signed: 3))
        let resigning = try await open()
        XCTAssertEqual(resigning.state.updateNotice?.key, "labor_agreement.resign_hint")
        XCTAssertFalse(resigning.state.checked)
        LaborActions.make(resigning, resigning.state).toggle()
        await sign(resigning)
        XCTAssertEqual(signs.last?.json["version"] as? Int, 4)

        // 从没签过；或记录里的版本并不更低（后台数据矛盾）：都不能说「已更新」
        for signed in [nil, 4, 5] {
            script.ok(Self.read, agreement(version: 4, sha: LaborTextStub.sha(Self.newText), signed: signed))
            let page = try await open()
            XCTAssertEqual(page.state.phase, .content)
            XCTAssertNil(page.state.updateNotice, "\(String(describing: signed))")
        }
    }

    /// 全文按后台给的地址取，不是写死的地址。
    func testTextComesFromTheDeliveredAddress() async throws {
        for url in ["https://cdn.example.invalid/one.txt", "https://api.example.invalid/legal/two.txt"] {
            script.ok(Self.read, agreement(url: url))
            LaborTextStub.answer(body: Data(Self.text.utf8), type: "text/plain; charset=utf-8")
            let page = try await open()
            XCTAssertEqual(page.state.phase, .content)
            XCTAssertEqual(LaborTextStub.requests.last?.url?.absoluteString, url)
        }
    }

    /// 旧版画面上取出的按钮回调，换成新版之后才到达：不能勾选、更不能签新版。
    func testCallbacksOfTheOldVersionNeverTouchTheNewOne() async throws {
        script.ok(Self.read, agreement())
        script.on("POST \(Self.signPath)",
                  .envelope(code: 10004, data: "{\"consent_type\":\"labor_agreement\"}", headers: [:]),
                  .envelope(code: 0, data: "{}", headers: [:]))
        LaborTextStub.answer(body: Data(Self.text.utf8), type: "text/plain; charset=utf-8")
        let page = try await open()
        let old = LaborActions.make(page, page.state)
        old.toggle()
        let checked = LaborActions.make(page, page.state)
        script.ok(Self.read, agreement(version: 4, sha: LaborTextStub.sha(Self.newText)))
        LaborTextStub.answer(body: Data(Self.newText.utf8), type: "text/plain; charset=utf-8")
        checked.sign()
        await waitUntil("没有换成新版") { page.state.version == "4" }
        old.toggle()
        XCTAssertFalse(page.state.checked, "旧版的勾选不作用于新版")
        LaborActions.make(page, page.state).toggle()
        XCTAssertTrue(page.state.checked)
        checked.sign()
        await settle()
        XCTAssertEqual(signs.count, 1, "旧版的【同意并签署】不签新版")
        await sign(page)
        XCTAssertEqual(signs.last?.json["version"] as? Int, 4, "用户在新版上点的照常签")
    }

    /// 版本、摘要任何一项和屏幕上的不同，都不是同一份协议。
    func testBothVersionAndDigestMustMatchTheScreen() async throws {
        script.ok(Self.read, agreement())
        LaborTextStub.answer(body: Data(Self.text.utf8), type: "text/plain; charset=utf-8")
        let page = try await open()
        var otherVersion = page.state
        otherVersion.version = "2"
        var otherDigest = page.state
        otherDigest.sha256 = LaborTextStub.sha(Self.newText)
        for shown in [otherVersion, otherDigest] {
            LaborActions.make(page, shown).toggle()
            XCTAssertFalse(page.state.checked)
        }
        LaborActions.make(page, page.state).toggle()
        for shown in [otherVersion, otherDigest] {
            LaborActions.make(page, shown).sign()
        }
        await settle()
        XCTAssertTrue(signs.isEmpty)
        await sign(page)
        XCTAssertEqual(signs.count, 1)
    }

    /// 没有协议后端：从打开、读取、勾选到签署，一个劳务或提现请求都不发。
    func testWithoutBackendNothingIsSentFromOpeningToSigning() async throws {
        let fixture = make()
        fixture.wallet.installBackends(realname: nil, labor: nil)
        await verifyRealname(fixture)
        let before = WalletStubProtocol.requests.count
        let page = try XCTUnwrap(fixture.open(WalletRoutes.laborAgreement)?.controller as? LaborAgreementController)
        page.load()
        LaborActions.make(page, page.state).toggle()
        LaborActions.make(page, page.state).sign()
        await quietWindow(0.5)
        XCTAssertEqual(page.state.phase, .unavailable)
        XCTAssertFalse(page.signEnabled)
        XCTAssertEqual(WalletStubProtocol.requests.count, before)
    }

    // MARK: - 正文

    /// 同一份字节、同一个摘要，不管响应头写什么都显示成同样的文字：尖括号里的金额、条款一个字不少。
    func testShownTextNeverDependsOnTheHeaders() async {
        let samples = ["<HTML>服务协议\n每笔扣除<CNY 500>元，余款结算。", "劳务协议\n甲方支付<USD 500>，乙方确认。",
                       "<!doctype html>\n&lt;保留&gt; 金额 < 800 元"]
        for sample in samples {
            for type in ["text/plain; charset=utf-8", "text/html; charset=utf-8", "text/plain; charset=iso-8859-1",
                         "application/octet-stream"] {
                LaborTextStub.answer(body: Data(sample.utf8), type: type)
                let shown = await LaborTextStub.fetcher.fetch(
                    "https://cdn.example.invalid/a", expectedSha256: LaborTextStub.sha(sample)
                )
                XCTAssertEqual(shown, sample, type)
            }
        }
        XCTAssertNil(LaborText.display(Data([0xC4, 0xE3, 0xBA, 0xC3])), "不是 UTF-8 就不显示，不猜字符集")
        XCTAssertNil(LaborText.display(Data(" \n ".utf8)), "没有可读文字")
    }

    /// 取文的上限写死在用例里：改大、去掉都会红。
    func testFetchLimits() async throws {
        let largest = String(repeating: "a", count: 1_048_576)
        LaborTextStub.answer(body: Data(largest.utf8), type: "text/plain")
        let shown = await LaborTextStub.fetcher.fetch(
            "https://cdn.example.invalid/a", expectedSha256: LaborTextStub.sha(largest)
        )
        XCTAssertEqual(shown?.count, largest.count, "正好 1 MiB 可以显示")
        let used = try XCTUnwrap(LaborTextStub.configuration)
        XCTAssertEqual(used.timeoutIntervalForRequest, 10)
        XCTAssertEqual(used.timeoutIntervalForResource, 10)
        XCTAssertNil(used.httpCookieStorage)
        XCTAssertFalse(used.httpShouldSetCookies)
        XCTAssertNil(used.urlCache)
        XCTAssertNil(used.urlCredentialStorage)
        // 生产后端用的就是这个取文实现，且没有换传输层
        let labor = try XCTUnwrap(make().wallet.deps.labor as? ApiLaborBackend)
        let production = labor.fetcher.configuration()
        XCTAssertNil(production.identifier)
        let system = URLSessionConfiguration.ephemeral.protocolClasses ?? []
        XCTAssertEqual((production.protocolClasses ?? []).map(NSStringFromClass), system.map(NSStringFromClass))
    }

    // MARK: - 幂等键

    private func failure(_ code: Int) -> ApiResult {
        .failure(code: code, msg: "", data: nil, traceId: nil, effect: ErrorEffect(code: code, kind: .toast),
                 idempotencyKey: nil)
    }

    private let dropped = ApiResult.transportFailure(
        kind: "disconnect", httpStatus: nil, idempotencyKey: nil, pendingKeyUnknown: false
    )
    private let owner = RequestOwnership(account: "user-a", generation: 1, epoch: 1)

    /// 先后收到这些答复时，每次签署用的键（同一身份、版本、摘要）；最后再签一次看键有没有换。
    private func keys(after replies: [ApiResult]) async -> [String] {
        let api = LaborKeyApi(replies)
        let backend = ApiLaborBackend(api: api, readGate: RetryAfterGate(), signGate: RetryAfterGate())
        for _ in 0...replies.count {
            _ = await backend.sign(version: "3", textSha256: "a", owner: owner)
        }
        return api.keys
    }

    /// 结果未知之后，没有定论的答复都沿用原键（服务端可能已记下签署）；有定论才换新键。
    func testKeyIsKeptUntilTheOutcomeIsKnown() async {
        for code in [10405, 42901, 50001, 50301, 40901, 10001, 10005] {
            let used = await keys(after: [dropped, failure(code)])
            XCTAssertEqual(Set(used).count, 1, "断连后遇到 \(code) 仍沿用原键")
        }
        for code in [10004, 20001, 30304] {
            let used = await keys(after: [dropped, failure(code)])
            XCTAssertEqual(used[0], used[1])
            XCTAssertNotEqual(used[1], used[2], "\(code) 是定论，之后用新键")
        }
        for code in [10405, 42901, 50001] {
            let used = await keys(after: [failure(code)])
            XCTAssertNotEqual(used[0], used[1], "没出现过结果未知，\(code) 之后用新键")
        }
        for code in [40901, 10001, 10005] {
            let used = await keys(after: [failure(code)])
            XCTAssertEqual(used[0], used[1], "\(code) 沿用原键")
        }
    }

    /// 结果未知的键只属于那个身份、那一版、那份摘要：任何一项变了都不能沿用。
    func testHeldKeyBelongsToOneOwnerVersionAndText() async {
        let otherAccount = RequestOwnership(account: "user-b", generation: 1, epoch: 1)
        let otherSession = RequestOwnership(account: "user-a", generation: 2, epoch: 1)
        for other in [otherAccount, otherSession, nil] {
            await assertNewKey(version: "3", sha: "a", owner: other)
        }
        await assertNewKey(version: "4", sha: "a", owner: owner)
        await assertNewKey(version: "3", sha: "b", owner: owner)
    }

    /// 先签「3 / a」断连，再按参数签：两次必须是两把键。
    private func assertNewKey(version: String, sha: String, owner other: RequestOwnership?, line: UInt = #line) async {
        let api = LaborKeyApi([dropped, dropped])
        let backend = ApiLaborBackend(api: api, readGate: RetryAfterGate(), signGate: RetryAfterGate())
        _ = await backend.sign(version: "3", textSha256: "a", owner: owner)
        _ = await backend.sign(version: version, textSha256: sha, owner: other)
        XCTAssertEqual(Set(api.keys).count, 2, "\(version) \(sha) \(String(describing: other))", line: line)
    }
}

/// 只记签署用的幂等键、按顺序回答；答完之后都成功。
private final class LaborKeyApi: WalletApi, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [ApiResult]
    private var used: [String] = []

    init(_ replies: [ApiResult]) {
        self.replies = replies
    }

    var keys: [String] {
        lock.withLock { used }
    }

    func send(_ call: ApiCall, isValid _: @escaping @Sendable () -> Bool,
              sendAllowed _: @escaping @Sendable () -> Bool, expected _: RequestOwnership?) async -> ApiResult {
        lock.withLock {
            used.append(call.idempotencyKey ?? "")
            return replies.isEmpty ? .success(data: nil, traceId: nil, idempotencyKey: nil) : replies.removeFirst()
        }
    }

    func confirmPending(operationId _: String, stepUpToken _: String?, target _: PendingTarget) async -> ApiResult {
        .localReject(reason: "unused")
    }

    func abandonPending(operationId _: String, target _: PendingTarget) async -> ApiResult {
        .localReject(reason: "unused")
    }

    func pendingStatus(operationId _: String) async -> PendingLookup {
        .none
    }

    func restorePending() async {}
}
