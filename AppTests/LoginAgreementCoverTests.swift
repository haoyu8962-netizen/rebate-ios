@testable import Couli
import Foundation
import Login
import Router
import XCTest

/// 普通登录页已被协议或帮助盖住时，迟到或重复的回调不能再压一个页面。强更页进入的受限登录不在这里。
@MainActor
final class LoginAgreementCoverTests: MeTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaultsPendingBackend().delete()
    }

    override func tearDown() {
        UserDefaultsPendingBackend().delete()
        super.tearDown()
    }

    private func openLogin(_ fixture: MeAppFixture) throws -> (page: RouteDestination, config: LoginPageConfig) {
        fixture.router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let page = try XCTUnwrap(fixture.router.path.last)
        XCTAssertEqual(page.route, RoutePolicy.login, "前提：登录页已打开")
        return (page, fixture.login.pageConfig(restricted: false, loginID: page.id))
    }

    /// 协议连点两下，或接着点另一份协议，都只留第一次打开的那一页；返回登录页后仍能再打开。
    func testAgreementCallbackAddsNothingWhileAnAgreementCoversLogin() throws {
        let fixture = make(account: nil)
        let router = fixture.router
        let (page, config) = try openLogin(fixture)
        config.onAgreement(LoginViewModel.privacyType)
        let opened = router.path
        XCTAssertEqual(opened.map(\.route), [RoutePolicy.login, "Agreement"], "前提：第一次已打开")
        XCTAssertEqual(opened.last?.params, ["type": .string(LoginViewModel.privacyType)])

        config.onAgreement(LoginViewModel.privacyType)
        XCTAssertEqual(router.path, opened, "同一份协议")
        router.path = opened
        config.onAgreement(LoginViewModel.agreementType)
        XCTAssertEqual(router.path, opened, "另一份协议")

        router.path = [page]
        config.onAgreement(LoginViewModel.agreementType)
        XCTAssertEqual(router.path.map(\.route), [RoutePolicy.login, "Agreement"], "返回后仍能打开")
        XCTAssertEqual(router.path.first, page)
        XCTAssertEqual(router.path.last?.params, ["type": .string(LoginViewModel.agreementType)])
    }

    func testAgreementCallbackAddsNothingWhileHelpCoversLogin() throws {
        let fixture = make(account: nil)
        let router = fixture.router
        let (_, config) = try openLogin(fixture)
        config.onHelp()
        let opened = router.path
        XCTAssertEqual(opened.map(\.route), [RoutePolicy.login, "Help"], "前提：帮助已盖住登录页")

        config.onAgreement(LoginViewModel.privacyType)
        XCTAssertEqual(router.path, opened)
    }

    /// 对照：生产接线的客服只给半屏，不往导航栈压页面，重复调用也一样。
    func testCustomerServiceNeverPushesAPage() async throws {
        let fixture = make(account: nil)
        await fixture.loadConfig()
        fixture.system.wechat = "no"
        let router = fixture.router
        let (page, config) = try openLogin(fixture)

        config.onCustomerService()
        config.onCustomerService()
        XCTAssertEqual(fixture.me.cs.sheet?.fromRoute, RoutePolicy.login, "前提：走的是统一客服出口")
        XCTAssertEqual(router.path, [page])

        config.onAgreement(LoginViewModel.privacyType)
        let covered = router.path
        config.onCustomerService()
        XCTAssertEqual(router.path, covered)
    }
}
