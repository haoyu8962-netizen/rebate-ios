@testable import Couli
import Foundation
import Router
import XCTest

/// 登录页「登录遇到问题」「收不到验证码？」用例的公共部分（BR-TEXT-14 表 C、BR-ID-04 细则）。
/// 配置只走生产路径：假服务回 `GET /v1/config`，真实 AppConfig 拉到后，由真实 AppLogin.pageConfig 的 onHelp 使用。
@MainActor
enum LoginHelpLinkRig {
    static let help = "Help"

    static func target(_ article: String) -> [String: Any] {
        ["route": help, "params": ["article_id": article]]
    }

    /// 配置报文。`links` 整块替换 `help_links`。
    static func config(links: [String: Any]) throws -> String {
        let data = Data(MeSamples.config.utf8)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["help_links"] = links
        return MeSamples.json(object)
    }

    /// 与 CouliApp 相同的接法：login.agentConfig = config，然后冷启动拉取。
    static func start(_ fixture: MeAppFixture, script: WalletScript, links: [String: Any]) async throws {
        try script.ok("GET /v1/config", config(links: links))
        fixture.login.agentConfig = fixture.config
        fixture.config.startIfSettled(.settled)
        await waitUntil("首次配置没有确认") { fixture.config.store.appliedFetchId > 0 }
    }

    /// 服务端改了配置，同一个 AppConfig 重新拉取。
    static func apply(_ links: [String: Any], to fixture: MeAppFixture, script: WalletScript) async throws {
        try script.ok("GET /v1/config", config(links: links))
        let issued = fixture.config.store.issuedFetchId
        fixture.config.requestFresh()
        await waitUntil("新配置没有生效") { fixture.config.store.appliedFetchId > issued }
    }

    /// 栈顶是本次打开的帮助页，下面的页面原样保留。`article` 为 nil 表示帮助中心首页（不带任何参数）。
    static func assertHelp(
        _ article: String?, above base: [RouteDestination], in router: Router, _ when: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(router.path.map(\.route), base.map(\.route) + [help], "\(when)：应恰好打开一个帮助页",
                       file: file, line: line)
        XCTAssertEqual(Array(router.path.prefix(base.count)), base, "\(when)：下面的页面实例不能变",
                       file: file, line: line)
        let expected: [String: JSONValue] = article.map { ["article_id": .string($0)] } ?? [:]
        XCTAssertEqual(router.path.last?.params, expected, "\(when)：帮助页参数", file: file, line: line)
    }
}
