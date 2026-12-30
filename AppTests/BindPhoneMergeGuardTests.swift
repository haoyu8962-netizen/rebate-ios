@testable import Couli
import CouliNetwork
import Foundation
@testable import Login
import MeCore
import Router
import Session
import XCTest

/// BR-ID-06、app-bind-phone §1/§4。真实绑定执行器和会话，只用 WalletStubProtocol 与内存令牌。
/// 从六格输入进入 30411，所有确认都带弹窗当时的编号。并号请求与最初的绑定请求分别计数。
@MainActor
final class BindPhoneMergeGuardTests: App13a2TestCase {
    func testIncompleteOrUnrelated30411NeverOffersOrSendsMerge() async throws {
        let (app, page) = try openBinding()
        let source = try XCTUnwrap(app.tokens.readSession())
        let invalid = [
            #"{"merge_ticket":"orphan"}"#,
            #"{"reason":"mergeable"}"#,
            #"{"reason":"mergeable","merge_ticket":""}"#,
            #"{"reason":"mergeable","merge_ticket":12}"#,
        ]
        for (index, data) in invalid.enumerated() {
            script.fail(Self.bindWrite, 30411, data: data)
            page.editEnteredCode("12345\(index)", form: page.formGenValue)
            await waitUntil("缺少本次绑定结果") { self.binds.count > index && !page.submitting && !page.pendingBusy }
            XCTAssertNil(page.dialog)
            XCTAssertNotNil(page.notice)
        }
        await quietWindow(0.3)
        XCTAssertEqual(binds.count, invalid.count)
        XCTAssertTrue(merges.isEmpty)
        XCTAssertEqual(try app.tokens.readSession(), source)
    }

    func testOfferDoesNotSendAndCancelClearsOnlySpentCode() async throws {
        let current = try await offer()
        let page = current.page
        await quietWindow(0.3)
        XCTAssertTrue(merges.isEmpty, "弹窗本身不是授权")
        try assertUnchanged(current)
        page.cancelMerge(dialogId: current.id)
        XCTAssertNil(page.dialog)
        XCTAssertEqual(page.phone, Self.newPhone)
        XCTAssertTrue(page.code.isEmpty, "服务端已核销首次绑定的验证码")
        XCTAssertFalse(page.canSubmit)
        page.confirmMerge(dialogId: current.id)
        page.submitEnteredCode()
        await quietWindow(0.4)
        XCTAssertTrue(merges.isEmpty)
        XCTAssertEqual(binds.count, 1, "取消后不能重交已核销的码")
        XCTAssertTrue(sent(Self.smsSend).isEmpty)
        try assertUnchanged(current)
    }

    func testConfirmedTicketIsTheOnlyBodyFieldAndSuccessReplacesSourceSessionOnce() async throws {
        let current = try await offer()
        let app = current.app
        let page = current.page
        await quietWindow(0.3)
        XCTAssertTrue(merges.isEmpty)
        let held = try await confirmAndHold(current, doubleTap: true)
        defer { WalletStubProtocol.release(held, with: Self.code(30411)) }
        page.confirmMerge(dialogId: current.id)
        await quietWindow(0.3)
        try assertUnchanged(current)
        XCTAssertEqual(merges.count, 1)
        try checkRequest(current)
        script.ok(Self.meRead, MeSamples.me(account: Self.target))
        WalletStubProtocol.release(held, with: Self.code(0, Self.merged))
        await waitUntil("没有以目标账号登录、刷新资料并退出本页") {
            app.tokens.account == Self.target && app.routing.guardState.session == .phoneBound
                && !app.router.path.contains { $0.id == page.entryId }
                && self.sent(Self.meRead).contains { $0.header(HeaderNames.authorization) == "Bearer at-target" }
        }
        let saved = try XCTUnwrap(app.tokens.readSession())
        XCTAssertEqual(saved.account, Self.target)
        XCTAssertEqual(saved.access, "at-target")
        XCTAssertEqual(saved.refresh, "rt-target")
        XCTAssertEqual(saved.scope, SessionScope.full)
        XCTAssertNotNil(saved.loginEpoch)
        XCTAssertNotEqual(saved.loginEpoch, current.source.loginEpoch)
        XCTAssertNotEqual(app.client.sessionGeneration, current.generation)
        XCTAssertFalse(app.login.bind.isCurrent(page.owner))
        page.confirmMerge(dialogId: current.id)
        await quietWindow(0.3)
        XCTAssertEqual(merges.count, 1)
        XCTAssertEqual(binds.count, 1)
        XCTAssertTrue(sent(Self.smsSend).isEmpty)
        XCTAssertTrue(sent(Self.stepUpVerify).isEmpty)
        XCTAssertEqual(try app.tokens.readSession(), saved)
    }

