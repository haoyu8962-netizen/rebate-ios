@testable import Couli
import Foundation
import Login
import MeCore
import Router
import Trade
import XCTest

/// BR-INV-03、06、07。通过生产的 LoginService、ApiClient、AppLogin、AppMe 与 Router 驱动注册流程。
final class RegistrationInviteTests: MeTestCase {
    private let validCode = "K7M2QX"

    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaultsPendingBackend().delete()
    }

    override func tearDown() {
        UserDefaultsPendingBackend().delete()
        super.tearDown()
    }

    private func profile(account: String = "user-a", eligible: Bool = true,
                         deadline: String = "2099-10-12T10:00:00+08:00") throws -> String {
        let body = Data(MeSamples.me(account: account, inviter: false).utf8)
        var me = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        me["invite_backfill"] = ["eligible": eligible, "deadline_at": deadline] as [String: Any]
        return try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: me), encoding: .utf8))
    }

    private func signIn(_ fixture: MeAppFixture, new: Bool = true, failure: Int? = nil, bound: Bool = false,
                        restricted: Bool = false, purchase: Bool = false) async throws {
        var result = ""
        if let failure {
            fixture.login.pendingInvite.set(validCode)
            result = #","invite_bind":{"result":"failed","code":\#(failure)}"#
        } else if bound {
            fixture.login.pendingInvite.set(validCode)
            result = #","invite_bind":{"result":"bound","code":null}"#
        }
        let data = #"{"user_id":"user-a","is_new_user":\#(new),"#
            + #""tokens":{"access_token":"a","refresh_token":"b","session_scope":"full"}\#(result)}"#
        script.on("POST /v1/auth/login/sms", .envelope(code: 0, data: data, headers: ["Retry-After": "36"]))
        if purchase {
            XCTAssertTrue(fixture.router.registerAction(PurchasePendingKeys.action, params: ["kind": "login"]))
            fixture.router.open(RouteRequest(route: "Login", from: .inApp))
        } else {
            fixture.router.open(RouteRequest(route: "OrderList", from: .inApp))
        }
        XCTAssertEqual(fixture.router.path.last?.route, RoutePolicy.login)
        let outcome = await fixture.login.service.login(
            phone: "13800138000", code: "123456", consentAtMillis: 100, invite: "", restricted: restricted
        )
        XCTAssertEqual(outcome.stateRaw, LoginOutcome.loggedIn)
        await settle()
    }

    private func checkNoWrite(_ fixture: MeAppFixture) {
        XCTAssertTrue(requests("POST", "/v1/me/inviter").isEmpty)
        XCTAssertFalse(fixture.router.path.contains { $0.route == "Login" })
    }

    func testEligibleNewPhoneUserSkipsAndReturnsToOrders() async throws {
        script.ok("GET /v1/me", try profile())
        let fixture = make(account: nil)
        try await signIn(fixture)
        await waitUntil("符合补填条件") { fixture.router.path.last?.route == "InviteBackfill" }
        let page = try XCTUnwrap(fixture.router.path.last)
        XCTAssertEqual(page.params, ["source": .string("login")])
        XCTAssertEqual(fixture.me.registrationInvite?.page, page.id)
        XCTAssertTrue(fixture.router.pendingHeld)
        XCTAssertTrue(fixture.router.hasPendingAction)
        XCTAssertNotEqual(fixture.router.tabRoot.route, "OrderList")
        XCTAssertTrue(fixture.me.close(page: page.id))
        await waitUntil("跳过后应恢复") { fixture.router.tabRoot.route == "OrderList" }
        XCTAssertNil(fixture.me.registrationInvite)
        XCTAssertFalse(fixture.router.pendingHeld)
        XCTAssertFalse(fixture.router.hasPendingAction)
        checkNoWrite(fixture)
    }

    func testFailedCodeExplainedInPageAndNotResubmitted() async throws {
        script.ok("GET /v1/me", try profile())
        let fixture = make(account: nil)
        try await signIn(fixture, failure: 30401)
        await waitUntil("资格通过") { fixture.me.registrationInvite?.page != nil }
        XCTAssertEqual(fixture.me.registrationInvite?.message, "刚才的邀请码未生效：邀请码无效")
        XCTAssertNil(fixture.login.pendingInvite.peek())
        XCTAssertNil(fixture.me.registrationInvite?.code)
        XCTAssertEqual(requests("POST", "/v1/auth/login/sms").first?.json["invite_code"] as? String, validCode)
        fixture.router.path.removeLast()
        await waitUntil("返回后应恢复") { fixture.router.tabRoot.route == "OrderList" }
        checkNoWrite(fixture)
    }

    func testRetryAfterOnLoginSuccessIsAppliedOnlyToInviteBinding() async throws {
        script.ok("GET /v1/me", try profile())
        let fixture = make(account: nil)
        try await signIn(fixture, failure: 42901)
        await waitUntil("限流也可编辑") { fixture.me.registrationInvite?.page != nil }
        XCTAssertTrue(fixture.login.loggedIn)
        XCTAssertGreaterThan(fixture.me.inviteBindGate.remainingMillis, 30000)
        XCTAssertLessThanOrEqual(fixture.me.inviteBindGate.remainingMillis, 36000)
        let result = await fixture.me.bindInviter(validCode, key: "k", owner: fixture.me.currentIdentity)
        if case .failure = result {} else {
            XCTFail("限流不应提交")
        }
        checkNoWrite(fixture)
    }

    func testIneligibleOrExpiredOrAnotherUserNeverGetsGuide() async throws {
        for data in try [
            profile(eligible: false),
            profile(account: "not-current"),
            profile(deadline: "2000-01-01T00:00:00Z"),
        ] {
            script.ok("GET /v1/me", data)
            let fixture = make(account: nil)
            try await signIn(fixture, failure: 30403)
            await waitUntil("不补填时恢复") { fixture.router.tabRoot.route == "OrderList" }
            XCTAssertNil(fixture.me.registrationInvite)
            XCTAssertEqual(fixture.login.toast?.text, "刚才的邀请码未生效：不能绑定该邀请人")
            XCTAssertFalse(fixture.router.pendingHeld)
            checkNoWrite(fixture)
        }
    }

    func testPurchaseDoesNotWaitForProfileOrShowExtraStep() async throws {
        script.on("GET /v1/me", .hold)
        let fixture = make(account: nil)
        try await signIn(fixture, purchase: true)
        XCTAssertTrue(fixture.login.loggedIn)
        XCTAssertFalse(fixture.router.pendingHeld)
        XCTAssertNil(fixture.me.registrationInvite)
        XCTAssertNotNil(fixture.router.pendingAction(PurchasePendingKeys.action))
        checkNoWrite(fixture)
    }

    func testOldAccountOrBoundOrRestrictedDoesNotShowGuide() async throws {
        script.ok("GET /v1/me", try profile())
        for variant in 0..<3 {
            let fixture = make(account: nil)
            try await signIn(fixture, new: variant != 0, bound: variant == 1, restricted: variant == 2)
            XCTAssertNil(fixture.me.registrationInvite)
            XCTAssertFalse(fixture.router.pendingHeld)
            checkNoWrite(fixture)
        }
    }

    func testDisabledProgramOnlyShowsReasonAndNeverRequestsEligibility() async throws {
        let fixture = make(account: nil)
        try await signIn(fixture, failure: 30408)
        XCTAssertFalse(fixture.router.pendingHeld)
        XCTAssertNil(fixture.me.registrationInvite)
        XCTAssertEqual(fixture.login.toast?.text, "刚才的邀请码未生效：邀请活动暂停")
        checkNoWrite(fixture)
    }
}

