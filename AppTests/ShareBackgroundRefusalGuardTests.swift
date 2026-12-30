import Combine
@testable import Couli
import DesignSystem
import Foundation
import Product
import SwiftUI
import Trade
import XCTest

/// 从商品分享去授权，凭证已提交后 App 切到后台，服务端的明确拒绝在后台到达。
/// 后台和回前台都不能自动返回或生成。用户自己取消或用系统返回后，同一分享页要说明原因。
/// 换号、失去推广资格、另开的分享页都收不到。后台成功、断线和主动取消不能当成拒绝。
@MainActor
final class ShareBackgroundRefusalGuardTests: MeTestCase {
    private typealias Stub = AuthConfirmationStub
    private typealias Network = WalletStubProtocol

    // MARK: - 30151 绑定冲突

    func testConflictInBackgroundIsExplainedAfterCancel() async throws {
        try await checkConflict(.inBackground, leaving: .cancel)
    }

    func testConflictInBackgroundIsExplainedAfterSystemBack() async throws {
        try await checkConflict(.inBackground, leaving: .systemBack)
    }

    /// 拒绝在前台到达，返回动作还没执行就切到后台。
    func testConflictJustBeforeBackgroundIsExplainedAfterCancel() async throws {
        try await checkConflict(.justBeforeBackground, leaving: .cancel)
    }

    /// 前台到达时照旧自动返回，提示同样用警告图标。
    func testConflictInForegroundUsesWarningIcon() async throws {
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        Network.release(bind, with: .conflict)
        await flow.waitReturn()
        try flow.expectConflictToast()
        await flow.expectNothingGenerated()
        flow.expectTaobaoAttempts()
    }

    private func checkConflict(_ arrival: RefusalArrival, leaving exit: ManualExit) async throws {
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        try await flow.receiveRefusal(bind, .conflict, arrival)
        try await flow.leave(exit)
        try flow.expectConflictToast()
        await flow.expectNothingGenerated()
        flow.expectTaobaoAttempts()
        try flow.expectToastIsNotRepeated()
        // 冲突是明确失败，不留回查资格。查到 active 不算本次授权，用户仍可换淘宝账号重新授权。
        XCTAssertEqual(flow.action?.needsVerification, false)
        try await flow.expectActiveIsNoProof()
        let list = try await flow.clickAndRead()
        Network.release(list, with: Stub.rows("unbound"))
        _ = try await Stub.held(Stub.url, number: 2)
        flow.expectTaobaoAttempts(urls: 2)
        XCTAssertNil(flow.page.toast, "旧的冲突提示不能随下一次授权再出现")
    }

    // MARK: - 30104 凭证无效（BR-ID-17：重新取授权地址后再发起）

    func testExpiredCredentialInBackgroundIsExplainedAfterCancel() async throws {
        try await checkExpired(leaving: .cancel)
    }

    func testExpiredCredentialInBackgroundIsExplainedAfterSystemBack() async throws {
        try await checkExpired(leaving: .systemBack)
    }

    private func checkExpired(leaving exit: ManualExit) async throws {
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        try await flow.receiveRefusal(bind, .expired, .inBackground)
        try await flow.leave(exit)
        try flow.expectWarning("error.30104.credential_invalid")
        await flow.expectNothingGenerated()
        try flow.expectToastIsNotRepeated()
        XCTAssertEqual(flow.action?.needsVerification, false, "服务端已明确拒绝，不是结果未明")
        // 下一次点击要真的重新发起，不能只回查一次就退回来。
        let list = try await flow.clickAndRead()
        Network.release(list, with: Stub.rows("unbound"))
        _ = try await Stub.held(Stub.url, number: 2)
        flow.expectTaobaoAttempts(urls: 2)
    }

    // MARK: - 服务端错误的编号

    /// 5xxxx 的文案带编号位，不能把占位符原样显示给用户；结果未明时提示也只出现一次。
    func testServerErrorNoticeShowsTraceInsteadOfPlaceholder() async throws {
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        Network.release(bind, with: .broken)
        await flow.waitReturn()
        let toast = try XCTUnwrap(flow.page.toast)
        XCTAssertFalse(toast.text.contains("{"), toast.text)
        XCTAssertTrue(toast.text.contains("6789ab"), toast.text)
        XCTAssertEqual(toast.icon, .warning)
        XCTAssertEqual(flow.action?.needsVerification, true)
        try flow.expectToastIsNotRepeated()
    }

