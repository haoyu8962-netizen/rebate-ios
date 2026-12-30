@testable import Couli
import CouliNetwork
import Foundation
import Login
import Me
import MeCore
import Router
import XCTest

/// APP-13a-2-ios T1 设置入口 + D10-2203 ⑤（Release 入口用路由可用性 / since 关）+ brief §11 第 11 项（MeCore 号码规整与 Login 等价）。
/// 经真实 Router 打开设置页，点「账号与安全 → 手机号」用设置页渲染时的回调。
@MainActor
final class App13a2EntryTests: App13a2TestCase {
    /// T1（brief §1「入口」、G22）：phone_bound == true → 手机号行可点；点了进第 1 步子页，不压路由（导航栈仍只有 Settings），0 次请求。
    func testBoundRowOpensStep1SubPageWithoutRoute() async throws {
        let fixture = fixture()
        let settings = try await settings(fixture)
        let row = try phoneRow(settings)
        XCTAssertTrue(row.clickable, "已绑定 + 入口打开 → 可点")
        XCTAssertNil(row.route, "子页不注册路由（G22）")
        let pathBefore = fixture.router.path.map(\.route)
        SettingsActions.make(settings, settings.state).row(row)
        let controller = try XCTUnwrap(settings.phoneChange)
        XCTAssertEqual(settings.state.sub, .phoneChange)
        XCTAssertEqual(controller.state.step, .step1)
        await settle()
        XCTAssertEqual(fixture.router.path.map(\.route), pathBefore, "不压路由")
        XCTAssertTrue(stepSms.isEmpty, "进第 1 步不自动发码（【获取验证码】由用户点）")
        XCTAssertTrue(binds.isEmpty)
    }

    /// T1（G22，APP-10 第 24 条）：进入子页即作废设置页的导航许可——进入前取出的设置页回调（如「关于凑狸」）之后执行不导航。
    func testEnteringSubPageInvalidatesSettingsCallbacks() async throws {
        let fixture = fixture()
        let settings = try await settings(fixture)
        let stale = SettingsActions.make(settings, settings.state)
        let about = try XCTUnwrap(settings.model().groups.flatMap(\.rows).first { $0.id == SettingsItems.idAbout })
        SettingsActions.make(settings, settings.state).row(try phoneRow(settings))
        XCTAssertNotNil(settings.phoneChange)
        let depth = fixture.router.path.count
        stale.row(about)
        XCTAssertEqual(fixture.router.path.count, depth, "进子页前取出的设置页回调不再导航")
    }

    /// T1（零变化，G07）：phone_bound == false 仍去 BindPhone（入口打开也一样）。
    func testUnboundRowStillGoesToBindPhone() async throws {
        script.ok(Self.meRead, MeSamples.me(phoneBound: false))
        let fixture = fixture()
        let settings = try await settings(fixture)
        let row = try phoneRow(settings)
        XCTAssertTrue(row.clickable)
        XCTAssertEqual(row.route, "BindPhone")
        SettingsActions.make(settings, settings.state).row(row)
        XCTAssertNil(settings.phoneChange, "未绑定不建换号子页")
        XCTAssertNotEqual(settings.state.sub, .phoneChange)
    }

    /// T1（零变化）：phone_bound 未知（Me 没读到）→ 不可点，点了不建子页。
    func testUnknownPhoneBoundRowNotClickable() async throws {
        script.fail(Self.meRead, 50001)
        let fixture = fixture()
        let settings = try await settings(fixture)
        let row = try phoneRow(settings)
        XCTAssertFalse(row.clickable)
        SettingsActions.make(settings, settings.state).row(row)
        XCTAssertNil(settings.phoneChange)
    }

    /// T1（零变化，G22）：游客、基本模式没有手机号这一行。
    func testGuestAndBasicHaveNoPhoneRow() throws {
        for decision in ["consented", "basic_mode"] {
            let base = make(account: nil, decision: decision)
            base.router.open(RouteRequest(route: "Settings", from: .inApp))
            let top = try XCTUnwrap(base.router.path.last)
            let settings = try XCTUnwrap(base.me.entry(for: top)?.controller() as? SettingsController)
            let ids = settings.model().groups.flatMap(\.rows).map(\.id)
            XCTAssertFalse(ids.contains(SettingsItems.idPhone), "\(decision)：没有手机号行")
            base.router.path = []
        }
    }

    /// T1（G07、brief §1「入口」）：本账号有 bindPhone 的未决记录（首次绑定或换号留下的都算）→ 进入直接显示待确认，跳过第 1 步，0 次请求。
    func testPendingRecordShowsPendingDirectlyWithoutRequests() async throws {
        try seedUnknown(at: 1_763_600_000_000)
        let fixture = fixture()
        let (_, controller) = try await enter(fixture)
        await waitUntil("没有直接显示待确认") { controller.state.step == .pending }
        let card = try XCTUnwrap(controller.state.pending)
        XCTAssertEqual(card.key, "pc-seeded-key-0001")
        XCTAssertEqual(card.maskedPhone, Self.newMasked, "摘要只放本机脱敏的新号（G24）")
        XCTAssertEqual(card.submittedAtMillis, 1_763_600_000_000, "提交时间取记录的创建时刻")
        XCTAssertFalse(controller.submitEnabled, "表单置灰")
        XCTAssertTrue(stepSms.isEmpty, "跳过第 1 步：不发码")
        XCTAssertTrue(binds.isEmpty, "不自动确认")
        XCTAssertTrue(sent(Self.abandonWrite).isEmpty)
    }