extension RegistrationInviteTests {
    func testSlowProfileFallsBackOnceAndLateReplyCannotInterrupt() async throws {
        script.on("GET /v1/me", .hold)
        let fixture = make(account: nil)
        try await signIn(fixture, failure: 30401)
        await waitUntil("等待资格查询") { !requests("GET", "/v1/me").isEmpty }
        let id = try XCTUnwrap(requests("GET", "/v1/me").first?.id)
        XCTAssertTrue(fixture.router.pendingHeld)
        await waitUntil("不可一直阻塞登录", timeout: 9) { fixture.router.tabRoot.route == "OrderList" }
        XCTAssertFalse(fixture.router.pendingHeld)
        XCTAssertNil(fixture.me.registrationInvite)
        XCTAssertEqual(fixture.login.toast?.text, "刚才的邀请码未生效：邀请码无效")
        WalletStubProtocol.release(id, with: .envelope(code: 0, data: try profile(), headers: [:]))
        await settle()
        XCTAssertTrue(fixture.router.path.isEmpty)
        XCTAssertNil(fixture.me.registrationInvite)
        checkNoWrite(fixture)
    }

    func testLogoutWhileCheckingNeverShowsInvitationToGuest() async throws {
        script.on("GET /v1/me", .hold)
        let fixture = make(account: nil)
        try await signIn(fixture)
        await waitUntil("等待资格查询") { !requests("GET", "/v1/me").isEmpty }
        let id = try XCTUnwrap(requests("GET", "/v1/me").first?.id)
        XCTAssertTrue(fixture.router.pendingHeld)
        fixture.client.signOut()
        fixture.me.syncIdentity()
        fixture.routing.sessionStateChanged(resumePending: false)
        WalletStubProtocol.release(id, with: .envelope(code: 0, data: try profile(), headers: [:]))
        await settle()
        XCTAssertNil(fixture.me.registrationInvite)
        XCTAssertFalse(fixture.router.pendingHeld)
        XCTAssertFalse(fixture.login.loggedIn)
        XCTAssertFalse(fixture.router.path.contains { $0.route == "InviteBackfill" })
        XCTAssertTrue(fixture.me.invitePrefills.isEmpty)
        XCTAssertTrue(requests("POST", "/v1/me/inviter").isEmpty)
    }

