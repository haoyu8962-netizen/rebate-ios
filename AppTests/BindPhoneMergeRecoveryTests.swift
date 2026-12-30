@testable import Couli
import CouliNetwork
import Foundation
@testable import Login
import MeCore
import Router
import Session
import XCTest

/// BR-ID-06 细则「并号响应丢失」「待加验账号」。真实绑定页执行器、路由与会话，只换传输层和内存令牌。
/// 重试入口按现有页面 API 断言：10010 后原页面重新给出同一票据的 `.merge` 弹窗（新编号），由用户再点一次【并入】。
@MainActor
final class BindPhoneMergeRecoveryTests: App13a2TestCase {
    // MARK: - 响应丢失

    func testLostMergeResponseEndsSourceSessionAndReturnsToLogin() async throws {
        let current = try await offer()
        script.fail(Self.refresh, 10404)
        let held = try await confirmAndHold(current, next: Self.code(10002))
        WalletStubProtocol.release(held, with: .disconnect)
        await checkSessionEnded(current)
        XCTAssertFalse(current.app.router.path.contains { $0.id == current.page.entryId }, "不能留在原绑定页重做并号")
        // 允许直接结束会话，也允许同键重试一次拿到 10002；不能换键重做。
        XCTAssertLessThanOrEqual(merges.count, 2)
        XCTAssertEqual(Set(merges.map { $0.header(HeaderNames.idempotencyKey) }).count, 1)
    }

    func testRevokedSourceSessionReturnsToLogin() async throws {
        let current = try await offer()
        script.fail(Self.refresh, 10404)
        let held = try await confirmAndHold(current, next: Self.code(10002))
        WalletStubProtocol.release(held, with: Self.code(10002))
        await checkSessionEnded(current)
        XCTAssertEqual(merges.count, 1, "刷新被拒后不能重放并号")
    }

    func testLateLostResponseCannotEndReplacementSession() async throws {
        let current = try await offer()
        let app = current.app
        let held = try await confirmAndHold(current, next: Self.code(30411))
        script.ok(Self.meRead, MeSamples.me(account: "other"))
        try app.switchAccount(to: "other")
        let replacement = try XCTUnwrap(app.tokens.readSession())
        let generation = app.client.sessionGeneration
        WalletStubProtocol.release(held, with: .disconnect)
        await quietWindow(0.6)
        XCTAssertEqual(try app.tokens.readSession(), replacement)
        XCTAssertEqual(app.client.sessionGeneration, generation)
        XCTAssertNotEqual(app.router.path.last?.route, RoutePolicy.login)
        XCTAssertEqual(merges.count, 1)
    }

    // MARK: - 10010

    func testTargetVerificationGuidesToPhoneAccountWithoutSourceReverify() async throws {
        let current = try await offer()
        try await receiveVerificationRequired(current)
        let messages = [current.page.notice?.text, current.page.toast?.text, current.app.login.toast?.text]
            .compactMap(\.self)
        let generic = current.app.login.texts.text("error.10010")
        XCTAssertFalse(messages.contains(generic), "通用句会让人以为要核实当前账号")
        XCTAssertTrue(messages.contains { $0.contains("手机号") && $0.contains("登录") },
                      "应引导用户用手机号登录目标账号完成加验")
        await quietWindow(0.4)
        XCTAssertEqual(merges.count, 1, "不能自动重试")
        checkNoReverify(current.app)
        try checkSourceUnchanged(current)
    }

    func testUnexpiredTicketRetriesInPlaceOnceAndCompletes() async throws {
        let current = try await offer()
        let app = current.app
        try await receiveVerificationRequired(current, next: .hold)
        let retry = try retryID(current)
        current.page.confirmMerge(dialogId: current.id)
        await quietWindow(0.3)
        XCTAssertEqual(merges.count, 1, "旧弹窗编号不能发起重试")
        XCTAssertEqual(current.page.dialog?.id, retry)
        current.page.confirmMerge(dialogId: retry)
        current.page.confirmMerge(dialogId: retry)
        await waitUntil("手动重试没有发出") { self.merges.count == 2 && self.heldId(Self.mergeWrite) != nil }
        let held = try XCTUnwrap(heldId(Self.mergeWrite))
        await quietWindow(0.3)
        XCTAssertEqual(merges.count, 2, "连点只发一次")
        XCTAssertEqual(merges.last?.json as? [String: String], ["merge_ticket": Self.ticket])
        script.ok(Self.meRead, MeSamples.me(account: Self.target))
        WalletStubProtocol.release(held, with: Self.code(0, Self.merged))
        await waitUntil("重试成功后没有切到目标账号") {
            app.tokens.account == Self.target && app.routing.guardState.session == .phoneBound
                && !app.router.path.contains { $0.id == current.page.entryId }
        }
        XCTAssertEqual(binds.count, 1, "重试不重新验证手机号")
        XCTAssertTrue(sent(Self.smsSend).isEmpty)
        checkNoReverify(app)
    }

