import BridgeHost
@testable import Couli
import Foundation
import Router
import Trade
import WebKit
import XCTest

extension BridgeDisabledMethodsWebTests {
    private func makeWebTrade(_ app: MeAppFixture, _ web: AppWeb) -> AppTrade {
        let trade = AppTrade(
            network: app.network, config: app.config, privacy: app.routing.privacy,
            routing: app.routing, login: app.login, credentialsReadable: { true }, track: { _, _ in }
        )
        web.trade = trade
        return trade
    }

    func testAuthorizeBridgeOnlyReturnsStatusAndIssuesNoPurchase() async throws {
        let app = makeSigned()
        await app.loadConfig()
        let web = makeWeb(app)
        let trade = makeWebTrade(app, web)
        defer { withExtendedLifetime((web, trade)) {} }
        let test = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, test)
        let path = "/v1/unions/bindings"
        script.ok("GET " + path, #"{"items":[{"platform":"taobao","status":"active","extra":"omitted"}]}"#)
        let reply = try await test.call(host, method: "trade.authorize", params: ["platform": "taobao"])
        XCTAssertEqual(reply["code"] as? Int, 0)
        XCTAssertEqual(reply["data"] as? [String: String], ["status": "active"])
        let other = try await test.call(host, method: "trade.authorize", params: ["platform": "jd"])
        XCTAssertEqual(other["code"] as? Int, 90001)
        XCTAssertEqual(requests("GET", path).count, 1)
        XCTAssertTrue(requests("POST", "/v1/links/convert").isEmpty)
        XCTAssertFalse(trade.transactionBusy)
        app.router.open(RouteRequest(route: "Settings", from: .inApp))
        let covered = try await test.call(host, method: "trade.authorize", params: ["platform": "taobao"])
        XCTAssertEqual(covered["code"] as? Int, 90500)
        XCTAssertEqual(requests("GET", path).count, 1)
    }

    func testAuthorizeBridgeInvalidatingDocumentCancelsRequestAndReleasesOwner() async throws {
        let app = makeSigned()
        await app.loadConfig()
        let web = makeWeb(app)
        let trade = makeWebTrade(app, web)
        defer { withExtendedLifetime(web) {} }
        let test = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, test)
        let path = "/v1/unions/bindings"
        script.on("GET " + path, .hold)
        let reply = try await test.call(host, method: "trade.authorize", params: ["platform": "pdd"]) {
            await waitUntil("未发起授权查询") { !self.requests("GET", path).isEmpty }
            XCTAssertTrue(trade.transactionBusy)
            let other = AppBridgeServices(web: web, container: app.router.path.last?.id)
            let duplicate = await other.authorizePlatform("taobao", isCurrent: { true })
            XCTAssertEqual(duplicate.code, BridgeCode.tradeBusy)
            XCTAssertNil(duplicate.data)
            host.invalidate()
        }
        XCTAssertEqual(reply["code"] as? Int, 90500)
        await waitUntil("网页销毁后未释放交易") { !trade.transactionBusy }
        XCTAssertEqual(requests("GET", path).count, 1)
    }

    func testAuthorizeBridgeReadOnlyOrBackgroundNeverStarts() async throws {
        let app = makeSigned()
        await app.loadConfig()
        let web = makeWeb(app)
        let trade = makeWebTrade(app, web)
        defer { withExtendedLifetime(web) {} }
        let test = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let readOnly = try pageHost(app, web, test, update: BridgeUpdateState.unknown)
        let reply = try await test.call(readOnly, method: "trade.authorize", params: ["platform": "taobao"])
        XCTAssertEqual(reply["code"] as? Int, 90500)
        let host = try pageHost(app, web, test)
        trade.sceneChanged(active: false)
        let stopped = try await test.call(host, method: "trade.authorize", params: ["platform": "taobao"])
        XCTAssertEqual(stopped["code"] as? Int, 90500)
        XCTAssertTrue(requests("GET", "/v1/unions/bindings").isEmpty)
        XCTAssertFalse(trade.transactionBusy)
    }
}