    func testPurchaseDoesNotPresentThirdPartyBindGuide() {
        let fixture = make(phoneKnown: false)
        let generation = fixture.client.sessionGeneration
        XCTAssertTrue(fixture.router.registerAction(PurchasePendingKeys.action, params: ["kind": "login"]))
        fixture.router.holdPending(session: generation)
        fixture.login.host.presentBindGuide(session: generation, provider: "apple")
        XCTAssertNil(fixture.login.bindGuide)
        XCTAssertNil(fixture.me.registrationInvite)
        XCTAssertFalse(fixture.router.pendingHeld)
        XCTAssertNotNil(fixture.router.pendingAction(PurchasePendingKeys.action))
    }
}

extension RegistrationInviteTests {
    func testConfigDisablesBindGuideAndReleasesPendingHold() async {
        script.ok("GET /v1/config", #"{"kf":{},"invite":{"bind_phone_guide":false}}"#)
        let fixture = make(phoneKnown: false)
        await fixture.loadConfig()
        let generation = fixture.client.sessionGeneration
        fixture.router.holdPending(session: generation)
        fixture.login.host.presentBindGuide(session: generation, provider: "apple")
        XCTAssertFalse(fixture.login.bindGuideEnabled)
        XCTAssertNil(fixture.login.bindGuide)
        XCTAssertFalse(fixture.router.pendingHeld)
        XCTAssertFalse(fixture.router.path.contains { $0.route == RoutePolicy.bindPhone })
    }

    func testOlderSessionCannotReplaceNewGuide() throws {
        let fixture = make(phoneKnown: false)
        let generation = fixture.client.sessionGeneration
        fixture.login.host.presentBindGuide(session: generation, provider: "apple")
        let current = try XCTUnwrap(fixture.login.bindGuide)
        fixture.login.host.presentBindGuide(session: generation &+ 1, provider: "wechat")
        fixture.login.goBindPhone(current.id + 1)
        XCTAssertEqual(fixture.login.bindGuide, current)
        fixture.login.goBindPhone(current.id)
        let route = try XCTUnwrap(fixture.router.path.last)
        XCTAssertEqual(route.route, RoutePolicy.bindPhone)
        XCTAssertEqual(fixture.login.guidedBinding, route.id)
        fixture.router.close(route)
        XCTAssertNil(fixture.login.guidedBinding)
    }
}