    func testCancelledDialogCannotConfirmOrCancelNewOfferForSameNumber() async throws {
        let current = try await offer()
        let page = current.page
        page.cancelMerge(dialogId: current.id)
        let next = try await offerID(page, code: "654321", ticket: "second-ticket")
        XCTAssertNotEqual(next, current.id)
        page.confirmMerge(dialogId: current.id)
        page.cancelMerge(dialogId: current.id)
        await quietWindow(0.3)
        XCTAssertTrue(merges.isEmpty)
        XCTAssertEqual(page.dialog?.id, next)
        script.fail(Self.mergeWrite, 30411)
        page.confirmMerge(dialogId: next)
        await waitUntil("确认新票据后应收到拒绝", timeout: 2) {
            !self.merges.isEmpty && (page.notice != nil || page.toast != nil || current.app.login.toast != nil)
        }
        XCTAssertEqual(merges.count, 1)
        XCTAssertEqual(merges.first?.json as? [String: String], ["merge_ticket": "second-ticket"])
        XCTAssertNil(page.dialog, "普通 30411 不能重复弹出旧票据")
        try assertUnchanged(current)
    }

    func testExpiredTicketCannotBeConfirmedEvenBeforeNextTick() async throws {
        let current = try await offer()
        let issued = current.app.login.bind.clock()
        current.app.login.bind.clock = { issued + 300_000 }
        try await checkStalePage(current)
    }

    func testEditingNumberAndRestoringItCannotReviveOffer() async throws {
        let current = try await offer()
        let page = current.page
        page.setPhone("13600004411")
        XCTAssertNil(page.dialog)
        page.setPhone(Self.newPhone)
        try await checkStalePage(current)
    }

    func testInactiveSceneCannotAuthorizeMerge() async throws {
        let current = try await offer()
        current.app.login.scenePhaseChanged(active: false)
        try await checkStalePage(current)
    }

    func testReturningToSamePageDoesNotReviveOldDialogCallback() async throws {
        let current = try await offer()
        current.page.disappeared()
        current.page.appeared()
        try await checkStalePage(current)
    }

    func testPoppedPageCannotAuthorizeEvenIfAnotherBindPageIsOnTop() async throws {
        let current = try await offer()
        current.page.back()
        let app = current.app
        app.router.open(RouteRequest(route: RoutePolicy.bindPhone, from: .inApp))
        let destination = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(destination.route, RoutePolicy.bindPhone)
        XCTAssertNotEqual(destination.id, current.page.entryId)
        app.login.bindEntry(for: destination).controller.appeared()
        current.page.confirmMerge(dialogId: current.id)
        await quietWindow(0.4)
        XCTAssertTrue(merges.isEmpty)
        XCTAssertEqual(app.router.path.last?.id, destination.id)
        XCTAssertEqual(try app.tokens.readSession(), current.source)
    }

    func testCoveredPageCannotAuthorizeMerge() async throws {
        let current = try await offer()
        let app = current.app
        app.router.open(RouteRequest(route: "Settings", from: .inApp))
        XCTAssertEqual(app.router.path.last?.route, "Settings")
        XCTAssertTrue(current.page.alive)
        current.page.confirmMerge(dialogId: current.id)
        await quietWindow(0.4)
        XCTAssertTrue(merges.isEmpty)
        XCTAssertEqual(try app.tokens.readSession(), current.source)
    }

    func testSameAccountNewLoginCannotUseOldConfirmation() async throws {
        let current = try await offer()
        let app = current.app
        app.client.signOut()
        try app.tokens.save(access: "at-again", refresh: "rt-again", scope: "full", account: current.source.account)
        XCTAssertNotEqual(app.client.sessionGeneration, current.generation)
        try await checkStaleOwner(current)
    }

    func testChangedOwnerWithSameGenerationCannotSpendTicket() async throws {
        let current = try await offer()
        let app = current.app
        try app.tokens.save(access: "at-other", refresh: "rt-other", scope: "full", account: "other")
        XCTAssertEqual(app.client.sessionGeneration, current.generation)
        try await checkStaleOwner(current)
    }

    func testSameAccountRestrictedScopeCannotSpendTicket() async throws {
        let current = try await offer()
        let app = current.app
        try app.tokens.save(access: "at-r", refresh: "rt-r", scope: SessionScope.deletionOnly,
                            account: current.source.account, loginEpoch: current.source.loginEpoch)
        XCTAssertEqual(app.client.sessionGeneration, current.generation)
        try await checkStaleOwner(current)
    }

