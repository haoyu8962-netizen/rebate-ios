import Combine
@testable import Couli
import Foundation
import Router
import Trade
import XCTest

/// 授权回查在途时切到后台，列表恰好返回 active。结果不能在后台或回前台时自动生效，
/// 但用户取消、回到分享页后再次点击，必须能重新查询并完成，不能丢掉已经交出的授权。
/// 首次读取就是 active 的，仍不算本次授权。
extension ShareSystemBackReturnGuardTests {
    // MARK: - 淘宝

    func testTaobaoRecheckActiveInBackgroundCanBeCheckedAgain() async throws {
        try await checkTaobaoRecheck(.inBackground)
    }

    /// 列表先到，返回分享页的动作还没执行就切到后台。
    func testTaobaoRecheckActiveJustBeforeBackgroundCanBeCheckedAgain() async throws {
        try await checkTaobaoRecheck(.justBeforeBackground)
    }

    /// 绑定成功后的第一次回查，也不能因为切后台而丢掉。
    func testTaobaoFirstVerificationActiveInBackgroundCanBeCheckedAgain() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        WalletStubProtocol.release(bind, with: AuthConfirmationStub.bound)
        let list = try await AuthConfirmationStub.held(AuthConfirmationStub.list, number: 2)
        try await flow.receiveActive(list, .inBackground)
        try await flow.cancelThenGenerate()
        flow.expectTaobaoAttempts()
    }

    func testTaobaoActiveInBackgroundCannotContinueOnAnotherAccount() async throws {
        let flow = try await start()
        let list = try await taobaoRecheck(flow)
        flow.sceneChanged(active: false)
        WalletStubProtocol.release(list, with: flow.rows("active"))
        await authResetDrain()
        let lists = AuthConfirmationStub.count(AuthConfirmationStub.list)
        try flow.app.switchAccount(to: "user-b")
        flow.sceneChanged(active: true)
        try await flow.returnEitherWay()
        flow.page.onAuthorize(flow.code)
        await authResetDrain()
        XCTAssertEqual(flow.router.path.last?.id, flow.origin.id, "旧账号的页面不能再去授权")
        XCTAssertEqual(flow.page.controller.phase, .sessionChanged)
        XCTAssertNil(flow.page.controller.materials)
        XCTAssertEqual(AuthConfirmationStub.count(ShareSystemBackFlow.shares), 1)
        XCTAssertEqual(AuthConfirmationStub.count(AuthConfirmationStub.list), lists)
        flow.expectTaobaoAttempts()
    }

    private func checkTaobaoRecheck(_ arrival: ActiveArrival) async throws {
        let flow = try await start()
        let list = try await taobaoRecheck(flow)
        try await flow.receiveActive(list, arrival)
        try await flow.cancelThenGenerate()
        flow.expectTaobaoAttempts()
    }

    /// 凭证已提交且绑定成功，用户再次点击后的那次列表查询。
    private func taobaoRecheck(_ flow: ShareSystemBackFlow) async throws -> Int {
        let bind = try await flow.holdBinding()
        try flow.systemBack()
        WalletStubProtocol.release(bind, with: AuthConfirmationStub.bound)
        await flow.expectNothingGenerated()
        return try await flow.clickAndRead()
    }

    // MARK: - 拼多多

    func testPddRecheckActiveInBackgroundCanBeCheckedAgain() async throws {
        try await checkPddRecheck(.inBackground)
    }

    func testPddRecheckActiveJustBeforeBackgroundCanBeCheckedAgain() async throws {
        try await checkPddRecheck(.justBeforeBackground)
    }

    /// 从拼多多回来后的第一次回查又切到后台。
    func testPddFirstVerificationActiveInBackgroundCanBeCheckedAgain() async throws {
        let jump = try PddOpenProbe.installed(for: self, accepts: true)
        let flow = try await start("pdd")
        let list = try await openPddAndReturn(flow, jump)
        try await flow.receiveActive(list, .inBackground)
        try await flow.cancelThenGenerate()
        expectOnePddLaunch(jump)
    }

    private func checkPddRecheck(_ arrival: ActiveArrival) async throws {
        let jump = try PddOpenProbe.installed(for: self, accepts: true)
        let flow = try await start("pdd")
        let first = try await openPddAndReturn(flow, jump)
        try flow.systemBack()
        WalletStubProtocol.release(first, with: flow.rows("unbound"))
        await flow.expectNothingGenerated()
        let list = try await flow.clickAndRead()
        try await flow.receiveActive(list, arrival)
        try await flow.cancelThenGenerate()
        expectOnePddLaunch(jump)
    }

    private func expectOnePddLaunch(_ jump: PddOpenProbe, line: UInt = #line) {
        XCTAssertEqual(jump.opened.count, 1, "不再次外跳", line: line)
        XCTAssertEqual(AuthConfirmationStub.count(PddReturnStub.url), 1, "不重新取授权地址", line: line)
    }

    // MARK: - 首次读取就是 active

    func testTaobaoInitialActiveIsNeverProof() async throws {
        let flow = try await start()
        try await checkInitialActive(flow)
        flow.expectTaobaoAttempts(urls: 0, starts: 0, binds: 0)
    }

    func testTaobaoInitialActiveInBackgroundIsNeverProof() async throws {
        let flow = try await start()
        try await checkInitialActiveInBackground(flow)
        flow.expectTaobaoAttempts(urls: 0, starts: 0, binds: 0)
    }

    func testPddInitialActiveIsNeverProof() async throws {
        let jump = try PddOpenProbe.installed(for: self, accepts: true)
        let flow = try await start("pdd")
        try await checkInitialActive(flow)
        XCTAssertEqual(jump.opened, [])
    }

    func testPddInitialActiveInBackgroundIsNeverProof() async throws {
        let jump = try PddOpenProbe.installed(for: self, accepts: true)
        let flow = try await start("pdd")
        try await checkInitialActiveInBackground(flow)
        XCTAssertEqual(jump.opened, [])
    }

    private func checkInitialActive(_ flow: ShareSystemBackFlow) async throws {
        for _ in 0..<2 {
            try await flow.expectActiveIsNoProof()
        }
    }

    private func checkInitialActiveInBackground(_ flow: ShareSystemBackFlow) async throws {
        let list = try await flow.clickAndRead()
        try await flow.receiveActive(list, .inBackground)
        try await flow.cancelOnProgress()
        await flow.expectNothingGenerated()
        try await flow.expectActiveIsNoProof()
    }
}

