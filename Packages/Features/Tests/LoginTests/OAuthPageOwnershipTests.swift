import CouliNetwork
import Foundation
@testable import Login
import Router
import XCTest

/// 本机登录服务和挂起的第三方适配器。离页、取消勾选或切换尝试后，旧点击不能在新的归属下发起授权。
@MainActor
final class OAuthPageOwnershipTests: XCTestCase {
    private func page(_ env: OAuthHarness) -> LoginViewModel {
        env.guestOpens("OrderList")
        let config = LoginPageConfig(service: env.service, texts: KeyTexts())
        config.oauth = env.oauth
        let model = LoginViewModel(config: config)
        model.appeared()
        model.toggleAgreement()
        return model
    }

    private func beforeStart(_ action: (LoginViewModel, OAuthHarness) -> Void) async {
        LoginStubProtocol.install { _ in failReply(50305) }
        let env = OAuthHarness()
        let model = page(env)
        model.startOAuth(OAuthProvider.apple)
        XCTAssertEqual(model.oauthProvider, OAuthProvider.apple)
        action(model, env)
        await waitUntil { model.oauthProvider == nil }
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.attempts).isEmpty)
        XCTAssertTrue(env.apple.nonces.isEmpty)
        XCTAssertNil(model.toast)
        XCTAssertNil(env.tokens.scope)
        model.disappeared()
    }

    func testCloseBeforeTaskStarts() async {
        await beforeStart { model, _ in model.disappeared() }
    }

    func testReopenBeforeTaskStarts() async {
        await beforeStart { model, _ in
            model.disappeared()
            model.appeared()
        }
    }

    func testPopWithoutWaitingForDisappearAnimation() async {
        await beforeStart { _, env in env.router.removeRoute(RoutePolicy.login) }
    }

    func testChangeNumberBeforeTaskStarts() async {
        await beforeStart { model, _ in model.setPhone("1") }
    }

    func testWithdrawAgreementBeforeTaskStarts() async {
        await beforeStart { model, _ in model.toggleAgreement() }
    }

    func testCheckingAgainDoesNotReviveOldTapAtSameTime() async {
        await beforeStart { model, _ in
            model.toggleAgreement()
            model.toggleAgreement()
            XCTAssertTrue(model.agreed)
        }
    }

    func testOwnershipChangesBeforeSDKCanStart() async {
        let env = OAuthHarness()
        let original = env.oauth.ownership
        var changed = false
        env.oauth.ownership = {
            let current = original()
            return changed ? RequestOwnership(account: nil, generation: current.generation, epoch: current.epoch + 1)
                : current
        }
        LoginStubProtocol.install { _ in .hold("attempt") }
        let model = page(env)
        env.oauth.timeoutMillis = 1500
        env.apple.resumesOnAbort = true
        model.startOAuth(OAuthProvider.apple)
        await waitUntil { LoginStubProtocol.isHeld("attempt") }
        changed = true
        LoginStubProtocol.release("attempt", with: okReply(attemptData))
        await waitUntil { model.oauthProvider == nil }
        XCTAssertTrue(env.apple.nonces.isEmpty)
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.apple).isEmpty)
        XCTAssertNil(model.toast)
        model.disappeared()
    }

    func testFreshTapAfterSameTimeRecheckIsNotCancelledByOldTask() async {
        LoginStubProtocol.install { _ in okReply(attemptData) }
        let env = OAuthHarness()
        let model = page(env)
        model.startOAuth(OAuthProvider.apple)
        model.toggleAgreement()
        model.toggleAgreement()
        model.startOAuth(OAuthProvider.wechat)
        await env.waitAuthorizing(env.wechat)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.attempts).count, 1)
        XCTAssertTrue(env.apple.nonces.isEmpty)
        XCTAssertEqual(model.oauthProvider, OAuthProvider.wechat)
        env.wechat.complete(.cancelled)
        await waitUntil { model.oauthProvider == nil }
        XCTAssertNil(model.toast)
        XCTAssertNil(env.tokens.scope)
        model.disappeared()
    }

    func testWithdrawWhileWaitingForSDK() async {
        LoginStubProtocol.install { request in
            request.path == Paths.attempts ? okReply(attemptData) : failReply(50305)
        }
        let env = OAuthHarness()
        let model = page(env)
        model.startOAuth(OAuthProvider.wechat)
        await env.waitAuthorizing(env.wechat)
        model.toggleAgreement()
        XCTAssertFalse(model.agreed)
        XCTAssertEqual(env.wechat.aborts, 1)
        env.wechat.complete(.credential(.wechat(code: "local-sample")))
        await waitUntil { model.oauthProvider == nil }
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.wechat).isEmpty)
        XCTAssertEqual(env.oauth.submittedCount, 0)
        XCTAssertNil(model.toast)
        XCTAssertNil(env.tokens.scope)
        model.disappeared()
    }

    func testTapAfterRouterPopCannotClaimNextOwnersAttempt() async {
        LoginStubProtocol.install { _ in failReply(50305) }
        let env = OAuthHarness()
        let old = page(env)
        env.router.removeRoute(RoutePolicy.login)
        let current = page(env)
        let owner = env.service.attemptOwner
        old.startOAuth(OAuthProvider.apple)
        await waitUntil { old.oauthProvider == nil }
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.attempts).isEmpty)
        XCTAssertNil(old.toast)
        XCTAssertTrue(owner.isValid)
        current.disappeared()
        old.disappeared()
    }

    func testOldViewCleanupDoesNotAbortNextAuthorization() async {
        LoginStubProtocol.install { _ in okReply(attemptData) }
        let env = OAuthHarness()
        let old = page(env)
        env.router.removeRoute(RoutePolicy.login)
        let current = page(env)
        current.startOAuth(OAuthProvider.wechat)
        await env.waitAuthorizing(env.wechat)
        let owner = env.service.attemptOwner
        old.disappeared()
        old.disappeared()
        XCTAssertTrue(owner.isValid)
        XCTAssertEqual(env.wechat.aborts, 0)
        XCTAssertEqual(current.oauthProvider, OAuthProvider.wechat)
        env.wechat.complete(.cancelled)
        await waitUntil { current.oauthProvider == nil }
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.attempts).count, 1)
        current.disappeared()
    }
}
