@testable import Couli
import CouliNetwork
import Foundation
import Me
import MeCore
import Router
import XCTest

/// R4「我的」余额卡两个出口：「钱包 ›」→ Wallet，【提现】→ 受守卫的 Withdraw；getMe 明确 `risk.state=frozen` 时【提现】留在本页，
/// 出 `error.30303.account_frozen`。组合是 AppMe + AppWallet 共用真实 Router、守卫与 ApiClient（照 CouliApp.makeAccount 接线），
/// 只换传输层。其他风险状态本端不判，交给提现页的 rules。
@MainActor
final class MeWithdrawEntryTests: App13a2TestCase {
    private static let frozenKey = "error.30303.account_frozen"
    private static let rulesRead = "GET /v1/withdrawals/rules"
    private static let withdrawWrite = "POST /v1/withdrawals"

    private func body(_ risk: String = "normal", until: String? = nil) -> String {
        MeSamples.me(risk: risk, reason: risk == "normal" ? nil : "account_security", until: until)
    }

    private func enterMeTabForWithdrawal(_ fixture: App13a2Fixture) async -> MeTabController {
        _ = fixture.routing.selectTab(.me)
        await settle()
        fixture.me.enterTab()
        await waitUntil("Me 没有到位") { fixture.me.deps.repo.state.me != nil }
        return fixture.me.tabHost.controller
    }

    /// 页面渲染时取出的同一份回调。
    private func rendered(_ fixture: App13a2Fixture) -> MeTabActions {
        MeTabActions.make(fixture.me.tabHost.controller, fixture.me.deps.repo.state)
    }

    private func reload(_ fixture: App13a2Fixture, _ data: String) async {
        script.ok(Self.meRead, data)
        let version = fixture.me.deps.repo.state.version
        fixture.me.tabHost.controller.refresh()
        await waitUntil("新快照没到") { fixture.me.deps.repo.state.version > version }
    }

    // MARK: - 去 Withdraw

    /// 已实名：直接到 Withdraw。本会话还没有别处查过实名，也不能因「未知按未实名」把人送去 RealName。
    func testVerifiedMemberReachesWithdraw() async {
        script.ok(Self.meRead, body())
        let fixture = fixture()
        _ = await enterMeTabForWithdrawal(fixture)
        rendered(fixture).withdraw()
        await waitUntil("没有打开任何页") { !fixture.router.path.isEmpty }
        await quietWindow(0.5)
        XCTAssertEqual(fixture.router.path.map(\.route), ["Withdraw"], "恰一次，不经 Wallet、RealName")
        XCTAssertEqual(fixture.router.path.last?.params, [:], "空参数")
        XCTAssertTrue(sent(Self.withdrawWrite).isEmpty, "只打开页面，不提交")
    }

    /// 未实名：守卫照常拦到 RealName，不放进 Withdraw。
    func testUnverifiedMemberIsStoppedByGuard() async {
        let verified = "\"realname_status\":\"verified\""
        let data = body().replacingOccurrences(of: verified, with: "\"realname_status\":\"none\"")
        XCTAssertFalse(data.contains(verified), "前提：未实名")
        script.ok(Self.meRead, data)
        let fixture = fixture()
        _ = await enterMeTabForWithdrawal(fixture)
        rendered(fixture).withdraw()
        await waitUntil("没有打开任何页") { !fixture.router.path.isEmpty }
        await quietWindow(0.5)
        XCTAssertEqual(fixture.router.path.map(\.route), ["RealName"])
        XCTAssertEqual(fixture.router.lastDecision?.kind, .requireRealname)
    }

    /// 申诉中、封禁：本端不当成冻结，也不另造提示，照常交给 Withdraw。
    func testOtherRiskStatesAreLeftToWithdraw() async {
        for risk in ["appealing", "banned"] {
            script.ok(Self.meRead, body(risk))
            let fixture = fixture()
            let controller = await enterMeTabForWithdrawal(fixture)
            rendered(fixture).withdraw()
            await waitUntil("\(risk)：没有打开任何页") { !fixture.router.path.isEmpty }
            XCTAssertEqual(fixture.router.path.map(\.route), ["Withdraw"], risk)
            XCTAssertNil(controller.toast, "\(risk)：不出冻结提示")
        }
    }

    // MARK: - 明确冻结

    /// 冻结：留在本页、每点一次出一条 30303；没有期限、期限已过都只认服务端的 state，本端不自行解冻。
    func testFrozenStaysWithNotice() async {
        for until in [nil, "2020-01-01T00:00:00+08:00", "2099-01-01T00:00:00+08:00"] {
            let name = until ?? "无期限"
            script.ok(Self.meRead, body("frozen", until: until))
            let fixture = fixture()
            let controller = await enterMeTabForWithdrawal(fixture)
            let rules = sent(Self.rulesRead).count
            rendered(fixture).withdraw()
            let first = controller.toast
            XCTAssertEqual(first?.key, Self.frozenKey, name)
            XCTAssertEqual(first?.message(fixture.me.deps.texts), "提现已暂停，如有疑问请联系客服", name)
            rendered(fixture).withdraw()
            XCTAssertEqual(controller.toast?.key, Self.frozenKey, name)
            XCTAssertNotEqual(controller.toast?.id, first?.id, "\(name)：再点是新的一条")
            await quietWindow(0.5)
            XCTAssertTrue(fixture.router.path.isEmpty, "\(name)：不导航")
            XCTAssertFalse(controller.hasLeft, "\(name)：仍在「我的」")
            XCTAssertEqual(sent(Self.rulesRead).count, rules, "\(name)：不为提示去取 rules")
        }
    }