/// active 到达与切后台的先后。
private enum ActiveArrival {
    case inBackground
    /// 列表已写入授权页，同一轮主线程里紧接着切后台。
    case justBeforeBackground
}

@MainActor
private extension ShareSystemBackFlow {
    /// 收到 active 并回到前台。全程停在授权页，不返回分享页、不生成、不再查询。
    func receiveActive(_ list: Int, _ arrival: ActiveArrival) async throws {
        let controller = try XCTUnwrap(manage).controller
        let lists = Stub.count(Stub.list)
        XCTAssertEqual(controller.state.phase, .loading, "前提是回查仍在途")
        var watch: AnyCancellable?
        switch arrival {
        case .inBackground:
            sceneChanged(active: false)
        case .justBeforeBackground:
            // 与授权动作的订阅先后不定。哪个先执行都属于本用例要覆盖的次序。
            watch = controller.$state.dropFirst().first { $0.phase == .content }.sink { [weak self] _ in
                MainActor.assumeIsolated { self?.sceneChanged(active: false) }
            }
        }
        Network.release(list, with: rows("active"))
        await authResetWait { controller.state.phase == .content }
        await authResetDrain()
        watch?.cancel()
        XCTAssertEqual(controller.state.phase, .content, "前提是列表已到达")
        XCTAssertEqual(controller.state.rows.first { $0.platform == platform }?.authorized, true)
        XCTAssertFalse(controller.canPresentResult, "前提是 App 在后台")
        try expectWaiting(lists: lists, "后台")
        sceneChanged(active: true)
        await authResetDrain()
        try expectWaiting(lists: lists, "回到前台")
    }

    private func expectWaiting(lists: Int, _ place: String) throws {
        let management = try XCTUnwrap(action).management
        XCTAssertEqual(router.path.last?.id, management, "\(place)不能自动返回分享页")
        XCTAssertEqual(Stub.count(Self.shares), 1, "\(place)不能自动生成")
        XCTAssertEqual(Stub.count(Stub.list), lists, "\(place)不能自动再查")
        XCTAssertNil(page.controller.materials, place)
    }

    /// 授权进度页上的【取消】。
    func cancelOnProgress() async throws {
        try XCTUnwrap(action).cancel(XCTUnwrap(manage))
        await waitReturn()
    }

    /// 取消只回到分享页。再次点击才查询，查到 active 后只生成一次。
    func cancelThenGenerate() async throws {
        try await cancelOnProgress()
        await expectNothingGenerated()
        try await expectGenerated(reading: clickAndRead())
    }
}
