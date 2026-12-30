import AuthenticationServices
@testable import Couli
import CouliNetwork
import Foundation
import Product
import Router
import SwiftUI
import Trade
import XCTest

/// 分享授权的边界结果：暂不可授权、绑定冲突、交出凭证后取消或挂起、交出凭证前放弃或换号。
/// 沿用 ShareRecoveryFlow 的真实 AppShare、路由与授权执行器，只替换网络应答和系统授权窗口。
@MainActor
final class ShareAuthorizationEdgeGuardTests: MeTestCase {
    private typealias Stub = AuthConfirmationStub
    private typealias Network = WalletStubProtocol

    private func start() async throws -> ShareRecoveryFlow {
        let fixture = make()
        _ = await loadedTab(fixture)
        XCTAssertTrue(fixture.me.canPromote)
        let flow = try ShareRecoveryFlow(fixture)
        addTeardownBlock { @MainActor in
            flow.finish()
            await settle()
        }
        try await flow.requireAuthorization()
        return flow
    }

    // MARK: - 取授权地址：暂时无法下单（BR-ID-24）

    func testURLUnavailable30101LeavesOnlyAcknowledge() async throws {
        try await checkUnavailable(30101)
    }

    func testURLUnavailable30102LeavesOnlyAcknowledge() async throws {
        try await checkUnavailable(30102)
    }

    private func checkUnavailable(_ code: Int) async throws {
        try A11yTree.enable(self)
        let flow = try await start()
        let url = try await flow.holdURL()
        Network.release(url, with: .envelope(code: code, data: #"{"reason":"auth_unavailable"}"#, headers: [:]))
        try await flow.expectNoProof()
        try await flow.expectOnlyAcknowledge(code)
        XCTAssertEqual(Stub.count(Stub.bind), 0)
        XCTAssertTrue(flow.web.launcher.starts.isEmpty)
    }

    // MARK: - 绑定冲突

    func testBindingConflictTellsTheReasonOnSharePage() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        Network.release(bind, with: .envelope(code: 30151, data: "{}", headers: [:]))
        try await flow.expectNoProof()
        flow.expectConflictReason()
        XCTAssertEqual(Stub.count(Stub.bind), 1)
        XCTAssertEqual(flow.web.launcher.starts.count, 1)
    }

    // MARK: - 已交出凭证

    func testCancelWhileBindingNeedsExplicitClickAndActiveListBeforeGenerating() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        try flow.cancel()
        try await flow.expectManualRead()
        // 取消之后绑定才成功，迟到的结果也不能替用户生成。
        Network.release(bind, with: Stub.bound)
        try await flow.expectQuiet()
        try await flow.readActiveAndFinish(number: Stub.count(Stub.list) + 1)
    }

    func testCancelWhileVerifyingNeedsExplicitClickAndActiveListBeforeGenerating() async throws {
        let flow = try await start()
        let list = try await flow.holdVerification()
        try flow.cancel()
        try await flow.expectManualRead()
        Network.release(list, with: Stub.rows("active"))
        try await flow.expectQuiet()
        try await flow.readActiveAndFinish(number: Stub.count(Stub.list) + 1)
    }

