@testable import Couli
import Login
import Router
import SwiftUI
import XCTest

/// 两次登录共用 AppLogin 和 LoginService。等 B 的请求确实到达本地假服务，再交付 A 的退场回调。
@MainActor
final class LoginRouteLifetimeTests: MeTestCase {
    private let smsPath = "/v1/auth/sms-codes"
    private let loginPath = "/v1/auth/login/sms"
    private let phoneA = "13800005678"
    private let phoneB = "13900001234"
    private let success = WalletStubProtocol.Reply.envelope(
        code: 0,
        data: "{\"user_id\":\"user-a\",\"is_new_user\":false,\"tokens\":{\"access_token\":\"at-sms\","
            + "\"refresh_token\":\"rt-sms\",\"session_scope\":\"full\"}}",
        headers: [:]
    )

    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaultsPendingBackend().delete()
    }

    override func tearDown() {
        UserDefaultsPendingBackend().delete()
        super.tearDown()
    }

    private enum LateEvent {
        case close
        case back
        case disappear
    }

    /// A 从验证码页返回时走系统导航的 backToPhone；手机号页关闭走 closeOrBack。
    private func deliver(_ event: LateEvent, to old: LoginViewModel) {
        switch event {
        case .close: old.closeOrBack()
        case .back: old.backToPhone()
        case .disappear: old.disappeared()
        }
    }

    private func requestCode(_ model: LoginViewModel, phone: String) {
        model.setPhone(phone)
        model.toggleAgreement()
        model.requestCode()
    }

    private func enterCodeStep(_ model: LoginViewModel, phone: String) async {
        requestCode(model, phone: phone)
        await waitUntil("发码后没有进入验证码页") { !model.sending }
        XCTAssertEqual(model.step, .code)
    }

    private func heldRequest(_ path: String) async throws -> Int {
        func held() -> WalletStubProtocol.Recorded? {
            requests("POST", path).first { WalletStubProtocol.heldIds.contains($0.id) }
        }
        await waitUntil("假服务未挂起 \(path)") { held() != nil }
        let request = try XCTUnwrap(held())
        XCTAssertEqual(request.json["phone"] as? String, phoneB)
        return request.id
    }

    private func startHeldLogin(_ model: LoginViewModel) async throws -> Int {
        await enterCodeStep(model, phone: phoneB)
        script.on("POST " + loginPath, .hold)
        model.setCode("123456")
        model.submit()
        let request = try await heldRequest(loginPath)
        XCTAssertTrue(model.submitting)
        return request
    }

    private func openLedgerLogin(_ fixture: MeAppFixture) -> LoginViewModel {
        let decision = fixture.router.open(RouteRequest(route: "Ledger", from: .inApp))
        XCTAssertEqual(decision.kind, .requireLogin)
        XCTAssertEqual(fixture.router.path.map(\.route), [RoutePolicy.login])
        XCTAssertEqual(fixture.router.pendingRouteName, "Ledger")
        return LoginViewModel(config: fixture.login.pageConfig(restricted: false))
    }

    private func replaceLogin(_ fixture: MeAppFixture, event: LateEvent) async throws
        -> (old: LoginViewModel, current: LoginViewModel) {
        let router = fixture.router
        XCTAssertEqual(router.open(RouteRequest(route: "OrderList", from: .inApp)).kind, .requireLogin)
        let cover = router.presentedLogin
        let first = try XCTUnwrap(cover.wrappedValue)
        let old = LoginViewModel(config: fixture.login.pageConfig(restricted: false))
        if event == .back {
            await enterCodeStep(old, phone: phoneA)
        }

        // 先让 RouterLoginHost 同步收到 A 真正出栈的通知。此时 A 的视图还在退场动画里。
        cover.wrappedValue = nil
        XCTAssertTrue(router.path.isEmpty)
        let current = openLedgerLogin(fixture)
        let second = try XCTUnwrap(router.path.last)
        XCTAssertNotEqual(first.id, second.id)
        cover.wrappedValue = nil
        XCTAssertEqual(router.path, [second], "旧 fullScreenCover 的迟到写回不能关掉 B")
        return (old, current)
    }

    private func checkSendSurvives(_ event: LateEvent) async throws {
        let fixture = make(account: nil)
        let (old, current) = try await replaceLogin(fixture, event: event)
        let page = try XCTUnwrap(fixture.router.path.last)
        defer {
            old.disappeared()
            current.disappeared()
        }
        script.on("POST " + smsPath, .hold)
        requestCode(current, phone: phoneB)
        let request = try await heldRequest(smsPath)
        XCTAssertTrue(current.sending)
        deliver(event, to: old)
        XCTAssertEqual(fixture.router.path, [page])
        WalletStubProtocol.release(request, with: rateLimitWaitSentReply())
        await waitUntil("B 的发码未结算") { !current.sending }

        XCTAssertEqual(current.step, .code, "A 的退场不能作废 B 的发码")
        XCTAssertEqual(current.phoneText, phoneB)
        XCTAssertGreaterThan(current.resendCountdown, 0)
        XCTAssertEqual(requests("POST", smsPath).filter { $0.json["phone"] as? String == phoneB }.count, 1)
        XCTAssertEqual(fixture.router.path, [page])
        XCTAssertEqual(fixture.router.pendingRouteName, "Ledger")
        current.backToPhone()
        XCTAssertEqual(current.step, .phone)
        current.closeOrBack()
        XCTAssertTrue(fixture.router.path.isEmpty, "B 自己仍能正常关闭")
        XCTAssertEqual(fixture.router.tabRoot.route, RoutePolicy.home, "取消不能执行来源动作")
    }

    private func checkLoginSurvives(_ event: LateEvent) async throws {
        let fixture = make(account: nil)
        let (old, current) = try await replaceLogin(fixture, event: event)
        let page = try XCTUnwrap(fixture.router.path.last)
        defer {
            old.disappeared()
            current.disappeared()
        }
        let request = try await startHeldLogin(current)
        deliver(event, to: old)
        XCTAssertEqual(fixture.router.path, [page])
        XCTAssertEqual(fixture.router.pendingRouteName, "Ledger")
        WalletStubProtocol.release(request, with: success)
        await waitUntil("B 的登录未结算") { !current.submitting }

        XCTAssertEqual(fixture.login.account, "user-a", "A 的退场不能作废 B 的登录")
        XCTAssertEqual(fixture.login.service.commitMark, 1)
        XCTAssertEqual(requests("POST", loginPath).count, 1)
        XCTAssertEqual(fixture.router.path.map(\.route), ["Ledger"])
        XCTAssertEqual(fixture.router.tabRoot.route, RoutePolicy.home)
        XCTAssertFalse(fixture.router.hasPendingAction)
        let restored = fixture.router.path
        fixture.routing.launchConditionsChanged()
        XCTAssertEqual(fixture.router.path, restored, "再次协调不重复打开流水")
    }

    func testLateCloseCannotCancelNewCodeRequest() async throws {
        try await checkSendSurvives(.close)
    }

    func testLateCodeBackCannotCancelNewCodeRequest() async throws {
        try await checkSendSurvives(.back)
    }

    func testLateDisappearCannotCancelNewCodeRequest() async throws {
        try await checkSendSurvives(.disappear)
    }

    func testLateCloseCannotCancelNewLogin() async throws {
        try await checkLoginSurvives(.close)
    }

    func testLateCodeBackCannotCancelNewLogin() async throws {
        try await checkLoginSurvives(.back)
    }

    func testLateDisappearCannotCancelNewLogin() async throws {
        try await checkLoginSurvives(.disappear)
    }

    func testOldCloseCannotOrphanAnAgreementAboveRestrictedLogin() throws {
        let fixture = make(account: nil)
        let router = fixture.router
        let old = openLedgerLogin(fixture)
        let first = try XCTUnwrap(router.path.last)
        fixture.routing.on10405(minSupported: "99.0.0")
        XCTAssertEqual(router.path.map(\.route), [RoutePolicy.forceUpdate])
        let force = try XCTUnwrap(router.path.first)
        XCTAssertFalse(router.hasPendingAction, "强更时不能恢复普通流水待办")

        router.openFromForceUpdatePage(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let second = try XCTUnwrap(router.path.last)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertTrue(second.fromForceUpdatePage)
        let current = LoginViewModel(config: fixture.login.pageConfig(restricted: true))
        current.config.onAgreement(LoginViewModel.privacyType)
        let document = try XCTUnwrap(router.path.last)
        XCTAssertEqual(document.route, "Agreement")
        XCTAssertTrue(document.fromForceUpdatePage)

        old.closeOrBack()
        XCTAssertEqual(router.path, [force, second, document], "旧回调不能抽掉协议下面的受限登录")
        router.close(document)
        XCTAssertEqual(router.path, [force, second])
        current.closeOrBack()
        XCTAssertEqual(router.path, [force])
        XCTAssertFalse(router.hasPendingAction)
    }

    /// 对照：当前登录真正离栈时，不能等退场动画结束才取消它的登录请求。
    func testRemovingCurrentLoginInvalidatesRequestBeforeDisappear() async throws {
        let fixture = make(account: nil)
        let current = openLedgerLogin(fixture)
        defer { current.disappeared() }
        let request = try await startHeldLogin(current)
        fixture.router.presentedLogin.wrappedValue = nil
        WalletStubProtocol.release(request, with: success)
        await waitUntil("出栈后的请求未结算") { !current.submitting }
        XCTAssertNil(fixture.login.account)
        XCTAssertEqual(fixture.login.service.commitMark, 0)
        XCTAssertTrue(fixture.router.path.isEmpty)
        XCTAssertEqual(fixture.router.pendingRouteName, "Ledger")
    }

    /// 对照：当前验证码页返回必须作废自己的提交，登录模态和待办仍在。
    func testCurrentCodeBackStillCancelsOwnLogin() async throws {
        let fixture = make(account: nil)
        let current = openLedgerLogin(fixture)
        defer { current.disappeared() }
        let page = try XCTUnwrap(fixture.router.path.last)
        let request = try await startHeldLogin(current)
        current.backToPhone()
        WalletStubProtocol.release(request, with: success)
        await waitUntil("返回后的请求未结算") { !current.submitting }
        XCTAssertEqual(current.step, .phone)
        XCTAssertTrue(current.codeText.isEmpty)
        XCTAssertNil(fixture.login.account)
        XCTAssertEqual(fixture.router.path, [page])
        XCTAssertEqual(fixture.router.pendingRouteName, "Ledger")
    }
}