    // MARK: - D10-2203 ⑤ Release 入口

    /// #24 test-change：B1-20b 已随更新版 API 部署，FU-IOS-PHONECHANGE-STEPUP-TITLE 已合入。保留旧版、未知版的拒绝测试。
    func testReleaseGateChecksFirstSupportedVersion() {
        XCTAssertEqual(PhoneChangeEntry.sinceIOS, "1.0.0")
        for version in ["", "bad", "0.99.9", "0.9.0-rc1"] {
            XCTAssertFalse(AppMe.phoneChangeReleaseAvailable(appVersion: version), version)
        }
        for version in ["1.0.0", "1.0.0-beta", "2.0.0", AppRouting.appVersion] {
            XCTAssertTrue(AppMe.phoneChangeReleaseAvailable(appVersion: version), version)
        }
    }

    func testWithoutOverrideBoundRowOpensButSendsNothing() async throws {
        let fixture = fixture(phoneChange: nil)
        XCTAssertTrue(fixture.me.phoneChangeAvailable())
        let settings = try await settings(fixture)
        let row = try phoneRow(settings)
        XCTAssertTrue(row.clickable)
        SettingsActions.make(settings, settings.state).row(row)
        XCTAssertNotNil(settings.phoneChange)
        XCTAssertEqual(settings.state.sub, .phoneChange)
        XCTAssertTrue(stepSms.isEmpty)
        XCTAssertTrue(binds.isEmpty)
    }

    private func closed(_ fixture: App13a2Fixture) async throws {
        var body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(MeSamples.config.utf8)) as? [String: Any])
        var features = try XCTUnwrap(body["features"] as? [String: Any])
        var flags = features["flags"] as? [String: Any] ?? [:]
        flags["account.phone_change_enabled"] = false
        features["flags"] = flags
        body["features"] = features
        script.ok("GET /v1/config", MeSamples.json(body))
        fixture.me.config.startIfSettled(.settled)
        await waitUntil("未读到关闭配置") { fixture.me.config.store.value(key: "kf") != nil }
    }

    func testRemoteSwitchOffPromptsInsteadOfStartingOrSending() async throws {
        let fixture = fixture(phoneChange: nil)
        let settings = try await settings(fixture)
        let row = try phoneRow(settings)
        let actions = SettingsActions.make(settings, settings.state)
        try await closed(fixture)
        XCTAssertTrue(row.clickable)
        actions.row(row)
        await settle()
        XCTAssertEqual(settings.state.toast?.key, "error.30414")
        XCTAssertNil(settings.phoneChange)
        XCTAssertEqual(settings.state.sub, .none)
        XCTAssertTrue(stepSms.isEmpty)
        XCTAssertTrue(binds.isEmpty)
    }

    func testDisabledSwitchDoesNotBlockFirstBinding() async throws {
        script.ok(Self.meRead, MeSamples.me(phoneBound: false))
        let fixture = fixture(phoneChange: nil)
        try await closed(fixture)
        let settings = try await settings(fixture)
        let row = try phoneRow(settings)
        XCTAssertEqual(row.route, "BindPhone")
        XCTAssertTrue(row.clickable)
        SettingsActions.make(settings, settings.state).row(row)
        XCTAssertNil(settings.phoneChange)
        XCTAssertNotEqual(settings.state.toast?.key, "error.30414")
    }

    /// 本地测试可单独模拟旧版本入口关闭。
    func testDebugOverrideOpensAndClosesEntry() async throws {
        let open = fixture(phoneChange: true)
        XCTAssertTrue(open.me.phoneChangeAvailable())
        let settings = try await settings(open)
        XCTAssertTrue(try phoneRow(settings).clickable)
        open.me.phoneChangeOverride = false
        XCTAssertFalse(open.me.phoneChangeAvailable())
        XCTAssertFalse(try phoneRow(settings).clickable, "显式覆盖关闭")
    }

    // MARK: - brief §11 第 11 项

    /// MeCore 的号码规整与脱敏与 Login 的 PhoneNumber 逐字一致（发码限流键、摘要、Done 都靠它，共性第 30 条）。
    func testMePhoneMatchesLoginPhoneNumber() {
        let inputs = [
            "13900001234", "+86 139 0000 1234", "+8613900001234", "0086 13900001234", "86 139-0000-1234",
            "139\u{2010}0000\u{2011}1234", "\u{FF11}\u{FF13}\u{FF19}00001234", " 139 0000 1234\u{3000}",
            "139\u{200B}00001234",
            "12900001234", "1390000123", "139000012345", "", "abc", "+85213900001234",
        ]
        for input in inputs {
            let login = PhoneNumber.normalize(input).normalized
            XCTAssertEqual(MePhone.normalize(input), login, "规整：\(input)")
            if let login {
                XCTAssertEqual(MePhone.masked(login), PhoneNumber.masked(login), "脱敏：\(input)")
            }
        }
        XCTAssertEqual(MePhone.masked("13900001234"), Self.newMasked)
    }
}