    func testCancelledBindingStillUnboundOnReadDoesNotGenerate() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        try flow.cancel()
        try await flow.returnToShare()
        Network.release(bind, with: Stub.bound)
        try await flow.expectQuiet()
        let read = try await flow.readAgain(number: Stub.count(Stub.list) + 1)
        Network.release(read, with: Stub.rows("invalid"))
        await authResetDrain()
        XCTAssertNil(flow.pending?.confirmed)
        XCTAssertEqual(Stub.count(ShareRecoveryFlow.shares), 1, "列表不是 active 就不能生成")
        XCTAssertNil(flow.page.controller.materials)
    }

    func testSuspendedConfirmationDoesNotGenerateUntilExplicitClick() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        let controller = try XCTUnwrap(flow.manage?.controller)
        // AppTrade 在场景离开前台、回到前台时调用的就是这两个入口。
        controller.onBackground()
        Network.release(bind, with: Stub.bound)
        await authResetDrain()
        XCTAssertEqual(Stub.count(ShareRecoveryFlow.shares), 1)
        controller.onForeground()
        await authResetDrain()
        // 授权管理回前台会自行重读。读到 active 也不能代替用户的点击。
        for entry in Network.requests where entry.path == Stub.list && Network.heldIds.contains(entry.id) {
            Network.release(entry.id, with: Stub.rows("active"))
        }
        await authResetDrain()
        XCTAssertEqual(Stub.count(ShareRecoveryFlow.shares), 1, "挂起后不能自动生成")
        try flow.cancel()
        try await flow.expectManualRead()
        try await flow.expectQuiet()
        try await flow.readActiveAndFinish(number: Stub.count(Stub.list) + 1)
    }

    func testClickWhileCancelledBindingIsUnsettledNeitherRebindsNorGenerates() async throws {
        let flow = try await start()
        _ = try await flow.holdBinding()
        try flow.cancel()
        try await flow.returnToShare()
        try flow.clickAuthorize()
        await authResetDrain()
        XCTAssertNil(flow.pending?.confirmed)
        XCTAssertEqual(Stub.count(ShareRecoveryFlow.shares), 1)
        XCTAssertEqual(Stub.count(Stub.url), 1)
        XCTAssertEqual(Stub.count(Stub.bind), 1)
        XCTAssertEqual(flow.web.launcher.starts.count, 1)
    }

    func testCancelledBindingCannotContinueOnAnotherAccount() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        try flow.cancel()
        try await flow.returnToShare()
        try flow.app.switchAccount(to: "user-b")
        Network.release(bind, with: Stub.bound)
        try await flow.expectSessionStopped()
        XCTAssertEqual(Stub.count(Stub.list), 1, "旧账号的页面不能再发起回查")
    }

    func testCancelledBindingCannotContinueOnAnotherSharePage() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        try flow.cancel()
        try await flow.returnToShare()
        Network.release(bind, with: Stub.bound)
        try await flow.expectQuiet()
        try await flow.reopenShare()
        let read = try await flow.readAgain(number: Stub.count(Stub.list) + 1)
        Network.release(read, with: Stub.rows("active"))
        let action = try await flow.returnToShare()
        await authResetDrain()
        XCTAssertNil(action.confirmed, "新页面初次读到 active 不是它自己的授权结果")
        XCTAssertFalse(action.needsVerification)
        XCTAssertEqual(Stub.count(ShareRecoveryFlow.shares), 2, "两个页面各自进页生成一次，没有第三次")
        XCTAssertNil(flow.page.controller.materials)
    }

    // MARK: - 交出凭证之前

    func testCancelDuringInitialReadCannotUseLaterActive() async throws {
        let flow = try await start()
        let list = try await flow.readAgain(number: 1)
        try flow.cancel()
        try await flow.expectNoProof()
        Network.release(list, with: Stub.rows("unbound"))
        try await flow.expectLaterActiveIsNoProof(urls: 0, starts: 0)
    }

    func testCancelDuringURLRequestCannotLaunchOrUseLaterActive() async throws {
        let flow = try await start()
        let url = try await flow.holdURL()
        try flow.cancel()
        try await flow.expectNoProof()
        Stub.releaseURL(url, number: 1)
        try await flow.expectLaterActiveIsNoProof(urls: 1, starts: 0)
    }

    func testClosingSystemLoginCannotUseLaterActive() async throws {
        let flow = try await start()
        let login = try await flow.openLogin()
        login.completion(nil, ASWebAuthenticationSessionError(.canceledLogin))
        try await flow.expectNoProof()
        try await flow.expectLaterActiveIsNoProof(urls: 1, starts: 1)
    }

    func testCancelWithLoginOpenDropsLateCallback() async throws {
        let flow = try await start()
        let login = try await flow.openLogin()
        try flow.cancel()
        try await flow.expectNoProof()
        await authResetWait { login.session?.cancelCount == 1 }
        XCTAssertEqual(login.session?.cancelCount, 1)
        login.completion(AuthResetStub.callback, nil)
        try await flow.expectLaterActiveIsNoProof(urls: 1, starts: 1)
    }

    func testAccountSwitchDuringURLRequestStopsWithoutLaunching() async throws {
        let flow = try await start()
        let url = try await flow.holdURL()
        try flow.app.switchAccount(to: "user-b")
        Stub.releaseURL(url, number: 1)
        try await flow.expectSessionStopped()
        XCTAssertTrue(flow.web.launcher.starts.isEmpty)
        XCTAssertEqual(Stub.count(Stub.bind), 0)
    }

    func testAccountSwitchWithLoginOpenDropsCredential() async throws {
        let flow = try await start()
        let login = try await flow.openLogin()
        try flow.app.switchAccount(to: "user-b")
        login.completion(URL(string: "couli://auth/taobao?code=C1&state=S1"), nil)
        try await flow.expectSessionStopped()
        XCTAssertEqual(Stub.count(Stub.bind), 0, "旧账号取得的凭证不能提交")
        XCTAssertEqual(flow.web.launcher.starts.count, 1)
    }
}

@MainActor
private extension ShareRecoveryFlow {
    /// 授权进度页上的【取消】。
    func cancel() throws {
        let config = try XCTUnwrap(manage)
        try XCTUnwrap(pending).cancel(config)
    }

