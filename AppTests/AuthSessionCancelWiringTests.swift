import AuthenticationServices
import ClientCore
@testable import Couli
import CouliNetwork
import Foundation
import Trade
import XCTest

/// FU-IOS-TB-AUTH-LAUNCH-PERMIT P2：两页控制器 + 真实授权器 `WebAuthSessionWebCodeAuthorizer` + 假会话端口，钉系统会话的 cancel 次数、
/// 晚到 completion 忽略、bindings 0 次、不误收别页的会话、不挂在 onBackground 上、在途 bindings 不多取消。
@MainActor
final class AuthSessionCancelWiringTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "AuthSessionCancelWiringTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        AppStubProtocol.reset()
        AuthResetStub.install()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        try? ClientFile(name: suiteName + ".json").write(nil)
        try? FileManager.default
            .removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suiteName))
        AppStubProtocol.reset()
    }

    private func makeRig() -> AuthResetRig {
        AuthResetRig.make(suiteName: suiteName, defaults: defaults)
    }

    private var canceledLogin: ASWebAuthenticationSessionError {
        ASWebAuthenticationSessionError(.canceledLogin)
    }

    /// 第 `index` 个系统会话已启动。
    private func started(_ session: WebCodeAuthorizerRig, _ index: Int = 0) async throws -> WebCodeFakeLauncher.Start {
        await authResetWait { session.launcher.starts.count > index }
        return try XCTUnwrap(
            session.launcher.starts.count > index ? session.launcher.starts[index] : nil, "前提：授权会话已启动"
        )
    }

    /// 会话恰取消一次；晚到的回跳与 canceledLogin 都忽略，bindings 0 次。
    private func assertCancelledOnce(_ start: WebCodeFakeLauncher.Start, _ why: String) async {
        XCTAssertEqual(start.session?.cancelCount, 1, "\(why)：会话 cancel 恰 1 次")
        start.completion(AuthResetStub.callback, nil)
        start.completion(nil, canceledLogin)
        await authResetDrain()
        XCTAssertEqual(start.session?.cancelCount, 1, "\(why)：晚到回调之后不再 cancel")
        XCTAssertEqual(AuthResetStub.binds, 0, "\(why)：bindings 0 次")
    }

    // MARK: - 收自己的会话

    func testManageLeaveCancelsTheSystemSession() async throws {
        let rig = makeRig()
        let session = WebCodeAuthorizerRig()
        let manage = rig.manage(webCode: session.authorizer)
        await rig.tap(manage)
        let start = try await started(session)
        manage.leave()
        await authResetDrain()
        await assertCancelledOnce(start, "授权管理页离页")
    }

    /// 会话被清（登出 / 换号 / 10404 都让会话世代变化）之后通知到达。
    func testManageSessionChangeCancelsTheSystemSession() async throws {
        let rig = makeRig()
        let session = WebCodeAuthorizerRig()
        let manage = rig.manage(webCode: session.authorizer)
        await rig.tap(manage)
        let start = try await started(session)
        rig.fixture.network.client.signOut()
        manage.sessionChanged()
        await authResetDrain()
        XCTAssertTrue(manage.revoked, "前提：本页已作废")
        await assertCancelledOnce(start, "授权管理页作废")
    }

    /// 归属没变的会话通知：不收，回跳照常提交。
    func testManageSessionChangeWithSameOwnerKeepsTheSystemSession() async throws {
        let rig = makeRig()
        let session = WebCodeAuthorizerRig()
        let manage = rig.manage(webCode: session.authorizer)
        await rig.tap(manage)
        let start = try await started(session)
        manage.sessionChanged()
        await authResetDrain()
        XCTAssertEqual(start.session?.cancelCount, 0)
        start.completion(AuthResetStub.callback, nil)
        await authResetWait { AuthResetStub.binds == 1 }
        XCTAssertEqual(AuthResetStub.binds, 1)
    }

    func testPurchaseLeaveCancelsTheSystemSession() async throws {
        let rig = makeRig()
        let session = WebCodeAuthorizerRig()
        let purchase = rig.purchase(webCode: session.authorizer)
        await rig.tap(purchase)
        let start = try await started(session)
        purchase.leave()
        await authResetDrain()
        await assertCancelledOnce(start, "购买页离页")
    }

    // MARK: - 不挂在 onBackground 上

    func testBackgroundNeverCancelsTheSystemSession() async throws {
        let rig = makeRig()
        let manageSession = WebCodeAuthorizerRig()
        let manage = rig.manage(webCode: manageSession.authorizer)
        await rig.tap(manage)
        let manageStart = try await started(manageSession)
        manage.onBackground()
        await authResetDrain()
        manage.onForeground()
        await authResetDrain()
        XCTAssertEqual(manageStart.session?.cancelCount, 0, "授权管理页：onBackground 不收会话")
        manageStart.completion(AuthResetStub.callback, nil)
        await authResetWait { AuthResetStub.binds == 1 }
        XCTAssertEqual(AuthResetStub.binds, 1, "回跳照常提交")

        let purchaseSession = WebCodeAuthorizerRig()
        let purchase = rig.purchase(webCode: purchaseSession.authorizer)
        await rig.tap(purchase)
        let purchaseStart = try await started(purchaseSession)
        purchase.onBackground()
        await authResetDrain()
        purchase.onForeground()
        await authResetDrain()
        XCTAssertEqual(purchaseStart.session?.cancelCount, 0, "购买页：onBackground 不收会话")
        purchaseStart.completion(AuthResetStub.callback, nil)
        await authResetWait { AuthResetStub.binds == 2 }
        XCTAssertEqual(AuthResetStub.binds, 2, "回跳照常提交")
        purchase.leave()
    }

    // MARK: - 不误收别页的会话（两页共用一个授权器）

    /// B 页会话挂着，没在授权的 A 页离开 / 作废前后都不动 B 的会话。
    func testIdlePageLeavingKeepsTheOtherPagesSession() async throws {
        let rig = makeRig()
        let session = WebCodeAuthorizerRig()
        let idleManage = rig.manage(webCode: session.authorizer)
        let idlePurchase = rig.purchase(webCode: session.authorizer)
        let active = rig.manage(webCode: session.authorizer)
        await rig.tap(active)
        let start = try await started(session)
        idleManage.leave()
        idlePurchase.leave()
        await authResetDrain()
        XCTAssertEqual(start.session?.cancelCount, 0, "别页离开不收 B 的会话")
        start.completion(AuthResetStub.callback, nil)
        await authResetWait { AuthResetStub.binds == 1 }
        XCTAssertEqual(AuthResetStub.binds, 1, "B 的回跳照常提交")
    }

    /// A 的会话已被 B 的授权取代（既有单飞）：A 之后离开不收 B 的会话，也不再 cancel 自己那一个。
    func testPreemptedPageLeavingKeepsTheNewSession() async throws {
        let rig = makeRig()
        let session = WebCodeAuthorizerRig()
        let pageA = rig.manage(webCode: session.authorizer)
        let pageB = rig.purchase(webCode: session.authorizer)
        await rig.tap(pageA)
        let first = try await started(session)
        await rig.tap(pageB)
        let second = try await started(session, 1)
        XCTAssertEqual(first.session?.cancelCount, 1, "前提：A 的会话被取代")
        pageA.leave()
        await authResetDrain()
        XCTAssertEqual(second.session?.cancelCount, 0, "A 离开不收 B 的会话")
        XCTAssertEqual(first.session?.cancelCount, 1)
        second.completion(AuthResetStub.callback, nil)
        await authResetWait { AuthResetStub.binds == 1 }
        XCTAssertEqual(AuthResetStub.binds, 1, "B 的回跳照常提交")
        pageB.leave()
    }

    /// A 的取消迟到：后来的授权刚取代 A 的会话（A 的旧调用已按取消恢复、还没跑到收尾）A 就离开——A 的任务取消按 A 自己的编号回到授权器，
    /// 对不上正在进行的那次，后来的会话不动。主线程按序执行：新授权（取代 A）→ A 离开 → A 的旧调用收尾。
    func testLateCancelOfPreemptedPageKeepsTheNewSession() async throws {
        let rig = makeRig()
        let session = WebCodeAuthorizerRig()
        let pageA = rig.manage(webCode: session.authorizer)
        await rig.tap(pageA)
        let first = try await started(session)
        let firstSession = first.session
        let trace = AuthResetTrace()
        let probe = session.begin(state: AuthResetStub.state)
        Task { @MainActor in
            XCTAssertEqual(session.launcher.starts.count, 2, "前提：新会话已取代 A 的")
            XCTAssertEqual(firstSession?.cancelCount, 1, "前提：A 的会话已被取代")
            XCTAssertEqual(pageA.state.busyPlatform, "taobao", "前提：A 的流程还没收尾")
            pageA.leave()
            trace.entries.append("left")
        }
        await authResetWait { !trace.entries.isEmpty }
        XCTAssertEqual(trace.entries, ["left"], "前提：A 已离开")
        await authResetDrain()
        let second = try await started(session, 1)
        XCTAssertEqual(firstSession?.cancelCount, 1)
        XCTAssertEqual(second.session?.cancelCount, 0, "A 的迟到取消不收后来的会话")
        XCTAssertFalse(probe.done, "后来的授权仍挂着")
        second.completion(AuthResetStub.callback, nil)
        await authResetWait { probe.done }
        XCTAssertEqual(probe.outcome, "credential:C1")
    }

    // MARK: - 在途 bindings（钉现状）

    /// 授权步骤已结束、bindings 在途时离页：没有会话可收，bindings 不补发（请求由既有 calls.cancel 作废）。
    func testLeaveDuringBindingsCancelsNoSession() async throws {
        AuthResetStub.install(holdBindings: true)
        let rig = makeRig()
        let session = WebCodeAuthorizerRig()
        let manage = rig.manage(webCode: session.authorizer)
        await rig.tap(manage)
        let start = try await started(session)
        start.completion(AuthResetStub.callback, nil)
        await authResetWait { AuthResetStub.binds == 1 }
        XCTAssertEqual(AuthResetStub.binds, 1, "前提：bindings 已发出")
        manage.leave()
        await authResetDrain()
        XCTAssertEqual(start.session?.cancelCount, 0, "会话已结束，不再 cancel")
        XCTAssertEqual(session.launcher.events, ["start#0"])
        XCTAssertEqual(AuthResetStub.binds, 1, "不补发")
        XCTAssertNil(manage.state.toast)
    }
}
