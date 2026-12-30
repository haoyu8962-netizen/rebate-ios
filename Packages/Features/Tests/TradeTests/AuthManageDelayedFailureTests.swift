import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// BR-ID-17、BR-ID-18，app-auth-manage.md §2、§6。提交过凭证之后的失败在后台到达：切后台不算离开本页，
/// 回到仍在栈顶的同一账号页面时按真实原因提示一次。离页、被覆盖、换号都不补。30104 本身见 AuthLaunchPermitManageTests。
@MainActor
final class AuthManageDelayedFailureTests: XCTestCase {
    private struct Failure {
        let why: String
        let result: ApiResult
        let key: String
    }

    private enum Exit: CaseIterable {
        case leave
        case cover
        case switchOwner
    }

    private static let transport = Failure(
        why: "没有拿到结果",
        result: .transportFailure(kind: "timeout", httpStatus: nil, idempotencyKey: nil, pendingKeyUnknown: false),
        key: AuthManageController.networkKey
    )
    /// 前台收到 30104 后重新取授权地址，这一步的失败。
    private static let recoveryFailures = [
        Failure(
            why: "站长授权不可用", result: TradeFixtures.fail(30101, ["reason": "auth_unavailable"]),
            key: "error.30101.auth_unavailable"
        ),
        transport,
    ]
    /// 首次提交凭证的失败。
    private static let bindingFailures = [
        Failure(why: "绑定冲突", result: TradeFixtures.fail(30151), key: "error.30151"),
        transport,
    ]

    // MARK: - 恢复途中取授权地址失败

    func testRecoveryRequestFailureInBackgroundShowsOnceOnReturn() async {
        for failure in Self.recoveryFailures {
            let rig = LaunchPermitManageRig()
            guard await reachRecovery(rig) else { return }
            rig.controller.onBackground()
            reply(rig, TradeOperations.getUnionAuthUrl, 1, failure.result)
            await launchPermitDrain()
            assertStopped(rig, authUrls: 2, failure.why)
            await assertShownOnceOnReturn(rig, failure)
            assertStopped(rig, authUrls: 2, failure.why)
        }
    }

    /// 对照：先回到前台，失败才到。直接提示，之后不再补一次。
    func testRecoveryRequestFailureAfterReturningShowsAtOnce() async {
        for failure in Self.recoveryFailures {
            let rig = LaunchPermitManageRig()
            guard await reachRecovery(rig) else { return }
            rig.controller.onBackground()
            rig.controller.onForeground()
            reply(rig, TradeOperations.getUnionAuthUrl, 1, failure.result)
            await launchPermitDrain()
            assertStopped(rig, authUrls: 2, failure.why)
            await assertShownThenSilent(rig, failure)
        }
    }

    // MARK: - 首次提交的结果

    func testBindingFailureInBackgroundShowsOnceOnReturn() async {
        for failure in Self.bindingFailures {
            let rig = LaunchPermitManageRig()
            await rig.tapUntilBindInFlight()
            rig.controller.onBackground()
            rig.replyBind(0, failure.result)
            await launchPermitDrain()
            assertStopped(rig, authUrls: 1, failure.why)
            await assertShownOnceOnReturn(rig, failure)
            assertStopped(rig, authUrls: 1, failure.why)
        }
    }

    // MARK: - 不补提示

    /// 失败已在后台到达，回来之前离页、被覆盖或换号。
    func testBackgroundFailureIsDroppedAfterExit() async {
        for exit in Exit.allCases {
            for failure in Self.bindingFailures {
                let rig = LaunchPermitManageRig()
                await rig.tapUntilBindInFlight()
                rig.controller.onBackground()
                rig.replyBind(0, failure.result)
                await launchPermitDrain()
                await assertDropped(rig, after: exit, "\(failure.why) · \(exit)")
            }
            for failure in Self.recoveryFailures {
                let rig = LaunchPermitManageRig()
                guard await reachRecovery(rig) else { return }
                rig.controller.onBackground()
                reply(rig, TradeOperations.getUnionAuthUrl, 1, failure.result)
                await launchPermitDrain()
                await assertDropped(rig, after: exit, "恢复途中\(failure.why) · \(exit)")
            }
        }
    }