    /// 冻结只拦【提现】：「钱包 ›」照常去 Wallet，不出提示。
    func testFrozenDoesNotBlockWalletEntry() async throws {
        script.ok(Self.meRead, body("frozen"))
        let fixture = fixture()
        let controller = await enterMeTabForWithdrawal(fixture)
        let grid = controller.view(fixture.me.deps.repo.state, masked: false).grid
        let wallet = try XCTUnwrap(grid.first { $0.route == MeView.wallet })
        rendered(fixture).tap(wallet)
        XCTAssertEqual(fixture.router.path.map(\.route), ["Wallet"])
        XCTAssertNil(controller.toast)
    }

    // MARK: - 旧快照、离开、没有资料

    /// 冻结状态变化前后渲染的旧回调都不生效：不导航，也不出旧状态的提示；重新渲染后按新状态走。
    func testStaleSnapshotDoesNeither() async {
        script.ok(Self.meRead, body())
        let fixture = fixture()
        let controller = await enterMeTabForWithdrawal(fixture)
        let normal = rendered(fixture)
        await reload(fixture, body("frozen"))
        normal.withdraw()
        await quietWindow(0.5)
        XCTAssertTrue(fixture.router.path.isEmpty, "旧的正常回调不导航")
        XCTAssertNil(controller.toast, "旧回调不提示")

        let frozen = rendered(fixture)
        await reload(fixture, body())
        frozen.withdraw()
        await quietWindow(0.5)
        XCTAssertTrue(fixture.router.path.isEmpty, "旧的冻结回调不导航")
        XCTAssertNil(controller.toast, "已解冻，不出旧提示")

        rendered(fixture).withdraw()
        await waitUntil("新回调没有打开") { !fixture.router.path.isEmpty }
        XCTAssertEqual(fixture.router.path.map(\.route), ["Withdraw"])
    }

    /// 离开「我的」之后，冻结账号留下的旧回调不提示、不导航。
    func testLeftTabCallbackDoesNothing() async {
        script.ok(Self.meRead, body("frozen"))
        let fixture = fixture()
        let controller = await enterMeTabForWithdrawal(fixture)
        let stale = rendered(fixture)
        _ = fixture.routing.selectTab(.home)
        XCTAssertTrue(controller.hasLeft, "前提：已离开")
        stale.withdraw()
        await quietWindow(0.3)
        XCTAssertNil(controller.toast)
        XCTAssertTrue(fixture.router.path.isEmpty)
    }

    /// 换账号：上一账号的冻结提示与导航都不带到新账号。
    func testAccountSwitchDropsFrozenCallback() async throws {
        script.ok(Self.meRead, body("frozen"))
        let fixture = make()
        let controller = await loadedTab(fixture)
        let stale = MeTabActions.make(controller, fixture.me.deps.repo.state)
        script.ok(Self.meRead, MeSamples.me(account: "user-b"))
        try fixture.switchAccount(to: "user-b")
        await waitUntil("身份没有换代") { fixture.me.currentIdentity.account == "user-b" }
        stale.withdraw()
        await quietWindow(0.3)
        XCTAssertNil(controller.toast)
        XCTAssertNil(fixture.me.tabHost.controller.toast)
        XCTAssertTrue(fixture.router.path.isEmpty)
    }

    /// 游客、资料还没回来：直接触发也没有动作，不把「没有风险字段」当成正常或冻结。
    func testGuestAndLoadingDoNothing() async {
        let guest = make(account: nil)
        let visitor = await guest.enterMeTab()
        MeTabActions.make(visitor, guest.me.deps.repo.state).withdraw()
        await quietWindow(0.3)
        XCTAssertTrue(guest.router.path.isEmpty, "游客不导航")
        XCTAssertNil(visitor.toast, "游客不提示")
        XCTAssertTrue(sent(Self.meRead).isEmpty, "游客不请求 /v1/me")

        script.on(Self.meRead, .hold)
        let loading = make()
        let controller = await loading.enterMeTab()
        await waitUntil("读取没有发出") { loading.me.deps.repo.inFlight == 1 }
        MeTabActions.make(controller, loading.me.deps.repo.state).withdraw()
        await quietWindow(0.3)
        XCTAssertTrue(loading.router.path.isEmpty, "加载中不导航")
        XCTAssertNil(controller.toast, "加载中不提示")
    }
}
