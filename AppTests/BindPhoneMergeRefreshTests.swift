@testable import Couli
import CouliNetwork
@testable import Login
import MeCore
import Router
import Session
import XCTest

/// 并号收到 10002 后刷新断连：服务端已拒绝这次并号，刷新也没有被拒。App 要留在原页面和原会话，不能跳登录。
/// 刷新被拒（10404）与响应丢失见 BindPhoneMergeRecoveryTests。
@MainActor
final class BindPhoneMergeRefreshTests: App13a2TestCase {
    func testTransientRefreshFailureKeepsUserOnBindPage() async throws {
        let mergeWrite = "POST /v1/auth/merge"
        let refresh = "POST /v1/auth/refresh"
        script.ok(Self.meRead, MeSamples.me(inviter: false, phoneBound: false))
        script.fail(Self.bindWrite, 30411, data: #"{"reason":"mergeable","merge_ticket":"ticket-demo"}"#)
        script.fail(mergeWrite, 10002)
        script.on(refresh, .disconnect)
        let app = make(phoneKnown: false)
        app.login.phone.record(false, generation: app.client.sessionGeneration)
        app.router.open(RouteRequest(route: RoutePolicy.bindPhone, from: .inApp))
        let destination = try XCTUnwrap(app.router.path.last)
        let page = app.login.bindEntry(for: destination).controller
        app.login.scenePhaseChanged(active: true)
        page.setPhone(Self.newPhone)
        page.sendCode()
        await waitUntil("真实发码后应进入验证码步") { page.showingCode && !page.sending }
        let source = try XCTUnwrap(app.tokens.readSession())
        page.editEnteredCode("123456", form: page.formGenValue)
        await waitUntil("没有弹出并号确认") { page.dialog != nil && !page.submitting }

        try page.confirmMerge(dialogId: XCTUnwrap(page.dialog?.id))
        await waitUntil("并号没有落定") { !self.sent(refresh).isEmpty && !page.submitting }
        await quietWindow(0.3)
        let session = try app.tokens.readSession()
        XCTAssertEqual(session, source, "刷新暂时失败不能清会话")
        XCTAssertEqual(app.client.isolatedSessionScope, SessionScope.full)
        XCTAssertEqual(app.router.path.last?.id, page.entryId, "应留在原绑定页")
        XCTAssertFalse(app.router.path.contains { $0.route == RoutePolicy.login })
        XCTAssertNotNil(page.notice, "须有反馈")
        XCTAssertEqual(sent(mergeWrite).count, 1, "刷新没有成功，不能重放并号")
    }
}