    func testRetryStillAllowedJustBeforeOriginalTicketExpires() async throws {
        let current = try await offer()
        try await receiveVerificationRequired(current, next: Self.code(30411))
        let retry = try retryID(current)
        current.app.login.bind.clock = { current.issued + 299_000 }
        current.page.confirmMerge(dialogId: retry)
        await waitUntil("未过期票据应能重试") { self.merges.count == 2 && !current.page.submitting }
        await quietWindow(0.3)
        XCTAssertNil(current.page.dialog, "30411 表示票据不可再用，不能继续重试")
        try checkSourceUnchanged(current)
    }

    /// 五分钟从首次收到票据算起，10010 不延长。
    func testRetryRejectedWhenOriginalTicketExpires() async throws {
        let current = try await offer()
        current.app.login.bind.clock = { current.issued + 200_000 }
        try await receiveVerificationRequired(current)
        let retry = try retryID(current)
        current.app.login.bind.clock = { current.issued + 300_000 }
        try await checkRetryBlocked(current, retry)
        try checkSourceUnchanged(current)
    }

    // MARK: - 重试归属

    func testRetryRejectedAfterLogout() async throws {
        let (current, retry) = try await readyToRetry()
        let loggedOut = await current.app.login.logout()
        XCTAssertTrue(loggedOut)
        try await checkRetryBlocked(current, retry)
        XCTAssertNil(current.app.tokens.account)
    }

    func testRetryRejectedAfterAccountEntersDeletion() async throws {
        let (current, retry) = try await readyToRetry()
        let app = current.app
        try app.tokens.save(access: "at-r", refresh: "rt-r", scope: SessionScope.deletionOnly,
                            account: current.source.account, loginEpoch: current.source.loginEpoch)
        app.routing.sessionStateChanged(resumePending: false)
        try await checkRetryBlocked(current, retry)
    }

    func testRetryRejectedAfterAccountSwitch() async throws {
        let (current, retry) = try await readyToRetry()
        script.ok(Self.meRead, MeSamples.me(account: "other"))
        try current.app.switchAccount(to: "other")
        try await checkRetryBlocked(current, retry)
        XCTAssertEqual(current.app.tokens.account, "other")
    }

    func testRetryRejectedAfterPhoneChangesEvenWhenRestored() async throws {
        let (current, retry) = try await readyToRetry()
        current.page.setPhone("13600004411")
        XCTAssertNil(current.page.dialog)
        current.page.setPhone(Self.newPhone)
        try await checkRetryBlocked(current, retry)
        try checkSourceUnchanged(current)
    }
}

private extension BindPhoneMergeRecoveryTests {
    static let mergeWrite = "POST /v1/auth/merge"
    static let refresh = "POST /v1/auth/refresh"
    static let ticket = "retry+ticket/a=b"
    static let target = "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5a62"
    static let merged = """
    {"user_id":"\(target)","is_new_user":false,"tokens":{
      "access_token":"at-target","access_expires_at":"2099-01-01T00:30:00+08:00",
      "refresh_token":"rt-target","refresh_expires_at":"2099-02-01T00:00:00+08:00","session_scope":"full"}}
    """

    struct Offer {
        let app: MeAppFixture
        let page: BindPhoneController
        let id: Int
        let source: SessionSnapshot
        let issued: Int64
    }

    var merges: [WalletStubProtocol.Recorded] {
        sent(Self.mergeWrite)
    }

