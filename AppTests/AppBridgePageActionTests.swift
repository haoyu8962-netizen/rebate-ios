import BridgeHost
@testable import Couli
import Foundation
import MeCore
import Router
import XCTest

extension BridgeDisabledMethodsWebTests {
    func pageHost(
        _ app: MeAppFixture, _ web: AppWeb, _ test: DisabledMethodsFixture,
        update: String = BridgeUpdateState.supported
    ) throws -> BridgeHost {
        app.router.open(RouteRequest(route: "Help", from: .inApp))
        let id = try XCTUnwrap(app.router.path.last?.id)
        web.customerService = app.me.cs
        return BridgeHost(
            protocol: {
                BridgeProtocol(trustedOrigins: [DisabledMethodsFixture.origin], linkPatterns: [
                    "version": "v", "rules": [
                        [
                            "platform": "taobao",
                            "category": "union_host",
                            "hosts": ["shop.example.test"],
                            "path_patterns": [],
                        ],
                    ],
                ], shareDomains: [])
            },
            caller: { BridgeCallerState(privacy: BridgePrivacy.consented, accountKey: "u1#1", update: update) },
            services: AppBridgeServices(web: web, container: id), ui: test.services, awaitUpdate: { update }
        )
    }

    func testOpenProductUsesRouterKeepsOpaqueReferenceDoesNotStartPurchase() async throws {
        let app = makeSigned()
        let web = makeWeb(app)
        defer { withExtendedLifetime(web) {} }
        let test = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, test, update: BridgeUpdateState.unknown)
        let params = ["platform": "taobao", "product_key": "tb:t-67", "item_ref": "opaque+/=:%aa"]
        let reply = try await test.call(host, method: "trade.openProduct", params: params)
        XCTAssertEqual(reply["code"] as? Int, 0)
        XCTAssertEqual((reply["data"] as? [String: Any])?["opened"] as? Bool, true)
        let last = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(last.route, "ProductDetail")
        XCTAssertEqual(last.params["item_ref"]?.stringValue, params["item_ref"])
        XCTAssertEqual(last.params["product_key"]?.stringValue, params["product_key"])
        XCTAssertTrue(requests("POST", "/v1/links/convert").isEmpty)
        let covered = try await test.call(host, method: "trade.openProduct", params: params)
        XCTAssertEqual(covered["code"] as? Int, 90500)
        XCTAssertEqual(app.router.path.last?.id, last.id)
    }

    func testBrowserOnlyAcceptsUserSelectedNonTradeHttpsTargetsFromTopPage() async throws {
        let app = makeSigned()
        let web = makeWeb(app)
        let test = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, test)
        var opened: [String] = []
        web.openSystemBrowser = { raw in
            opened.append(raw)
            return !raw.hasSuffix("fail")
        }
        let valid = "https://docs.example.test/help"
        // #24 test-change：BR-ATTR-29 的包内表已生成，离线时也能区分帮助页和交易地址。
        for target in ["https://item.taobao.com/item.htm?id=1", "https://s.click.taobao.com/go",
                       "https://item.jd.com/9.html", "https://mobile.yangkeduo.com/"] {
            let trade = try await test.call(host, method: "ext.openBrowser", params: ["url": target])
            XCTAssertEqual(trade["code"] as? Int, 90403)
        }
        XCTAssertTrue(opened.isEmpty)
        let offline = try await test.call(host, method: "ext.openBrowser", params: ["url": valid])
        XCTAssertEqual(offline["code"] as? Int, 0)
        XCTAssertEqual(opened, [valid])
        opened.removeAll()
        let config = #"""
        {"link_patterns":{"version":"page-test","rules":[
          {"platform":"taobao","category":"union_host","hosts":["sale.example.test"],"path_patterns":[]}
        ]}}
        """#
        script.ok("GET /v1/config", config)
        app.config.startIfSettled(.settled)
        await waitUntil("需要有效链接规则") { web.linkPatternsJson?.contains("page-test") == true }
        for raw in ["https://name@docs.example.test/x", "https://shop.example.test/path",
                    "https://sale.example.test/path"] {
            let reply = try await test.call(host, method: "ext.openBrowser", params: ["url": raw])
            XCTAssertEqual(reply["code"] as? Int, 90403)
        }
        let ok = try await test.call(host, method: "ext.openBrowser", params: ["url": valid])
        XCTAssertEqual(ok["code"] as? Int, 0)
        let failed = try await test.call(host, method: "ext.openBrowser", params: ["url": valid + "/fail"])
        XCTAssertEqual(failed["code"] as? Int, 90500)
        app.router.open(RouteRequest(route: "Settings", from: .inApp))
        let covered = try await test.call(host, method: "ext.openBrowser", params: ["url": valid])
        XCTAssertEqual(covered["code"] as? Int, 90500)
        XCTAssertEqual(opened, [valid, valid + "/fail"])
    }

    func testWebSupportOnlyUsesConfiguredAddressAndActualPageName() async throws {
        let app = makeSigned()
        await app.loadConfig()
        let web = makeWeb(app)
        defer { withExtendedLifetime(web) {} }
        let test = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, test)
        let params: [String: Any] = ["entry": "untrusted-entry", "context": ["uid": "do-not-send"]]
        app.system.wechat = "no"
        let missing = try await test.call(host, method: "cs.open", params: params)
        XCTAssertEqual((missing["data"] as? [String: Any])?["opened"] as? Bool, false)
        let sheet = try XCTUnwrap(app.me.cs.sheet)
        XCTAssertEqual(sheet.fromRoute, "Help")
        XCTAssertEqual(sheet.decision.sheetRaw, CsEntryDecision.wechatMissing)
        XCTAssertEqual(sheet.decision.copyText, MeSamples.kf)
        XCTAssertTrue(app.system.opened.isEmpty)
        app.me.cs.dismiss(sheet.id)
        app.system.wechat = "unknown"
        app.system.openResult = true
        let opened = try await test.call(host, method: "cs.open", params: params)
        XCTAssertEqual((opened["data"] as? [String: Any])?["opened"] as? Bool, true)
        XCTAssertEqual(app.system.opened, [MeSamples.kf])
        XCTAssertNil(app.me.cs.sheet)
    }

    func testBrowserAndSupportWithoutClickDoNotReachSystem() throws {
        let app = makeSigned()
        let web = makeWeb(app)
        let test = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, test)
        let actions = ["cs.open": ["entry": "any"], "ext.openBrowser": ["url": "https://docs.example.test/"]]
        for (method, params) in actions {
            let data = try JSONSerialization.data(withJSONObject: [
                "v": 1,
                "id": method,
                "method": method,
                "params": params,
            ])
            var replies: [String] = []
            host.handle(raw: try XCTUnwrap(String(bytes: data, encoding: .utf8)), origin: DisabledMethodsFixture.origin,
                        isMainFrame: true, userGesture: false) { replies.append($0 ?? "") }
            XCTAssertEqual(replies.count, 1)
            let body = try XCTUnwrap(replies.first.flatMap(AppWeb.object))
            XCTAssertEqual(body["code"] as? Int, 90404)
        }
        XCTAssertTrue(app.system.opened.isEmpty)
        XCTAssertNil(app.me.cs.sheet)
    }
}

@MainActor
private final class PendingSupport: CustomerServicePorts {
    var onOpen: () -> Void = {}
    func kfUrl() -> String? {
        "https://support.example.test/"
    }

    func wechatInstalled() -> String {
        "unknown"
    }

    func openExternal(_: String) async -> Bool {
        onOpen()
        return false
    }

    func copy(_: String) -> Bool {
        false
    }

    func openHelp() {}
}

@MainActor
final class WebSupportLifetimeTests: XCTestCase {
    func testLateFailureNeverReopensSupportAfterInvalidation() async {
        let port = PendingSupport()
        let entry = CustomerServiceEntry(ports: port)
        port.onOpen = { entry.invalidate() }
        let result = await entry.openForBridge(from: "Help")
        XCTAssertFalse(result)
        XCTAssertNil(entry.sheet)
        port.onOpen = { entry.open(from: "Me") }
        _ = await entry.openForBridge(from: "Help")
        XCTAssertEqual(entry.sheet?.fromRoute, "Me")
    }
}

extension BridgeDisabledMethodsWebTests {
    func testInviteDisplayConfigUsesSameSnapshotAsLoginAndOmitsUnrequestedFields() async throws {
        let app = makeSigned()
        await app.loadConfig()
        let web = makeWeb(app)
        defer { withExtendedLifetime(web) {} }
        let driver = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, driver)
        try await setConfig(app, disabled: [], invite: [
            "reward_enabled": true, "reward_amount_fen": 1020, "eligibility_days": 30,
            "backfill_hours": 12, "bind_phone_guide": true, "other": "internal",
        ])
        let keys = ["invite", "help_links", "bridge_origins", "dict_version"]
        let reply = try await driver.call(host, method: "app.getConfig", params: ["keys": keys])
        let fields = try rewardFields(reply)
        XCTAssertEqual(Set(fields.keys), ["reward_enabled", "reward_amount_fen", "eligibility_days"])
        XCTAssertEqual(fields["reward_enabled"] as? Bool, true)
        XCTAssertEqual(fields["reward_amount_fen"] as? Int, 1020)
        XCTAssertEqual(fields["eligibility_days"] as? Int, 30)
        XCTAssertEqual(AppLogin.inviteReward(in: app.config.snapshotJson), "首单结算后，你和好友各得 ¥10.2")

        try await setConfig(app, disabled: [], invite: [
            "reward_enabled": false, "reward_amount_fen": 1020, "eligibility_days": 30,
        ])
        let disabled = try await driver.call(host, method: "app.getConfig", params: ["keys": keys])
        let updated = try rewardFields(disabled)
        XCTAssertEqual(Set(updated.keys), ["reward_enabled"])
        XCTAssertEqual(updated["reward_enabled"] as? Bool, false)
        XCTAssertNil(AppLogin.inviteReward(in: app.config.snapshotJson))
    }

    private func rewardFields(_ reply: [String: Any]) throws -> [String: Any] {
        XCTAssertEqual(reply["code"] as? Int, BridgeCode.ok)
        let data = try XCTUnwrap(reply["data"] as? [String: Any])
        let values = try XCTUnwrap(data["values"] as? [String: Any])
        XCTAssertNil(values["dict_version"])
        XCTAssertNil(values["bridge_origins"])
        return try XCTUnwrap(values["invite"] as? [String: Any])
    }
}
