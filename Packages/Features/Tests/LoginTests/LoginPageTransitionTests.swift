import Foundation
@testable import Login
import Router
import XCTest

/// 导航切换允许新页面先建好，上一页的 onDisappear 随后才到。二者不能同时拥有同一次登录。
@MainActor
final class LoginPageTransitionTests: XCTestCase {
    private let phone = "13800138000"

    private func start() -> OAuthHarness {
        LoginStubProtocol.install { _ in failReply(50305) }
        let env = OAuthHarness()
        env.guestOpens("OrderList")
        return env
    }

    private func view(_ env: OAuthHarness) -> LoginViewModel {
        LoginViewModel(config: LoginPageConfig(service: env.service, texts: KeyTexts()))
    }

    func testPreviousPageDisappearsBetweenConstructionAndAppearance() {
        let env = start()
        let old = view(env)
        old.appeared()
        old.setPhone(phone)
        let current = view(env)
        old.disappeared()
        current.appeared()
        current.setPhone(phone)
        XCTAssertEqual(current.phoneText, phone)
        XCTAssertTrue(current.acceptingInput)
        XCTAssertFalse(old.acceptingInput)
        current.disappeared()
    }

    func testLateDisappearanceDoesNotBreakPhoneOrAgreementOnNewPage() {
        let env = start()
        let old = view(env)
        old.appeared()
        let current = view(env)
        current.appeared()
        let owner = env.service.attemptOwner
        old.disappeared()
        XCTAssertTrue(owner.isValid)
        current.toggleAgreement()
        current.setPhone(phone)
        XCTAssertEqual(current.phoneText, phone)
        XCTAssertTrue(current.agreed)
        current.disappeared()
    }

    func testOldPageReappearanceAfterReplacementCannotClaimCurrentAttempt() {
        let env = start()
        let old = view(env)
        old.appeared()
        old.disappeared()
        let current = view(env)
        current.appeared()
        current.setPhone(phone)
        let owner = env.service.attemptOwner
        old.appeared()
        old.setPhone("13900000000")
        old.disappeared()
        XCTAssertTrue(owner.isValid)
        XCTAssertTrue(old.phoneText.isEmpty)
        XCTAssertFalse(old.acceptingInput)
        XCTAssertTrue(current.acceptingInput)
        current.disappeared()
    }

    func testRouteRemovalWhileShowingPolicyDoesNotRestoreTheOldPage() {
        let env = start()
        let page = view(env)
        page.appeared()
        page.disappeared()
        env.router.removeRoute(RoutePolicy.login)
        page.appeared()
        page.setPhone(phone)
        XCTAssertFalse(page.acceptingInput)
        XCTAssertTrue(page.phoneText.isEmpty)
        page.disappeared()
    }

    func testReturningFromPolicyToSamePagePreservesPhoneAndAllowsEditing() {
        let env = start()
        let page = view(env)
        page.appeared()
        page.setPhone(phone)
        let first = env.service.attemptOwner
        page.disappeared()
        XCTAssertFalse(first.isValid)
        page.appeared()
        XCTAssertEqual(page.phoneText, phone)
        page.setPhone("13900000000")
        XCTAssertEqual(page.phoneText, "13900000000")
        page.disappeared()
    }
}
