import BridgeHost
@testable import Couli
import Foundation
import Router
import Trade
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