    func openLogin() async throws -> WebCodeFakeLauncher.Start {
        let url = try await holdURL()
        Stub.releaseURL(url, number: 1)
        await authResetWait { self.web.launcher.starts.count == 1 }
        return try XCTUnwrap(web.launcher.starts.first)
    }

    /// 停在原分享页，迟到的响应和重复的返回回调都不发新请求。
    func expectQuiet() async throws {
        let lists = Stub.count(Stub.list)
        await authResetDrain()
        page.onReturn()
        await authResetDrain()
        XCTAssertEqual(router.path.last?.id, origin.id)
        XCTAssertEqual(Stub.count(Self.shares), 1, "没有用户点击不能生成")
        XCTAssertEqual(Stub.count(Stub.list), lists)
        XCTAssertNil(page.controller.materials)
    }

    func expectLaterActiveIsNoProof(urls: Int, starts: Int) async throws {
        try await expectQuiet()
        let read = try await readAgain(number: Stub.count(Stub.list) + 1)
        Network.release(read, with: Stub.rows("active"))
        try await expectNoProof()
        try await expectQuiet()
        XCTAssertEqual(Stub.count(Stub.url), urls)
        XCTAssertEqual(Stub.count(Stub.bind), 0)
        XCTAssertEqual(web.launcher.starts.count, starts)
    }

    func expectSessionStopped() async throws {
        await authResetDrain()
        if router.path.last?.id != origin.id {
            try XCTUnwrap(manage).onBack()
        }
        XCTAssertEqual(router.path.last?.id, origin.id)
        page.onReturn()
        page.onAuthorize(30101)
        await authResetDrain()
        XCTAssertFalse(page.controller.acceptsAuthorization(30101))
        XCTAssertEqual(page.controller.phase, .sessionChanged)
        XCTAssertEqual(router.path.last?.id, origin.id)
        XCTAssertEqual(Stub.count(Self.shares), 1)
        XCTAssertNil(page.controller.materials)
    }

    /// 退出原分享页，从同一商品再进一次。
    func reopenShare() async throws {
        let previous = origin
        router.close(previous)
        XCTAssertEqual(router.path.last?.id, detail.id)
        XCTAssertTrue(source.open(from: Self.card, origin: detail.id))
        origin = try XCTUnwrap(router.path.last)
        XCTAssertNotEqual(origin.id, previous.id)
        page = source.page(origin)
        page.controller.start()
        let creation = try await heldShare(2)
        Network.release(creation.id, with: .envelope(code: 30101, data: "{}", headers: [:]))
        await authResetWait { self.page.controller.phase != .generating }
        XCTAssertTrue(page.controller.acceptsAuthorization(30101))
    }

    func expectOnlyAcknowledge(_ code: Int) async throws {
        let controller = page.controller
        XCTAssertFalse(controller.acceptsAuthorization(30101))
        guard case .failed(.refused(code, "auth_unavailable")) = controller.phase else {
            return XCTFail("暂不可授权应切到只有【知道了】的状态，实际 \(controller.phase)")
        }
        let canvas = A11yCanvas(AnyView(NavigationStack { ProductShareScreen(config: page) }), width: 320)
        defer { canvas.close() }
        let shown = await canvas.wait { $0.contains { $0.id == "share.acknowledge" } }
        XCTAssertTrue(shown)
        for id in ["share.authorize", "share.backToProduct", "share.contact"] {
            XCTAssertNil(A11yTree.node(id, in: canvas.root), id)
        }
        let texts = AppShareTexts()
        let message = texts.text("error.\(code).auth_unavailable")
        XCTAssertFalse(message.isEmpty)
        let nodes = A11yTree.nodes(canvas.root)
        XCTAssertTrue(nodes.contains { $0.label.contains(message) })
        XCTAssertFalse(nodes.contains { $0.isButton && $0.label == texts.text(ProductShareKeys.retry) })
        page.onAuthorize(30101)
        controller.retry()
        await authResetDrain()
        XCTAssertEqual(router.path.last?.id, origin.id, "不能再打开授权")
        XCTAssertEqual(Stub.count(Stub.url), 1)
        XCTAssertEqual(Stub.count(Self.shares), 1)
    }

    /// 规格未定 30151 在分享页用轻提示还是失败状态，两种都接受，只要求用户看得到原因。
    func expectConflictReason() {
        let reason = AppShareTexts().text("error.30151.auth_manage")
        XCTAssertFalse(reason.isEmpty)
        let toast = page.toast?.text.contains(reason) ?? false
        var failure = false
        if case .failed(.refused(30151, _)) = page.controller.phase {
            failure = true
        }
        XCTAssertTrue(toast || failure, "30151 回到分享页后必须说明原因，不能静默")
    }
}
