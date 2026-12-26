#if DEBUG && !STAGING
import BridgeHost
import Foundation
import Router
import Web
import WebKit

/// 仅本机 XCUITest，要求同时启用假服务、假会话和禁止外跳。文档不能联网，点击由真实 WKWebView 手势识别。
enum DebugWebTradeFixture {
    static let enabled = Set([
        DebugFakeLoginServer.launchArgument, DebugFakeTrade.loggedInArgument,
        DebugJumpPorts.noExternalArgument, "-CouliTestWebPurchase",
    ]).isSubset(of: ProcessInfo.processInfo.arguments)
    static let origin = "https://trade.example.test"

    @MainActor
    static func controller(
        web: AppWeb, destination: RouteDestination, onClose: @escaping @MainActor () -> Void
    ) -> TrustedWebController? {
        guard enabled, destination.route == "Help" else { return nil }
        let page = web.makeTrustedController(
            url: nil, container: destination.id, protocolProvider: {
                BridgeProtocol(trustedOrigins: [origin], linkPatterns: [:], shareDomains: [])
            },
            caller: { [weak web] in
                web?.callerState(fromForceUpdatePage: false)
                    ?? BridgeCallerState(
                        privacy: BridgePrivacy.notDecided,
                        accountKey: nil,
                        update: BridgeUpdateState.unknown
                    )
            },
            onClose: onClose
        )
        web.routeLifetimes.register(destination) { [weak page] in page?.teardown() }
        return page
    }

    @MainActor
    static func startIfNeeded(_ page: TrustedWebController) -> Bool {
        guard enabled, page.host?.acceptsOrigin(origin) == true else { return false }
        if page.webView.url == nil {
            page.webView.loadHTMLString(html, baseURL: URL(string: origin + "/trade"))
        }
        return true
    }

    static let html = #"""
    <!doctype html><html lang="zh-CN"><head>
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta http-equiv="Content-Security-Policy"
          content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
    <title>网页购买测试</title>
    <style>body{font:18px system-ui;padding:20px}button{display:block;font:inherit;padding:12px;margin:16px 0}</style>
    </head><body><p id="attempts">本机测试</p>
    <button onclick="run('price')">变价商品</button>
    <button onclick="run('slow')">延迟商品</button>
    <button onclick="run('auth')">平台授权</button>
    <p id="status" role="status">等待点击</p>
    <a href="https://outside.invalid/example?from=sample">站外链接</a>
    <script>
      let seq = 0;
      async function run(action) {
        let status = document.getElementById('status');
        status.textContent = '处理中';
        const auth = action === 'auth';
        const params = {platform:'taobao'};
        if (!auth) params.product_key = 'tb:t-' + action;
        const r = await window.__REBATE_BRIDGE__.postMessage({
          v:1, id:'web-trade-' + (++seq), method:auth?'trade.authorize':'trade.convertAndOpen', params
        });
        // 原生遮罩不应让后面的网页收到第二次点击。只在这个无外联的调试页回显实际调用数。
        document.getElementById('attempts').textContent = '网页操作 ' + seq;
        status.textContent = r.code ? '返回码 ' + r.code : auth ? '授权 ' + r.data.status :
            '已处理 ' + r.data.jumped + ' ' + r.data.step;
      }
    </script></body></html>
    """#
}
#endif
