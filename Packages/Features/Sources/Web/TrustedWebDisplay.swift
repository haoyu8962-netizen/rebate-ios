import BridgeHost
import Foundation
import WebKit

/// 取本窗口实际采用的外观和系统正文字号，不从设备标识或本地存储推测。
struct TrustedWebDisplay: Equatable {
    let dark: Bool
    let fontPercent: Int

    init(dark: Bool, scaledBodyPercent: CGFloat) {
        self.dark = dark
        fontPercent = scaledBodyPercent.isFinite && scaledBodyPercent > 0
            ? Int(min(200, max(1, scaledBodyPercent.rounded()))) : 100
    }
}

extension TrustedWebController {
    func setDisplay(_ display: TrustedWebDisplay) {
        guard !isTornDown, display != currentDisplay else { return }
        currentDisplay = display
        applyDisplayToDocument()
    }

    /// 当前桥契约尚未包含外观字段。可信 H5 的文字令牌以 rem 为单位，颜色令牌读取 data-theme。
    /// 只改主文档根样式，不缩放整个视口、不重载、不开放新桥方法。提交、前进后退及加载结束时重新同步。
    func applyDisplayToDocument() {
        guard let display = currentDisplay, !isTornDown, !isAuthIsolated, !methodsSync.navigating,
              let url = webView.url, isTrustedDocument(url), !AuthPages.isAuthPage(url.absoluteString),
              let origin = WebContainerSupport.webOrigin(of: url),
              origin == WebContainerSupport.webOrigin(of: committedURL) else { return }
        // 调用排队期间可能发生导航。WebKit 再核对实际文档的 origin，参数作为数据传递。
        webView.callAsyncJavaScript(
            """
            const root = document.documentElement;
            if (!root || window !== window.top || location.origin !== expectedOrigin) return;
            if (root.getAttribute("data-theme") !== scheme) root.setAttribute("data-theme", scheme);
            if (root.style.colorScheme !== scheme) root.style.colorScheme = scheme;
            if (root.style.fontSize !== size) root.style.fontSize = size;
            """,
            arguments: [
                "expectedOrigin": origin, "scheme": display.dark ? "dark" : "light",
                "size": "\(display.fontPercent)%",
            ],
            in: nil, in: .defaultClient, completionHandler: nil
        )
    }
}