    /// 从六格输入得到 30411 mergeable，停在并号确认。
    func offer() async throws -> Offer {
        script.ok(Self.meRead, MeSamples.me(inviter: false, phoneBound: false))
        script.fail(Self.bindWrite, 30411, data: #"{"reason":"mergeable","merge_ticket":"\#(Self.ticket)"}"#)
        let app = make(phoneKnown: false)
        app.login.phone.record(false, generation: app.client.sessionGeneration)
        let issued = app.login.bind.clock()
        app.login.bind.clock = { issued }
        app.router.open(RouteRequest(route: RoutePolicy.bindPhone, from: .inApp))
        let destination = try XCTUnwrap(app.router.path.last)
        let page = app.login.bindEntry(for: destination).controller
        app.login.scenePhaseChanged(active: true)
        page.setPhone(Self.newPhone)
        let source = try XCTUnwrap(app.tokens.readSession())
        page.editEnteredCode("123456", form: page.formGenValue)
        await waitUntil("没有弹出并号确认") { page.dialog != nil && !page.submitting }
        let id = try XCTUnwrap(page.dialog?.id)
        return Offer(app: app, page: page, id: id, source: source, issued: issued)
    }

    /// 首个并号请求挂起，之后的请求得到 `next`。
    func confirmAndHold(_ current: Offer, next: WalletStubProtocol.Reply) async throws -> Int {
        script.on(Self.mergeWrite, .hold, next)
        current.page.confirmMerge(dialogId: current.id)
        await waitUntil("并号请求没有发出") { self.heldId(Self.mergeWrite) != nil }
        return try XCTUnwrap(heldId(Self.mergeWrite))
    }

    func receiveVerificationRequired(
        _ current: Offer, next: WalletStubProtocol.Reply = App13a2TestCase.code(30411)
    ) async throws {
        let held = try await confirmAndHold(current, next: next)
        WalletStubProtocol.release(held, with: Self.code(10010, #"{"method":"id_number","fail_limit":3}"#))
        await waitUntil("10010 没有落定") { !current.page.submitting }
        XCTAssertEqual(merges.count, 1)
    }

    func retryID(_ current: Offer, file: StaticString = #filePath, line: UInt = #line) throws -> Int {
        let dialog = try XCTUnwrap(current.page.dialog, "票据未过期，原页面应保留手动重试入口", file: file, line: line)
        let expected = BindDialog.merge(ticket: Self.ticket, phone: Self.newMasked, id: dialog.id)
        XCTAssertEqual(dialog, expected, file: file, line: line)
        XCTAssertNotEqual(dialog.id, current.id, "重试须使用新的弹窗编号", file: file, line: line)
        return dialog.id
    }

    func readyToRetry() async throws -> (Offer, Int) {
        let current = try await offer()
        try await receiveVerificationRequired(current)
        return try (current, retryID(current))
    }

    func checkRetryBlocked(_ current: Offer, _ retry: Int, file: StaticString = #filePath,
                           line: UInt = #line) async throws {
        current.page.confirmMerge(dialogId: retry)
        await quietWindow(0.4)
        XCTAssertEqual(merges.count, 1, "失效后不能再用旧票据", file: file, line: line)
        checkNoReverify(current.app, file: file, line: line)
    }

    func checkNoReverify(_ app: MeAppFixture, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(app.router.path.contains { $0.route == "Reverify" }, file: file, line: line)
        XCTAssertFalse(WalletStubProtocol.requests.contains { $0.path.hasPrefix("/v1/me/reverify") },
                       file: file, line: line)
    }

    func checkSourceUnchanged(_ current: Offer, file: StaticString = #filePath, line: UInt = #line) throws {
        let session = try current.app.tokens.readSession()
        XCTAssertEqual(session, current.source, file: file, line: line)
        XCTAssertEqual(current.app.router.path.last?.id, current.page.entryId, file: file, line: line)
        XCTAssertEqual(binds.count, 1, file: file, line: line)
        XCTAssertTrue(sent(Self.smsSend).isEmpty, file: file, line: line)
    }

    func checkSessionEnded(_ current: Offer, file: StaticString = #filePath, line: UInt = #line) async {
        let app = current.app
        await waitUntil("应按会话失效回到登录页", file: file, line: line) {
            app.tokens.account == nil && app.router.path.last?.route == RoutePolicy.login
        }
        await quietWindow(0.3)
        XCTAssertNil(app.client.isolatedSessionScope, file: file, line: line)
        XCTAssertEqual(app.routing.guardState.session, .guest, file: file, line: line)
        let done = app.login.texts.text(BindPhoneKeys.done)
        XCTAssertNotEqual(app.login.toast?.text, done, "结果未知，不能报绑定成功", file: file, line: line)
        XCTAssertEqual(binds.count, 1, file: file, line: line)
        XCTAssertTrue(sent(Self.smsSend).isEmpty, file: file, line: line)
    }
}