    func testLateMergeSuccessCannotOverwriteNewLogin() async throws {
        let current = try await offer()
        let app = current.app
        let held = try await confirmAndHold(current)
        defer { WalletStubProtocol.release(held, with: Self.code(30411)) }
        script.ok(Self.meRead, MeSamples.me(account: "other"))
        try app.switchAccount(to: "other")
        let generation = app.client.sessionGeneration
        let replacement = try XCTUnwrap(app.tokens.readSession())
        WalletStubProtocol.release(held, with: Self.code(0, Self.merged))
        await quietWindow(0.6)
        XCTAssertEqual(try app.tokens.readSession(), replacement)
        XCTAssertEqual(app.client.sessionGeneration, generation)
        XCTAssertEqual(merges.count, 1)
        XCTAssertFalse(sent(Self.meRead).contains { $0.header(HeaderNames.authorization) == "Bearer at-target" })
    }

    func testServerRejectsTicketWithoutCompletingOrReplaying() async throws {
        try await checkRejection(Self.code(30411))
    }

    func testTargetNeedsVerificationCannotOpenSourceAccountReverify() async throws {
        try await checkRejection(Self.code(10010, #"{"method":"id_number","fail_limit":3}"#))
        XCTAssertFalse(WalletStubProtocol.requests.contains { $0.path.hasPrefix("/v1/me/reverify") })
    }

    func testUnavailableTicketStoreDoesNotCompleteBinding() async throws {
        try await checkRejection(Self.code(50001))
    }

    func testSuccessWithoutTargetUserCannotInstallOrReportTargetSession() async throws {
        let missingUser = Self.merged.replacingOccurrences(of: #""user_id":"\#(Self.target)","#, with: "")
        try await checkUnusableSuccess(missingUser)
    }

    func testSessionStorageFailureCannotCompleteBinding() async throws {
        try await checkUnusableSuccess(Self.merged, failSave: true)
    }

    func testPhoneChangeCannotMergeEvenWithMergeableResponse() async throws {
        script.fail(Self.bindWrite, 30411, data: #"{"reason":"mergeable","merge_ticket":"change-ticket"}"#)
        let app = fixture()
        let (_, change) = try await readyToSubmit(app)
        await submit(change)
        await waitUntil("换号未落定") { !change.state.submitting }
        await quietWindow(0.4)
        XCTAssertEqual(binds.count, 1)
        XCTAssertEqual(binds.first?.header(HeaderNames.stepUpToken), Self.stepToken)
        XCTAssertNil(change.state.dialog)
        XCTAssertEqual(change.state.step, .step2)
        XCTAssertTrue(merges.isEmpty)
        XCTAssertEqual(app.tokens.account, Self.account)
    }
}

private extension BindPhoneMergeGuardTests {
    static let mergeWrite = "POST /v1/auth/merge"
    static let ticket = "opaque+ticket/a=b"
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
        let generation: UInt64
    }

    var merges: [WalletStubProtocol.Recorded] {
        WalletStubProtocol.requests.filter { $0.path == "/v1/auth/merge" }
    }

    func openBinding() throws -> (MeAppFixture, BindPhoneController) {
        script.ok(Self.meRead, MeSamples.me(inviter: false, phoneBound: false))
        let app = make(phoneKnown: false)
        app.login.phone.record(false, generation: app.client.sessionGeneration)
        let now = app.login.bind.clock()
        app.login.bind.clock = { now }
        app.router.open(RouteRequest(route: RoutePolicy.bindPhone, from: .inApp))
        let destination = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(destination.route, RoutePolicy.bindPhone)
        let page = app.login.bindEntry(for: destination).controller
        app.login.scenePhaseChanged(active: true)
        page.setPhone(Self.newPhone)
        return (app, page)
    }

    func offerID(_ page: BindPhoneController, code: String, ticket: String) async throws -> Int {
        let before = binds.count
        script.fail(Self.bindWrite, 30411, data: #"{"reason":"mergeable","merge_ticket":"\#(ticket)"}"#)
        page.editEnteredCode(code, form: page.formGenValue)
        await waitUntil("首次绑定没有收到 30411") { self.binds.count > before && !page.submitting && !page.pendingBusy }
        XCTAssertEqual(binds.count, before + 1)
        let dialog = try XCTUnwrap(page.dialog, "须由携带票据的 30411 弹出确认")
        XCTAssertEqual(dialog, .merge(ticket: ticket, phone: Self.newMasked, id: dialog.id))
        return dialog.id
    }

    func offer() async throws -> Offer {
        let (app, page) = try openBinding()
        let source = try XCTUnwrap(app.tokens.readSession())
        let id = try await offerID(page, code: "123456", ticket: Self.ticket)
        return Offer(app: app, page: page, id: id, source: source, generation: page.owner.request.generation)
    }

    func assertUnchanged(_ offer: Offer, file: StaticString = #filePath, line: UInt = #line) throws {
        let app = offer.app
        let session = try app.tokens.readSession()
        XCTAssertEqual(session, offer.source, file: file, line: line)
        XCTAssertEqual(app.client.sessionGeneration, offer.generation, file: file, line: line)
        XCTAssertEqual(app.login.phone.bound(generation: offer.generation), false, file: file, line: line)
        XCTAssertEqual(app.router.path.last?.id, offer.page.entryId, file: file, line: line)
        let done = app.login.texts.text(BindPhoneKeys.done)
        XCTAssertNotEqual(app.login.toast?.text, done, file: file, line: line)
        XCTAssertNotEqual(offer.page.toast?.text, done, file: file, line: line)
    }

    /// 第一个请求挂起。若出现第二个请求，直接回拒绝，避免留下未释放的请求。
    func confirmAndHold(_ offer: Offer, doubleTap: Bool = false) async throws -> Int {
        script.on(Self.mergeWrite, .hold, Self.code(30411))
        offer.page.confirmMerge(dialogId: offer.id)
        if doubleTap {
            offer.page.confirmMerge(dialogId: offer.id)
        }
        await waitUntil("并号请求没有到达假服务", timeout: 2) { self.heldId(Self.mergeWrite) != nil }
        return try XCTUnwrap(heldId(Self.mergeWrite), "点击本次【并入】应发 POST /v1/auth/merge")
    }

    func checkStalePage(_ current: Offer) async throws {
        current.page.confirmMerge(dialogId: current.id)
        await quietWindow(0.4)
        XCTAssertTrue(merges.isEmpty)
        XCTAssertEqual(binds.count, 1)
        try assertUnchanged(current)
    }

    func checkStaleOwner(_ current: Offer) async throws {
        let app = current.app
        let replacement = try XCTUnwrap(app.tokens.readSession())
        current.page.confirmMerge(dialogId: current.id)
        await quietWindow(0.4)
        XCTAssertTrue(merges.isEmpty)
        XCTAssertEqual(try app.tokens.readSession(), replacement)
    }

    func checkRequest(_ current: Offer) throws {
        let request = try XCTUnwrap(merges.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertTrue(request.query.isEmpty)
        XCTAssertEqual(request.json as? [String: String], ["merge_ticket": Self.ticket])
        XCTAssertEqual(request.header(HeaderNames.authorization), "Bearer \(current.source.access)")
        XCTAssertNil(request.header(HeaderNames.stepUpToken))
        for name in HeaderNames.signature + [HeaderNames.deviceId, HeaderNames.idempotencyKey] {
            XCTAssertFalse(try XCTUnwrap(request.header(name), name).isEmpty, name)
        }
        XCTAssertNotEqual(request.header(HeaderNames.idempotencyKey), binds.first?.header(HeaderNames.idempotencyKey))
    }

    func checkRejection(_ response: WalletStubProtocol.Reply) async throws {
        let current = try await offer()
        let held = try await confirmAndHold(current)
        WalletStubProtocol.release(held, with: response)
        await waitUntil("失败须向当前用户反馈") {
            current.page.notice != nil || current.page.toast != nil || current.app.login.toast != nil
        }
        current.page.confirmMerge(dialogId: current.id)
        await quietWindow(0.4)
        XCTAssertEqual(merges.count, 1)
        XCTAssertEqual(binds.count, 1)
        XCTAssertFalse(current.app.router.path.contains { $0.route == "Reverify" })
        try assertUnchanged(current)
    }

    /// 服务端可能已并号。允许清掉失效会话重新登录，不能报成功或自动重做。
    func checkUnusableSuccess(_ body: String, failSave: Bool = false) async throws {
        let current = try await offer()
        let app = current.app
        let held = try await confirmAndHold(current)
        app.tokens.failSaves = failSave
        WalletStubProtocol.release(held, with: Self.code(0, body))
        await waitUntil("会话未保存时应给出反馈或回到登录页") {
            current.page.notice != nil || current.page.toast != nil || app.login.toast != nil
                || app.tokens.account == nil || app.router.path.last?.route == RoutePolicy.login
        }
        await quietWindow(0.4)
        if let saved = try app.tokens.readSession() {
            XCTAssertEqual(saved, current.source)
        }
        XCTAssertNotEqual(app.routing.guardState.session, .phoneBound)
        XCTAssertNotEqual(app.login.toast?.text, app.login.texts.text(BindPhoneKeys.done))
        XCTAssertNotEqual(current.page.toast?.text, app.login.texts.text(BindPhoneKeys.done))
        XCTAssertFalse(sent(Self.meRead).contains { $0.header(HeaderNames.authorization) == "Bearer at-target" })
        XCTAssertEqual(merges.count, 1)
    }
}
