@testable import Couli
import CouliNetwork
import Foundation
import Generated
import Trade
import XCTest

/// 分享授权途中用系统返回直接出栈，不经过进度页的【取消】。
/// 已交出淘宝凭证或已打开拼多多的，再次点击要能回查完成，不能一直停在去授权。
/// 首次入口本就 active、没有交出凭证、换了账号的，查到 active 也不算本次授权成功。
@MainActor
final class ShareSystemBackReturnGuardTests: MeTestCase {
    private typealias Stub = AuthConfirmationStub
    private typealias Network = WalletStubProtocol

    func start(_ platform: String = "taobao") async throws -> ShareSystemBackFlow {
        let config = try platformConfig()
        script.ok("GET /v1/config", config)
        let fixture = make()
        _ = await loadedTab(fixture)
        await fixture.loadConfig()
        XCTAssertTrue(fixture.me.canPromote)
        XCTAssertEqual(fixture.config.purchaseStatus(platform: platform), "on")
        let flow = try ShareSystemBackFlow(fixture, platform: platform)
        addTeardownBlock { @MainActor in
            flow.finish()
            await settle()
        }
        try await flow.requireAuthorization(config: config)
        return flow
    }

    /// 默认配置里拼多多还没开放，本例用服务端配置打开。
    private func platformConfig() throws -> String {
        let source = try JSONSerialization.jsonObject(with: Data(MeSamples.config.utf8))
        var config = try XCTUnwrap(source as? [String: Any])
        var features = try XCTUnwrap(config["features"] as? [String: Any])
        features["platform_status"] = ["taobao": "on", "jd": "on", "pdd": "on"]
        config["features"] = features
        return MeSamples.json(config)
    }

    // MARK: - 淘宝，凭证已提交