    // MARK: - 授权进度页

    /// 已收到明确原因时，回到前台看到的就是这个原因，不能还叫用户去授权。
    func testProgressPageShowsBlockedReason() async throws {
        try await checkProgress(.blocked, shows: "error.30153")
    }

    func testProgressPageShowsConflictReason() async throws {
        try await checkProgress(.conflict, shows: "error.30151.auth_manage")
    }

    func testProgressPageShowsExpiredCredentialReason() async throws {
        try await checkProgress(.expired, shows: "error.30104.credential_invalid")
    }

    private func checkProgress(_ reply: Network.Reply, shows key: String) async throws {
        try A11yTree.enable(self)
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        try await flow.receiveRefusal(bind, reply, .inBackground)
        let page = try ShareAuthorizationProgress(config: XCTUnwrap(flow.manage),
                                                  authorization: XCTUnwrap(flow.action))
        let canvas = A11yCanvas(AnyView(page))
        defer { canvas.close() }
        await canvas.pump(0.3)
        let labels = A11yTree.nodes(canvas.root).map(\.label)
        let texts = AppShareTexts()
        XCTAssertTrue(labels.contains { $0.contains(texts.text(key)) }, "\(labels)")
        XCTAssertFalse(labels.contains { $0.contains(texts.text("error.30101")) }, "不能再叫用户去授权")
    }

    // MARK: - 30104 恢复时授权暂不可用（BR-ID-24）

    func testUnavailable30101DuringRecoveryLeavesOnlyAcknowledgeAfterCancel() async throws {
        try await checkUnavailable(30101, leaving: .cancel)
    }

    func testUnavailable30102DuringRecoveryLeavesOnlyAcknowledgeAfterSystemBack() async throws {
        try await checkUnavailable(30102, leaving: .systemBack)
    }

    private func checkUnavailable(_ code: Int, leaving exit: ManualExit) async throws {
        try A11yTree.enable(self)
        let flow = try await startTaobaoShare()
        let url = try await flow.holdRecoveryURL()
        try await flow.receiveRefusal(url, .unavailable(code), .inBackground)
        try await flow.leave(exit)
        XCTAssertEqual(flow.page.controller.phase, .failed(.refused(code: code, reason: "auth_unavailable")))
        XCTAssertNotEqual(flow.page.toast?.icon, .success, "失败不能配成功图标")
        await flow.expectButtons(shown: "share.acknowledge", message: "error.\(code).auth_unavailable")
        await flow.expectClosedToAuthorization()
        flow.expectTaobaoAttempts(urls: 2)
    }

    // MARK: - 30153 停用

    func testBlockedInBackgroundLeavesOnlyContactAfterCancel() async throws {
        try A11yTree.enable(self)
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        try await flow.receiveRefusal(bind, .blocked, .inBackground)
        try await flow.leave(.cancel)
        XCTAssertEqual(flow.page.controller.phase, .failed(.refused(code: 30153, reason: nil)))
        await flow.expectButtons(shown: "share.contact", message: "error.30153")
        await flow.expectClosedToAuthorization()
        flow.expectTaobaoAttempts()
    }

    // MARK: - 身份、资格和原页面

    func testConflictIsNotShownAfterAccountSwitchInBackground() async throws {
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        flow.sceneChanged(active: false)
        try await flow.release(bind, .conflict)
        try flow.app.switchAccount(to: "user-b")
        flow.sceneChanged(active: true)
        try await expectOldAccountStopped(flow)
        flow.expectTaobaoAttempts()
    }

    func testConflictIsNotShownAfterAccountSwitchOnReturn() async throws {
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        try await flow.receiveRefusal(bind, .conflict, .inBackground)
        try flow.app.switchAccount(to: "user-b")
        try await expectOldAccountStopped(flow)
        flow.expectTaobaoAttempts()
    }