extension BridgeDisabledMethodsWebTests {
    private var productParams: [String: String] {
        ["platform": "jd", "product_key": "jd:some-id", "item_ref": "F+/:z==", "spm": "trusted"]
    }

    private var conversionPath: String {
        "/v1/links/convert"
    }

    private func prepareConversion(priceChanged: Bool) {
        // 空外跳地址让系统端口不发送任何真实请求。确认和签名仍走生产代码。
        let data = #"""
        {"attempt_id":"a","link_id":"from_server","price_changed":FLAG,"old_final_price_fen":5410,
        "new_final_price_fen":5940,"availability":"ok","new_rebate_min_fen":120,"new_rebate_max_fen":230,
        "jump":{"primary":{"type":"scheme","value":""},"fallbacks":[],"expire_at":"2099-10-01T01:00:00Z"}}
        """#.replacingOccurrences(of: "FLAG", with: priceChanged ? "true" : "false")
        script.ok("POST " + conversionPath, data)
        script.ok("GET /v1/me/tips", #"{"jump_tip":{"jd":"2026-10-01T12:00:00Z"}}"#)
    }

    func testConvertSignedRequestRespondsWithContractOnlyAndNeverLaunchesInput() async throws {
        let app = makeSigned()
        await app.loadConfig()
        let web = makeWeb(app)
        let trade = makeWebTrade(app, web)
        defer { withExtendedLifetime((web, trade)) {} }
        let test = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, test)
        prepareConversion(priceChanged: false)
        let reply = try await test.call(host, method: "trade.convertAndOpen", params: productParams)
        XCTAssertEqual(reply["code"] as? Int, 0)
        let data = try XCTUnwrap(reply["data"] as? [String: Any])
        XCTAssertEqual(Set(data.keys), ["jumped", "step"])
        XCTAssertEqual(data["jumped"] as? Bool, false)
        XCTAssertEqual(data["step"] as? String, "scheme")
        let post = try XCTUnwrap(requests("POST", conversionPath).first)
        var expected = productParams
        expected["scene"] = "h5"
        expected["installed"] = "unknown"
        XCTAssertEqual(post.json as? [String: String], expected)
        XCTAssertNotNil(post.header("Idempotency-Key"))
        XCTAssertNotNil(post.header("X-Sign"))
        XCTAssertNil(web.pageTrade.active)
        XCTAssertFalse(trade.transactionBusy)
    }

    func testConvertConfirmationBlocksDifferentProductAndPageCancellationSettles() async throws {
        let app = makeSigned()
        await app.loadConfig()
        let web = makeWeb(app)
        let trade = makeWebTrade(app, web)
        defer { withExtendedLifetime((web, trade)) {} }
        let test = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, test)
        prepareConversion(priceChanged: true)
        let reply = try await test.call(host, method: "trade.convertAndOpen", params: productParams) {
            await waitUntil("应等待价格确认") { web.pageTrade.active?.controller.state.dialog != nil }
            let controller = try XCTUnwrap(web.pageTrade.active?.controller)
            let helper = AppBridgeServices(web: web, container: app.router.path.last?.id)
            let other = await helper.convertAndOpen(["platform": "jd", "product_key": "jd:other"], isCurrent: { true })
            XCTAssertEqual(other.code, BridgeCode.tradeBusy)
            XCTAssertTrue(trade.transactionBusy)
            XCTAssertNotNil(trade.sensitiveOverlay)
            controller.dismissDialog(controller.state.dialogTicket)
        }
        XCTAssertEqual(reply["code"] as? Int, 90004)
        XCTAssertEqual(requests("POST", conversionPath).count, 1)
        XCTAssertTrue(requests("GET", "/v1/me/tips").isEmpty)
        XCTAssertNil(web.pageTrade.active)
        XCTAssertFalse(trade.transactionBusy)
    }

    func testClosingWebPageDuringConversionInvalidatesPlan() async throws {
        let app = makeSigned()
        await app.loadConfig()
        let web = makeWeb(app)
        let trade = makeWebTrade(app, web)
        defer { withExtendedLifetime((web, trade)) {} }
        let test = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, test)
        script.on("POST " + conversionPath, .hold)
        let reply = try await test.call(host, method: "trade.convertAndOpen", params: productParams) {
            await waitUntil("应发起转链") { !self.requests("POST", self.conversionPath).isEmpty }
            app.router.open(RouteRequest(route: "Settings", from: .inApp))
        }
        XCTAssertEqual(reply["code"] as? Int, 90500)
        XCTAssertNil(web.pageTrade.active)
        XCTAssertFalse(trade.transactionBusy)
        XCTAssertTrue(requests("GET", "/v1/me/tips").isEmpty)
    }

    func testConvertRejectsUntrustedMismatchOrMixedInputBeforeRequest() async throws {
        let app = makeSigned()
        let web = makeWeb(app)
        let trade = makeWebTrade(app, web)
        defer { withExtendedLifetime((web, trade)) {} }
        let test = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, test)
        let config = #"""
        {"link_patterns":{"version":"trade-test","rules":[
          {"platform":"jd","category":"product","hosts":["shop.example.test"],"path_patterns":[]}
        ]}}
        """#
        script.ok("GET /v1/config", config)
        app.config.startIfSettled(.settled)
        await waitUntil("需要有效商品链接规则") { web.linkPatternsJson?.contains("trade-test") == true }
        let service = AppBridgeServices(web: web, container: app.router.path.last?.id)
        let good = "https://shop.example.test/product?sku=1"
        XCTAssertEqual(service.conversionRequest(["url": good + "#discard"]),
                       PageConversion(input: .url(good), platform: "jd", spm: nil))
        for input in [
            ["product_key": "jd:a", "url": good], ["url": good, "item_ref": "abc"],
            ["url": good, "platform": "taobao"], ["url": "https://bad.example.test/product"],
            ["url": "https://user@shop.example.test/product"], ["url": "app://shop.example.test/product"],
            ["url": "https://shop.example.test:1234/product"],
        ] {
            let reply = try await test.call(host, method: "trade.convertAndOpen", params: input)
            XCTAssertEqual(reply["code"] as? Int, 90002)
        }
        XCTAssertTrue(requests("POST", conversionPath).isEmpty)
    }

    func testWebKitTradeMethodsRequireRecentNativeTap() async throws {
        let app = makeSigned()
        try await setConfig(app, disabled: [])
        let web = await readyWeb(app)
        let trade = makeWebTrade(app, web)
        app.router.open(RouteRequest(route: "Help", from: .inApp))
        let controller = web.makeTrustedController(
            url: nil, fromForceUpdatePage: false, container: try XCTUnwrap(app.router.path.last?.id), onClose: {}
        )
        let window = host(controller.webView)
        defer {
            window.isHidden = true
            controller.teardown()
            withExtendedLifetime((web, trade)) {}
        }
        let view = controller.webView
        let base = try XCTUnwrap(URL(string: DisabledMethodsFixture.origin + "/trade"))
        view.loadHTMLString("<!doctype html><title>Trade</title>", baseURL: base)
        await waitUntil("可信页面应加载") { !view.isLoading && view.url == base }
        for name in ["trade.convertAndOpen", "trade.authorize"] {
            try await expectHas(view, method: name, expected: true)
            let value = try await view.callAsyncJavaScript(
                "return await window.__REBATE_BRIDGE__.postMessage({v:1,id:name,method:name,params:params});",
                arguments: ["name": name, "params": name == "trade.authorize" ? ["platform": "taobao"] : productParams],
                in: nil, contentWorld: .page
            )
            let reply = try XCTUnwrap(value as? [String: Any])
            XCTAssertEqual(reply["code"] as? Int, 90404)
        }
        XCTAssertTrue(requests("POST", conversionPath).isEmpty)
        XCTAssertTrue(requests("GET", "/v1/unions/bindings").isEmpty)
    }
}
