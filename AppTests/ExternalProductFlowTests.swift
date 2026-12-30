import BridgeHost
@testable import Couli
import Foundation
import Router
@testable import Web
import XCTest

extension BridgeDisabledMethodsWebTests {
    private static let parse = "POST /v1/inputs/parse"
    private static let item = "https://item.taobao.example.test/item?id=567%2B1#private"
    private static let parsed = #"""
    {"results":[{"hit":{"platform":"taobao","kind":"link","raw":"ignored"},"card":{
      "platform":"taobao","product_key":"tb:t-567","item_ref":"signed/%2B+?=a:b"}}]}
    """#

    private func productWeb(_ app: MeAppFixture, enabled: Bool = true) async throws -> (AppWeb, UUID) {
        let web = await configuredForProducts(app, enabled: enabled)
        app.router.open(RouteRequest(
            route: RoutePolicy.externalPage, values: ["url": .string("https://news.example.test/a")], from: .inApp
        ))
        XCTAssertEqual(app.router.path.last?.route, RoutePolicy.externalPage)
        return try (web, XCTUnwrap(app.router.path.last?.id))
    }

    private func configuredForProducts(_ app: MeAppFixture, enabled: Bool) async -> AppWeb {
        let web = makeWeb(app)
        let config = """
        {"features":{"flags":{"external_page.product_intercept":\(enabled)}},
        "link_patterns":{"version":"ext-test","rules":[
        {"platform":"taobao","category":"product","hosts":["item.taobao.example.test"],"path_patterns":["^/item$"]},
        {"platform":"taobao","category":"union_host","hosts":["taobao.example.test"],"path_patterns":[]}
        ]}}
        """
        script.ok("GET /v1/config", config)
        app.config.startIfSettled(.settled)
        await waitUntil("配置未生效") { web.linkPatternsJson?.contains("ext-test") == true }
        return web
    }

    func testExternalProductParsesOnceStripsFragmentAndWaitsForCTA() async throws {
        let app = makeSigned()
        let (web, id) = try await productWeb(app)
        let controller = web.makeExternalController(url: URL(string: Self.item), container: id, onClose: {})
        defer { controller.teardown() }
        script.on(Self.parse, .hold)
        controller.start()
        let table = web.externalPolicy.table(json: web.linkPatternsJson)
        XCTAssertFalse(controller.decide(
            url: Self.item, frame: .newWindow, isMainFrame: false, isNewWindow: true, table: table
        ))
        await waitUntil("应识别商品链接") { !WalletStubProtocol.heldIds.isEmpty }
        let record = try XCTUnwrap(requests("POST", "/v1/inputs/parse").first)
        XCTAssertEqual(AppWeb.object(record.body) as? [String: String], [
            "text": "https://item.taobao.example.test/item?id=567%2B1", "scene": "search",
        ])
        XCTAssertNil(controller.webView.url)
        XCTAssertEqual(app.router.path.last?.id, id)
        WalletStubProtocol.release(record.id, with: .envelope(code: 0, data: Self.parsed, headers: [:]))
        await waitUntil("应打开原生商品详情") { app.router.path.last?.route == "ProductDetail" }
        let detail = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(detail.params, [
            "product_key": .string("tb:t-567"), "platform": .string("taobao"), "item_ref": .string("signed/%2B+?=a:b"),
        ])
        XCTAssertEqual(AppSearchSpm.detail(detail, path: app.router.path), "external_page.bottom.buy")
        XCTAssertEqual(AppSearchSpm.detail(detail, path: [detail]), AppSearchSpm.productBottom)
        XCTAssertEqual(requests("POST", "/v1/inputs/parse").count, 1)
        XCTAssertTrue(requests("POST", "/v1/links/convert").isEmpty)
        XCTAssertNil(controller.notice)
    }

    func testExternalProductOnlyAcceptsOneDefiniteSamePlatformResult() async throws {
        let app = makeSigned()
        let (web, id) = try await productWeb(app)
        let hit = #"{"platform":"taobao","kind":"link","raw":"ignored"}"#
        let row = #"{"hit":\#(hit),"card":{"platform":"taobao","product_key":"abc","item_ref":null}}"#
        for data in [
            "{}", #"{"results":[]}"#, #"{"results":[\#(row),\#(row)]}"#,
            #"{"results":[{"hit":\#(hit),"error_code":30132}]}"#,
            Self.parsed.replacingOccurrences(of: "taobao", with: "jd"),
            Self.parsed.replacingOccurrences(of: #""tb:t-567""#, with: "null"),
            Self.parsed.replacingOccurrences(of: "tb:t-567", with: "q"),
            Self.parsed.replacingOccurrences(of: "signed/%2B+?=a:b", with: String(repeating: "a", count: 1025)),
        ] {
            script.ok(Self.parse, data)
            let result = await web.productIntent(url: Self.item, platform: "taobao", container: id).value
            XCTAssertEqual(result, .unresolved)
            XCTAssertEqual(app.router.path.last?.id, id)
        }
        script.ok(Self.parse, #"{"results":[\#(row)]}"#)
        let success = await web.productIntent(url: Self.item, platform: "taobao", container: id).value
        XCTAssertEqual(success, .opened)
        XCTAssertNil(app.router.path.last?.params["item_ref"])
    }

    func testExternalProductRequiresEnabledMatchingRuleAndCurrentContainer() async throws {
        let app = makeSigned()
        let (web, id) = try await productWeb(app)
        for (url, platform, page) in [
            (Self.item, "jd", id), (Self.item, "taobao", UUID()),
            ("https://unknown.example.test/item", "taobao", id), (
                "https://x@item.taobao.example.test/item",
                "taobao",
                id
            ),
            (Self.item.replacingOccurrences(of: "#private", with: String(repeating: "x", count: 4000)), "taobao", id),
        ] {
            _ = await web.productIntent(url: url, platform: platform, container: page).value
        }
        let controller = web.makeExternalController(url: nil, container: id, onClose: {})
        defer { controller.teardown() }
        XCTAssertFalse(controller.decide(
            url: Self.item, frame: .subframe, isMainFrame: false, isNewWindow: false,
            table: web.externalPolicy.table(json: web.linkPatternsJson)
        ))
        XCTAssertEqual(controller.notice, .blocked)
        XCTAssertTrue(requests("POST", "/v1/inputs/parse").isEmpty)
    }

    func testExternalProductFlagOffDoesNotSend() async throws {
        let app = makeSigned()
        let (web, id) = try await productWeb(app, enabled: false)
        let controller = web.makeExternalController(url: URL(string: Self.item), container: id, onClose: {})
        defer { controller.teardown() }
        controller.start()
        XCTAssertEqual(controller.notice, .blocked)
        XCTAssertNil(controller.productTask)
        XCTAssertTrue(requests("POST", "/v1/inputs/parse").isEmpty)
    }

    func testExternalProductDoesNotJumpAfterLeavingOrChangingAccount() async throws {
        let app = makeSigned()
        let (web, id) = try await productWeb(app)
        script.on(Self.parse, .hold)
        for changeAccount in [false, true] {
            let task = web.productIntent(url: Self.item, platform: "taobao", container: id)
            await waitUntil("等待识别发送") { !WalletStubProtocol.heldIds.isEmpty }
            let request = try XCTUnwrap(WalletStubProtocol.heldIds.first)
            if changeAccount {
                try app.switchAccount(to: "user-b")
            } else {
                app.router.open(RouteRequest(route: "Settings", from: .inApp))
                app.router.path.removeLast()
            }
            WalletStubProtocol.release(request, with: .envelope(code: 0, data: Self.parsed, headers: [:]))
            let result = await task.value
            XCTAssertEqual(result, .abandoned)
            XCTAssertNotEqual(app.router.path.last?.route, "ProductDetail")
        }
    }

    func testExternalProductTeardownCancelsAndRetryAfterSuppressesNextRequest() async throws {
        let app = makeSigned()
        let (web, id) = try await productWeb(app)
        let controller = web.makeExternalController(url: URL(string: Self.item), container: id, onClose: {})
        script.on(Self.parse, .hold)
        controller.start()
        let task = try XCTUnwrap(controller.productTask)
        await waitUntil("等待识别发送") { !WalletStubProtocol.heldIds.isEmpty }
        let request = try XCTUnwrap(WalletStubProtocol.heldIds.first)
        controller.teardown()
        WalletStubProtocol.release(request, with: .envelope(code: 0, data: Self.parsed, headers: [:]))
        let result = await task.value
        XCTAssertEqual(result, .abandoned)
        XCTAssertNil(controller.notice)
        XCTAssertEqual(app.router.path.last?.id, id)
        script.fail(Self.parse, 42901, headers: ["Retry-After": "60"])
        let other = web.makeExternalController(url: URL(string: Self.item), container: id, onClose: {})
        defer { other.teardown() }
        other.start()
        await waitUntil("限流留在原页提示") { other.notice == .productUnresolved }
        XCTAssertTrue(web.productGate.active)
        _ = await web.productIntent(url: Self.item, platform: "taobao", container: id).value
        XCTAssertEqual(requests("POST", "/v1/inputs/parse").count, 2)
    }

    func testWebKitExternalProductGetsResolvedByApiWithoutLoadingMerchantPage() async throws {
        let app = makeSigned()
        let (web, id) = try await productWeb(app)
        let controller = web.makeExternalController(url: nil, container: id, onClose: {})
        let view = controller.webView
        let window = host(view)
        defer {
            window.isHidden = true
            controller.teardown()
        }
        script.on(Self.parse, .envelope(code: 30132, data: "null", headers: [:]),
                  .envelope(code: 0, data: Self.parsed, headers: [:]))
        let base = try XCTUnwrap(URL(string: "https://news.example.test/article"))
        view.loadHTMLString("<title>fixture</title><a id='item' href='\(Self.item)'>detail</a>", baseURL: base)
        await waitUntil("需要本地测试页面") { !view.isLoading && view.url == base }
        let click = "document.getElementById('item').click(); true"
        _ = try await view.evaluateJavaScript(click)
        await waitUntil("识别失败时留在原文档") { controller.notice == .productUnresolved }
        XCTAssertEqual(view.url, base)
        XCTAssertEqual(app.router.path.last?.id, id)
        _ = try await view.evaluateJavaScript(click)
        await waitUntil("重试可打开原生详情") { app.router.path.last?.route == "ProductDetail" }
        XCTAssertEqual(view.url, base)
        XCTAssertNil(controller.notice)
        XCTAssertEqual(requests("POST", "/v1/inputs/parse").count, 2)
        XCTAssertTrue(requests("POST", "/v1/links/convert").isEmpty)
    }

    func testBasicModeDoesNotSubmitProductUrlsEvenWhenEnabled() async {
        let app = make(account: nil, decision: "basic_mode")
        let web = await configuredForProducts(app, enabled: true)
        let id = UUID()
        XCTAssertTrue(web.interceptProducts)
        // 基本模式下 Router 已拒绝打开第三方页。即使尚有存量容器也必须在解析前拦截。
        let controller = web.makeExternalController(url: URL(string: Self.item), container: id, onClose: {})
        defer { controller.teardown() }
        controller.start()
        XCTAssertEqual(controller.notice, .blocked)
        XCTAssertNil(controller.productTask)
        XCTAssertTrue(requests("POST", "/v1/inputs/parse").isEmpty)
    }

    func testExternalProductRevalidatesRulesBeforeAcceptingResponse() async throws {
        let app = makeSigned()
        let (web, id) = try await productWeb(app)
        script.on(Self.parse, .hold)
        let task = web.productIntent(url: Self.item, platform: "taobao", container: id)
        await waitUntil("等待识别发送") { !WalletStubProtocol.heldIds.isEmpty }
        let request = try XCTUnwrap(WalletStubProtocol.heldIds.first)
        script.ok("GET /v1/config", #"{"features":{"flags":{"external_page.product_intercept":false}}}"#)
        app.config.store.onForeground()
        await waitUntil("运行中开关关闭") { !web.interceptProducts }
        WalletStubProtocol.release(request, with: .envelope(code: 0, data: Self.parsed, headers: [:]))
        let outcome = await task.value
        XCTAssertEqual(outcome, .abandoned)
        XCTAssertEqual(app.router.path.last?.id, id)
    }
}