    /// 用户取消不是失败，在后台里结束也不留提示。
    func testCancelInBackgroundStaysSilentOnReturn() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilSessionHanging()
        rig.controller.onBackground()
        rig.web.finish(0, .cancelled)
        await launchPermitDrain()
        rig.controller.onForeground()
        await launchPermitDrain()
        XCTAssertNil(rig.controller.state.toast)
        XCTAssertNil(rig.controller.state.busyPlatform)
        XCTAssertEqual(rig.binds.count, 0)
        XCTAssertEqual(rig.authUrls, 1)
    }

    // MARK: - 许可仍在

    /// 点【去授权】之前进过后台不影响这一次的许可：30104 后照常取新地址、再拉起、用新凭证绑定。
    func testPermittedRecoveryStillBindsAfterEarlierBackground() async throws {
        let rig = LaunchPermitManageRig()
        rig.controller.onBackground()
        rig.controller.onForeground()
        guard await reachRecovery(rig) else { return }
        rig.replyAuthUrl(1, state: "st2")
        await eventually("许可仍在，应再拉起") { rig.web.hanging == 1 }
        XCTAssertEqual(rig.web.states, ["st1", "st2"])
        rig.web.finish(1, .credential(.webCode("code-2")))
        await eventually("应提交新凭证") { rig.binds.count == 2 }
        guard rig.binds.count == 2 else { return }
        let body = TradeFixtures.body(rig.binds[1])
        XCTAssertEqual(body["state"] as? String, "st2")
        XCTAssertEqual(body["code"] as? String, "code-2")
        let first = try XCTUnwrap(rig.binds[0].idempotencyKey)
        XCTAssertNotEqual(rig.binds[1].idempotencyKey, first, "新的绑定尝试用新的幂等键")
        rig.replyBind(1, LaunchPermitFixtures.bound())
        await eventually { rig.controller.state.busyPlatform == nil }
        XCTAssertNil(rig.controller.state.toast)
        XCTAssertEqual(rig.authUrls, 2)
    }
}

// MARK: - 步骤与核对

private extension AuthManageDelayedFailureTests {
    /// 前台收到 30104，许可仍在，第二次取授权地址在途。
    private func reachRecovery(_ rig: LaunchPermitManageRig) async -> Bool {
        await rig.tapUntilBindInFlight()
        rig.replyBind(0, LaunchPermitFixtures.recoverable())
        await eventually("前提：前台恢复已重新取授权地址") { rig.authUrls == 2 }
        return rig.authUrls == 2
    }

    private func reply(_ rig: LaunchPermitManageRig, _ operation: String, _ nth: Int, _ result: ApiResult) {
        guard let index = rig.api.index(of: operation, nth: nth) else {
            XCTFail("没有第 \(nth) 个 \(operation)")
            return
        }
        rig.api.reply(index, result)
    }

    /// 等待已结束，仍是未授权、可再点，没有自动重来。
    private func assertStopped(_ rig: LaunchPermitManageRig, authUrls: Int, _ why: String) {
        XCTAssertNil(rig.controller.state.busyPlatform, why)
        XCTAssertEqual(rig.controller.state.rows.first?.authorized, false, why)
        XCTAssertEqual(rig.controller.state.rows.first?.canAuthorize, true, why)
        XCTAssertEqual(rig.authUrls, authUrls, "\(why)：取授权地址的次数")
        XCTAssertEqual(rig.binds.count, 1, "\(why)：不再提交")
        XCTAssertEqual(rig.web.states, ["st1"], "\(why)：不再拉起")
    }

    private func assertShownOnceOnReturn(_ rig: LaunchPermitManageRig, _ failure: Failure) async {
        XCTAssertNil(rig.controller.state.toast, "\(failure.why)：后台里不发提示")
        rig.controller.onForeground()
        await launchPermitDrain()
        await assertShownThenSilent(rig, failure)
    }

    private func assertShownThenSilent(_ rig: LaunchPermitManageRig, _ failure: Failure) async {
        XCTAssertEqual(rig.controller.state.toast?.key, failure.key, "\(failure.why)：按真实原因提示")
        rig.controller.consumeToast()
        rig.controller.onBackground()
        rig.controller.onForeground()
        await launchPermitDrain()
        XCTAssertNil(rig.controller.state.toast, "\(failure.why)：同一结果只提示一次")
    }

    private func assertDropped(_ rig: LaunchPermitManageRig, after exit: Exit, _ why: String) async {
        switch exit {
        case .leave: rig.controller.leave()
        case .cover: rig.controller.covered()
        case .switchOwner: rig.owned.set(false)
        }
        rig.controller.onForeground()
        await launchPermitDrain()
        XCTAssertNil(rig.controller.state.toast, why)
        XCTAssertEqual(rig.controller.revoked, exit == .switchOwner, why)
        XCTAssertEqual(rig.binds.count, 1, why)
        XCTAssertEqual(rig.web.states, ["st1"], why)
    }
}
