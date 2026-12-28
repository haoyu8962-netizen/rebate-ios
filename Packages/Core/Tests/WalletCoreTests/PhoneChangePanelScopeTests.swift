import CouliNetwork
@testable import WalletCore
import XCTest

/// 换号面板的重发处理只对 phone_change 生效。这里记录钱包与注销面板的现状，防止共用执行器时一并改动；
/// 不代表这些路径已符合 BR-ID-05，要改须另立资金任务。
@MainActor
final class PhoneChangePanelScopeTests: XCTestCase {
    private static let actions = ["withdraw", "payout_account_change", "account_deletion"]

    func testSuccessfulResendLeavesOtherPanelsUnchanged() async throws {
        for action in Self.actions {
            let state = try await resend(action, reply: StepUpPanelApi.smsOk)
            XCTAssertEqual(state.code, "12345", action)
            XCTAssertEqual(state.resendLeftSec, 60, action)
            XCTAssertNil(state.error, action)
        }
    }

    func testProviderTimeoutLeavesOtherPanelsUnchanged() async throws {
        let timeout = ApiResult.failure(
            code: 50401, msg: "", data: nil, traceId: "trace-0000-a1b2c3",
            effect: ErrorEffect(code: 50401, kind: .genericError, includeTrace6: true), idempotencyKey: nil
        )
        for action in Self.actions {
            let state = try await resend(action, reply: timeout)
            XCTAssertEqual(state.code, "12345", action)
            XCTAssertEqual(state.resendLeftSec, 0, action)
            XCTAssertEqual(state.error?.key, "error.50401", action)
        }
    }

    private func resend(_ action: String, reply: ApiResult) async throws -> StepUpUiState {
        let fixture = StepUpPanelFixture()
        let panel = fixture.panel
        defer { panel.dismiss() }
        fixture.open(action)
        await fixture.landed()
        let opened = try XCTUnwrap(panel.state)
        panel.onCodeChange("12345", instance: opened.instance)
        fixture.env.now += 61000
        for _ in 0..<300 where panel.state?.resendLeftSec != 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(panel.state?.resendLeftSec, 0, action)
        fixture.api.on(StepUpController.sendOperation, reply)
        panel.resend(instance: opened.instance)
        await fixture.landed()
        XCTAssertEqual(fixture.api.calls(StepUpController.sendOperation).count, 2, action)
        return try XCTUnwrap(panel.state)
    }
}