    func testSystemBackWhileBindingLetsNextClickConfirmAndGenerate() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        try flow.systemBack()
        await flow.expectNothingGenerated()
        Network.release(bind, with: Stub.bound)
        await flow.expectNothingGenerated()
        XCTAssertEqual(Stub.count(Stub.list), 1)
        try await flow.expectGenerated(reading: flow.clickAndRead())
        flow.expectTaobaoAttempts()
    }

    func testClicksBeforeBindingSettlesDoNotRebindOrLoseTheAttempt() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        try flow.systemBack()
        for _ in 0..<2 {
            try flow.click()
            try await flow.returnEitherWay()
            await flow.expectNothingGenerated()
            flow.expectTaobaoAttempts()
        }
        Network.release(bind, with: Stub.bound)
        await flow.expectNothingGenerated()
        try await flow.expectGenerated(reading: flow.clickAndRead())
        flow.expectTaobaoAttempts()
    }

    func testSystemBackWhileVerifyingLetsNextClickConfirmAndGenerate() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        Network.release(bind, with: Stub.bound)
        let list = try await Stub.held(Stub.list, number: 2)
        try flow.systemBack()
        // 出栈后才到的列表不能替用户生成。
        Network.release(list, with: Stub.rows("active"))
        await flow.expectNothingGenerated()
        try await flow.expectGenerated(reading: flow.clickAndRead())
        flow.expectTaobaoAttempts()
    }

    /// 绑定结果到达时恰好读不出登录信息，随后恢复。账号没有变，不能丢掉已提交的凭证，也不能误判授权成功。
    func testUnreadableSessionWhenBindingArrivesRecoversOnNextClick() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        flow.app.store.failReads(fromNth: 1)
        Network.release(bind, with: Stub.bound)
        await authResetDrain()
        XCTAssertEqual(Stub.count(ShareSystemBackFlow.shares), 1)
        flow.app.store.stopFailing()
        try await flow.returnEitherWay()
        await flow.expectNothingGenerated()
        try await flow.expectGenerated(reading: flow.clickAndRead())
        flow.expectTaobaoAttempts()
    }

    /// 绑定最终被拒，列表仍未授权。不能生成，也不能永远只回查，用户要能重新授权。
    func testRejectedBindingAfterSystemBackCanStartOver() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        try flow.systemBack()
        Network.release(bind, with: .envelope(code: 30151, data: "{}", headers: [:]))
        await flow.expectNothingGenerated()
        for _ in 0..<2 where Stub.count(Stub.url) == 1 {
            let list = try await flow.clickAndRead()
            Network.release(list, with: Stub.rows("unbound"))
            try await flow.returnEitherWay()
            await flow.expectNothingGenerated()
        }
        XCTAssertEqual(Stub.count(Stub.url), 2, "确认未授权后要能重新取授权地址")
        XCTAssertEqual(Stub.count(Stub.bind), 1)
    }

    // MARK: - 淘宝，不算本次授权

    func testSystemBackDuringFirstReadCannotUseLaterActive() async throws {
        let flow = try await start()
        let list = try await flow.clickAndRead()
        try flow.systemBack()
        Network.release(list, with: Stub.rows("unbound"))
        await flow.expectNothingGenerated()
        try await flow.expectActiveIsNoProof()
        flow.expectTaobaoAttempts(urls: 0, starts: 0, binds: 0)
    }

    func testSystemBackDuringURLRequestCannotUseLaterActive() async throws {
        let flow = try await start()
        let url = try await flow.holdURL()
        try flow.systemBack()
        Stub.releaseURL(url, number: 1)
        await flow.expectNothingGenerated()
        try await flow.expectActiveIsNoProof()
        flow.expectTaobaoAttempts(starts: 0, binds: 0)
    }

    func testSystemBackWithLoginOpenCannotUseLaterActive() async throws {
        let flow = try await start()
        let login = try await flow.openLogin()
        try flow.systemBack()
        login.completion(AuthResetStub.callback, nil)
        await flow.expectNothingGenerated()
        try await flow.expectActiveIsNoProof()
        flow.expectTaobaoAttempts(binds: 0)
    }

    func testSystemBackEvidenceDoesNotMoveToAnotherSharePage() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        try flow.systemBack()
        Network.release(bind, with: Stub.bound)
        await flow.expectNothingGenerated()
        try await flow.reopenShare()
        try await flow.expectActiveIsNoProof(creations: 2)
        flow.expectTaobaoAttempts()
    }

    func testSystemBackEvidenceDoesNotMoveToAnotherAccount() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        try flow.systemBack()
        try flow.app.switchAccount(to: "user-b")
        Network.release(bind, with: Stub.bound)
        await authResetDrain()
        flow.page.controller.checkEditorOwner()
        flow.page.onReturn()
        flow.page.onAuthorize(30101)
        await authResetDrain()
        XCTAssertEqual(flow.router.path.last?.id, flow.origin.id, "旧账号的页面不能再去授权")
        XCTAssertEqual(flow.page.controller.phase, .sessionChanged)
        XCTAssertNil(flow.page.controller.materials)
        XCTAssertEqual(Stub.count(ShareSystemBackFlow.shares), 1)
        XCTAssertEqual(Stub.count(Stub.list), 1)
        flow.expectTaobaoAttempts()
    }

    // MARK: - 拼多多

    /// 已打开拼多多并回到 App，列表还没查完就用系统返回。
    func testPddSystemBackDuringReadLetsNextClickConfirmAndGenerate() async throws {
        let jump = try PddOpenProbe.installed(for: self, accepts: true)
        let flow = try await start("pdd")
        let list = try await openPddAndReturn(flow, jump)
        try flow.systemBack()
        Network.release(list, with: PddReturnStub.rows("active"))
        await flow.expectNothingGenerated()
        try await flow.expectGenerated(reading: flow.clickAndRead())
        XCTAssertEqual(jump.opened.count, 1)
        XCTAssertEqual(Stub.count(PddReturnStub.url), 1)
    }

    /// 平台确认较晚，多次查询仍是未授权，最后一次才 active。
    /// 中间某次点击可以重新取授权地址，用例不放行地址，所以证据只能来自第一次外跳。
    func testPddLateConfirmationAfterSeveralReadsStillGenerates() async throws {
        let jump = try PddOpenProbe.installed(for: self, accepts: true)
        let flow = try await start("pdd")
        let first = try await openPddAndReturn(flow, jump)
        Network.release(first, with: PddReturnStub.rows("unbound"))
        await flow.waitReturn()
        await flow.expectNothingGenerated()
        for _ in 0..<3 {
            let list = try await flow.clickAndRead()
            Network.release(list, with: PddReturnStub.rows("unbound"))
            try await flow.returnEitherWay()
            await flow.expectNothingGenerated()
        }
        try await flow.expectGenerated(reading: flow.clickAndRead())
        XCTAssertEqual(jump.opened.count, 1, "没有新的授权地址，不能再次外跳")
    }

    func testPddSystemBackBeforeLaunchCannotUseLaterActive() async throws {
        let jump = try PddOpenProbe.installed(for: self, accepts: true)
        let flow = try await start("pdd")
        let url = try await flow.holdURL()
        try flow.systemBack()
        Network.release(url, with: PddReturnStub.address)
        await flow.expectNothingGenerated()
        try await flow.expectActiveIsNoProof()
        XCTAssertEqual(jump.opened, [], "返回之后不能外跳")
    }

    func testPddRefusedLaunchCannotUseLaterActive() async throws {
        let jump = try PddOpenProbe.installed(for: self, accepts: false)
        let flow = try await start("pdd")
        let url = try await flow.holdURL()
        Network.release(url, with: PddReturnStub.address)
        await flow.waitReturn()
        XCTAssertEqual(jump.opened, [PddOpenProbe.address])
        await flow.expectNothingGenerated()
        try await flow.expectActiveIsNoProof()
        XCTAssertEqual(jump.opened.count, 1)
    }

    /// 返回回前台后发出的那次列表查询。
    func openPddAndReturn(_ flow: ShareSystemBackFlow, _ jump: PddOpenProbe) async throws -> Int {
        let url = try await flow.holdURL()
        Network.release(url, with: PddReturnStub.address)
        await authResetWait { flow.manage?.controller.state.externalPlatform == "pdd" }
        XCTAssertEqual(jump.opened, [PddOpenProbe.address], "前提是系统已打开拼多多")
        XCTAssertEqual(flow.manage?.controller.state.externalPlatform, "pdd")
        flow.toggleScene()
        return try await Stub.held(Stub.list, number: 2)
    }
}