    func testUnavailableIsNotShownAfterAccountSwitch() async throws {
        let flow = try await startTaobaoShare()
        let url = try await flow.holdRecoveryURL()
        try await flow.receiveRefusal(url, .unavailable(30101), .inBackground)
        try flow.app.switchAccount(to: "user-b")
        try await expectOldAccountStopped(flow)
        flow.expectTaobaoAttempts(urls: 2)
    }

    private func expectOldAccountStopped(_ flow: ShareSystemBackFlow) async throws {
        try await flow.returnEitherWay()
        flow.page.onAuthorize(flow.code)
        await authResetDrain()
        XCTAssertNil(flow.page.toast, "旧账号的结果不能提示给新账号")
        XCTAssertEqual(flow.page.controller.phase, .sessionChanged)
        XCTAssertEqual(flow.router.path.last?.id, flow.origin.id, "旧账号的页面不能再去授权")
        XCTAssertNil(flow.page.controller.materials)
        XCTAssertEqual(Stub.count(ShareSystemBackFlow.shares), 1)
        XCTAssertEqual(Stub.count(Stub.list), 1)
    }

    func testConflictIsNotShownOncePromotionIsBlocked() async throws {
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        try await flow.receiveRefusal(bind, .conflict, .inBackground)
        flow.app.me.promotionBlocked = true
        XCTAssertFalse(flow.app.me.canPromote, "前提是已失去推广资格")
        try await flow.returnEitherWay()
        await authResetDrain()
        XCTAssertNil(flow.page.toast)
        XCTAssertNil(flow.page.controller.materials)
        XCTAssertEqual(Stub.count(ShareSystemBackFlow.shares), 1)
    }

    func testConflictDoesNotMoveToAnotherSharePage() async throws {
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        try await flow.receiveRefusal(bind, .conflict, .inBackground)
        // 不在原分享页停留，直接退回商品再开一次分享。
        try await flow.reopenShare()
        flow.page.onReturn()
        await flow.expectNothingGenerated(creations: 2)
        XCTAssertNil(flow.page.toast, "原因只属于发起授权的那一页")
        flow.expectTaobaoAttempts()
    }

    // MARK: - 不是明确拒绝

    func testSuccessInBackgroundStaysPendingWithoutRefusal() async throws {
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        flow.sceneChanged(active: false)
        try await flow.release(bind, .bound)
        try flow.expectWaiting("后台")
        flow.sceneChanged(active: true)
        await authResetDrain()
        // 授权页回前台可以重读列表，读到 active 也不能代替用户点击。
        for request in Network.requests("GET", Stub.list) where Network.heldIds.contains(request.id) {
            Network.release(request.id, with: Stub.rows("active"))
        }
        await authResetDrain()
        try flow.expectWaiting("回到前台")
        try await expectPendingThenGenerates(flow)
    }

    func testLostResponseInBackgroundStaysPendingWithoutRefusal() async throws {
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        try await flow.receiveRefusal(bind, .lost, .inBackground)
        try await expectPendingThenGenerates(flow)
    }

    private func expectPendingThenGenerates(_ flow: ShareSystemBackFlow) async throws {
        try await flow.leave(.cancel)
        XCTAssertEqual(flow.action?.needsVerification, true, "结果未明，仍须用户点击回查")
        flow.expectNoConflictText()
        await flow.expectNothingGenerated()
        try await flow.expectGenerated(reading: flow.clickAndRead())
        flow.expectTaobaoAttempts()
    }

    /// 用户先取消，冲突随后才在后台到达。取消时结果未明，迟到的拒绝不改分享页。
    func testCancelBeforeLateConflictStaysPending() async throws {
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        try await flow.leave(.cancel)
        flow.sceneChanged(active: false)
        Network.release(bind, with: .conflict)
        await authResetDrain()
        flow.sceneChanged(active: true)
        flow.page.onReturn()
        await flow.expectNothingGenerated()
        flow.expectNoConflictText()
        XCTAssertEqual(flow.action?.needsVerification, true)
        flow.expectTaobaoAttempts()
    }
}
