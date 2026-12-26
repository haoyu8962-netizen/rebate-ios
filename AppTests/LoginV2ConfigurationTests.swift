@testable import Couli
import Foundation
@testable import Login
import Router
import XCTest

/// APP-17、19 用真实的 ConfigStore 与 Router 检查待绑定奖励和帮助中心。
final class LoginV2ConfigurationTests: MeTestCase {
    private func config(reward: [String: Any], help: [String: Any]) throws -> String {
        var response = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(MeSamples.config.utf8)) as? [String: Any])
        response["invite"] = reward
        response["help_links"] = ["login_help": help]
        return MeSamples.json(response)
    }

    func testRewardFollowsConfigAndConfirmedGuestInvite() async throws {
        let payload = try config(reward: ["reward_enabled": true, "reward_amount_fen": 1020],
                                 help: ["route": "Help", "params": ["article_id": "sms"]])
        script.ok("GET /v1/config", payload)
        let fixture = make(account: nil)
        fixture.router.open(RouteRequest(route: "Login", from: .inApp))
        let page = fixture.login.pageConfig(restricted: false)
        let model = LoginViewModel(config: page)
        XCTAssertNil(model.pendingInviteRow)
        XCTAssertNil(model.inviteReward)
        fixture.login.pendingInvite.set("K7M3QX")
        XCTAssertEqual(model.pendingInviteRow?.code, "K7M3QX")
        await fixture.loadConfig()
        await waitUntil("活动金额跟随配置刷新") { model.inviteReward != nil }
        XCTAssertEqual(model.inviteReward, "首单结算后，你和好友各得 ¥10.2")
        let limited = LoginViewModel(config: fixture.login.pageConfig(restricted: true))
        XCTAssertNil(limited.pendingInviteRow)
        XCTAssertNil(limited.inviteReward)
        model.removePendingInvite()
        XCTAssertNil(model.pendingInviteRow)
        XCTAssertNil(fixture.login.pendingInvite.peek())
        page.onHelp()
        XCTAssertEqual(fixture.router.path.last?.route, "Help")
        XCTAssertEqual(fixture.router.path.last?.params, ["article_id": .string("sms")])
        XCTAssertTrue(requests("POST", "/v1/auth/login/sms").isEmpty)
        XCTAssertTrue(requests("POST", "/v1/me/inviter").isEmpty)
    }

    func testMissingHelpFallsBackAndOldOrRestrictedPageDoesNothing() async {
        let fixture = make(account: nil)
        await fixture.loadConfig()
        fixture.router.open(RouteRequest(route: "Login", from: .inApp))
        let page = fixture.login.pageConfig(restricted: false)
        fixture.login.pageConfig(restricted: true).onHelp()
        XCTAssertEqual(fixture.router.path.last?.route, "Login")
        page.onHelp()
        XCTAssertEqual(fixture.router.path.last?.route, "Help")
        XCTAssertTrue(fixture.router.path.last?.params.isEmpty == true)
        let before = fixture.router.path.map(\.id)
        page.onHelp()
        XCTAssertEqual(fixture.router.path.map(\.id), before)
    }

    func testHelpCannotOpenArbitraryDestinationOrForwardUnknownValues() {
        for data in [nil, "{}", "bad", #"{"route":"Wallet","params":{"article_id":"2"}}"#,
                     #"{"route":"Help","params":{"article_id":true}}"#,
                     #"{"route":"Help","params":{"article_id":"   "}}"#] {
            XCTAssertTrue(AppLogin.helpParams(in: data).isEmpty)
        }
        let data = #"{"route":"Help","params":{"article_id":"42","code":"secret"}}"#
        XCTAssertEqual(AppLogin.helpParams(in: data), ["article_id": .string("42")])
    }

    func testInvalidOrDisabledRewardIsNotAdvertised() {
        for bad in [#"{"reward_enabled":false,"reward_amount_fen":1000}"#,
                    #"{"reward_enabled":1,"reward_amount_fen":1000}"#,
                    #"{"reward_enabled":"true","reward_amount_fen":1000}"#,
                    #"{"reward_enabled":true,"reward_amount_fen":0}"#,
                    #"{"reward_enabled":true,"reward_amount_fen":-10}"#,
                    #"{"reward_enabled":true,"reward_amount_fen":"1000"}"#,
                    #"{"reward_enabled":true,"reward_amount_fen":true}"#,
                    #"{"reward_enabled":true,"reward_amount_fen":1.5}"#,
                    #"{"reward_enabled":true,"reward_amount_fen":2147483648}"#,
                    #"{"reward_enabled":true,"reward_amount_fen":18446744073709551615}"#,
                    #"{"reward_enabled":true}"#] {
            XCTAssertNil(AppLogin.inviteReward(in: #"{"invite":\#(bad)}"#))
        }
        let valid = #"{"invite":{"reward_enabled":true,"reward_amount_fen":1000}}"#
        XCTAssertEqual(AppLogin.inviteReward(in: valid), "首单结算后，你和好友各得 ¥10")
    }

    func testWaitBoundariesUseMinutesAndHoursRoundedUp() {
        for (seconds, expected) in [(1, "1 秒"), (60, "60 秒"), (61, "2 分钟"), (120, "2 分钟"),
                                    (121, "3 分钟"), (3599, "60 分钟"), (3600, "1 小时"), (3601, "2 小时")] {
            let texts = AppLoginTexts()
            XCTAssertEqual(LoginWaitCopy.format(seconds: seconds, first: true, texts: texts), expected + "后可获取验证码")
            XCTAssertEqual(LoginWaitCopy.format(seconds: seconds, first: false, texts: texts), expected + "后可重新获取")
        }
    }
}
