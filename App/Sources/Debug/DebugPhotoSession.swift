#if DEBUG && !STAGING && targetEnvironment(simulator)
import BridgeHost
import ClientCore
import Foundation
import Trade
import Web
import WebKit

/// APP-04 的独立本机样例。仅为单次启动选定的一页保存计数，既不调用 Photos，也不请求图片地址。
@MainActor
final class DebugPhotoSession: NSObject, WKScriptMessageHandlerWithReply {
    typealias Object = [String: Any]
    let scenario: DebugConformanceSelection.Photo
    private let urls = (0..<3).map { "https://example.com/conformance-\($0).png" }
    private weak var controller: TrustedWebController?
    private var stopped = false
    private var host = ""
    private var requests: [String] = []
    private var native: [Object] = []
    private var web: [Object] = []
    private var prompts: [String] = []
    private var ask = 0
    private var fetched: [Int] = []
    private var written: [Int] = []
    private var saved: [Int] = []
    private var late = 0
    private var grant: CheckedContinuation<Void, Never>?

    init(scenario: DebugConformanceSelection.Photo) {
        self.scenario = scenario
    }

    /// 只包裹此页的 WebKit 通道，原消息、frameInfo 和原控制器的回包保持不变。
    func attach(to controller: TrustedWebController) {
        let results = DebugConformanceResults.shared
        results.photoSession = self
        self.controller = controller
        let content = controller.webView.configuration.userContentController
        let channel = "rebate"
        content.removeScriptMessageHandler(forName: channel, contentWorld: .page)
        content.addScriptMessageHandler(self, contentWorld: .page, name: channel)
    }

    func userContentController(
        _ sender: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard let controller else {
            replyHandler(nil, "invalid")
            return
        }
        let id = exampleID(message)
        if let id {
            requests.append(id)
        }
        controller.userContentController(sender, didReceive: message) { [weak self] value, error in
            replyHandler(value, error)
            guard let self, let id, let text = value as? String, let reply = AppWeb.object(text),
                  reply["id"] as? String == id else { return }
            native.append(reply)
            publish()
        }
    }

    private func exampleID(_ message: WKScriptMessage) -> String? {
        guard message.frameInfo.isMainFrame, message.webView === controller?.webView,
              isLocalPage, let raw = message.body as? String else { return nil }
        let envelope = BridgeProtocol.parseStructure(raw: raw)
        switch (envelope.id, envelope.method) {
        case ("photo-save", "media.saveImage"), ("photo-close", "nav.close"):
            return envelope.id
        default:
            return nil
        }
    }

    private var isLocalPage: Bool {
        guard !stopped, let base = DebugBridgeConformance.pageURL else { return false }
        return controller?.webView.url == DebugConformanceSelection.current.target(base)
    }

    func save(_ requested: [String], isCurrent: @escaping ShareAlbum.Current) async -> BridgeOutcome {
        guard isCurrent(), isLocalPage, requested == urls, ask == 0 else {
            return .fail(BridgeCode.invalidParams)
        }
        let inputs = urls.compactMap(URL.init(string:)).map(SharePhotoWriter.Input.remote)
        let writer = SharePhotoWriter(ask: { _ in await self.permission() }, fetch: { url, _ in
            try self.download(url)
        }, write: { data in self.writeImage(data) })
        let report = await writer.save(inputs, isCurrent: isCurrent)
        // 迟到权限返回后还要等真实写入器完成取消处理，读到标志时已不再有后续下载或写入。
        if scenario == .closing, stopped, ask == 1, grant == nil {
            late += 1
            publish()
        }
        return AppBridgeServices.result(report)
    }

    private func permission() async -> PermissionResult {
        ask += 1
        publish()
        if scenario == .closing {
            await withCheckedContinuation { grant = $0 }
        }
        let result = switch scenario {
        case .denied: PermissionResultRaw.denied
        case .cancelled: PermissionResultRaw.cancelled
        case .granted, .partial, .failed, .closing: PermissionResultRaw.granted
        }
        return PermissionResult(permission: "photos", resultRaw: result)
    }

    func resumeGrant() {
        guard stopped, let grant else { return }
        self.grant = nil
        grant.resume()
    }

    private func download(_ url: URL) throws -> Data {
        guard let index = urls.firstIndex(of: url.absoluteString) else { throw ShareImageIssue.downloadFailed }
        fetched.append(index)
        publish()
        if scenario == .failed || (scenario == .partial && index == 1) {
            throw ShareImageIssue.downloadFailed
        }
        return Data([UInt8(index)])
    }

    private func writeImage(_ data: Data) -> ShareImageResult {
        guard let first = data.first, data.count == 1, urls.indices.contains(Int(first)) else {
            return .failed(.decodeFailed)
        }
        written.append(Int(first))
        saved.append(Int(first))
        publish()
        return .saved
    }

    func stopObserving() {
        stopped = true
    }

    /// 页面只读回它实际收到的响应和显示的反馈，页面销毁后不再轮询或补造终态。
    func observePage() async {
        // 此时 SwiftUI 已挂载弹层，初始化状态不能在生成视图期间发布。
        let results = DebugConformanceResults.shared
        if !results.photoLabel.isEmpty {
            results.photoLabel = ""
        }
        if !results.pageHost.isEmpty {
            results.pageHost = ""
        }
        let script = "JSON.stringify(window.__PHOTO_OBSERVATION__ || null)"
        while !Task.isCancelled, !stopped {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, isLocalPage,
                  let text = try? await controller?.webView.evaluateJavaScript(script) as? String,
                  !Task.isCancelled, isLocalPage, text.utf8.count < 8192,
                  let page = AppWeb.object(text), let name = page["host"] as? String,
                  ["standalone", "overlay"].contains(name),
                  let replies = page["web"] as? [Object], let keys = page["prompts"] as? [String] else { continue }
            host = name
            web = replies
            prompts = keys
            publish()
        }
    }

    private func publish() {
        guard !host.isEmpty else { return }
        let state: Object = [
            "scenario": scenario.rawValue, "host": host, "requests": requests, "native": native, "web": web,
            "ask": ask, "fetch": fetched, "write": written, "saved": saved, "late": late, "prompts": prompts,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return }
        guard let text = String(data: data, encoding: .utf8) else { return }
        let results = DebugConformanceResults.shared
        if results.photoLabel != text {
            results.photoLabel = text
        }
        if results.pageHost != host {
            results.pageHost = host
        }
    }
}
#endif
