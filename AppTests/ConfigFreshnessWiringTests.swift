import ClientCore
@testable import Couli
import Foundation
import Trade
import XCTest

extension AppConfig {
    func confirmPurchaseForTest(file: StaticString = #filePath, line: UInt = #line) async {
        let body = """
        {"code":0,"msg":"","data":{"features":{
        "platform_status":{"taobao":"on","pdd":"not_launched"},"flags":{"agent.entry.visible":true}},
        "agent":{"enabled":true,"whitelist_only":true}}}
        """
        AppStubProtocol.install { _ in .json(status: 200, body: body) }
        startIfSettled(.settled)
        for _ in 0..<200 where !store.allowsTransactions {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(store.allowsTransactions, file: file, line: line)
    }
}

extension BridgeDisabledMethodsWebTests {
    func testNoFreshConfigRejectsWebTradeEvenWithAnActiveOverride() async throws {
        let app = makeSigned()
        let web = makeWeb(app)
        let trade = AppTrade(
            network: app.network, config: app.config, privacy: app.routing.privacy, routing: app.routing,
            login: app.login, credentialsReadable: { true }, track: { _, _ in }
        )
        web.trade = trade
        let source = TradePurchaseStatusSource(config: app.config, overrides: trade.overrides)
        trade.overrides.mark("taobao", status: "on")
        XCTAssertEqual(source.purchaseStatus(platform: "taobao"), "maintenance")
        XCTAssertEqual(trade.platformStatus("taobao"), "maintenance")
        let fixture = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, fixture)
        let input = ["product_key": "tb:test", "platform": "taobao"]
        let reply = try await fixture.call(host, method: "trade.convertAndOpen", params: input)
        XCTAssertEqual(reply["code"] as? Int, 90500)
        XCTAssertTrue(requests("POST", "/v1/links/convert").isEmpty)
        XCTAssertFalse(trade.transactionBusy)
        await app.loadConfig()
        XCTAssertEqual(source.purchaseStatus(platform: "taobao"), "on")
        XCTAssertEqual(trade.platformStatus("taobao"), "on")
        try app.config.store.clearForEnvironmentSwitch()
        XCTAssertEqual(source.purchaseStatus(platform: "taobao"), "maintenance")
    }
}
