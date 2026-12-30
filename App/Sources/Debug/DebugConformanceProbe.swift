#if DEBUG && !STAGING && targetEnvironment(simulator)
import BridgeHost
import Foundation
import Trade
import Web

/// 仅装在本机一致性测试页。协议、手势、强更、归属检查、异步结算和 WKWebView 仍走真实现。
/// 业务端口仅接受契约锁定版本的固定样例。不连接账号、相册、系统粘贴板、第三方或正式服务。
@MainActor
final class DebugConformanceProbe: BridgeServices {
    private let base: AppBridgeServices
    private let selection = DebugConformanceSelection.current
    let photo = DebugConformanceSelection.current.photo.map { DebugPhotoSession(scenario: $0) }
    private var writtenText: String?
    private var counts: [String: Int] = [:]

    init(web: AppWeb) {
        base = AppBridgeServices(web: web)
    }

    /// 只挂起业务任务。超时码和实际取消由真实宿主产生，不由测试服务代答。
    private func waitForCancellation(_ name: String) async -> Bool {
        let deadline = selection.named(name + "/timeout")
        let pending = name == "media.saveImage" && selection.named("nav.close/negative/close_while_pending")
        guard deadline || pending else { return false }
        count(name + ".started")
        do {
            try await Task.sleep(nanoseconds: 60_000_000_000)
            count(name + ".expired")
        } catch {
            count(name + ".cancelled")
        }
        return true
    }

    private func record(_ name: String, _ data: [String: Any] = [:]) -> BridgeOutcome {
        count(name)
        return .ok(data)
    }

    private func count(_ name: String) {
        counts[name, default: 0] += 1
        DebugConformanceResults.shared.probeCalls = counts.keys.sorted().map {
            "\($0)=\(counts[$0] ?? 0)"
        }.joined(separator: " ")
    }

    func env() -> [String: Any] {
        base.env()
    }

    func config(keys: [String]) -> BridgeOutcome {
        base.config(keys: keys)
    }

    func user(validity: BridgeCallValidity) async -> BridgeOutcome {
        guard validity.isValid, !Task.isCancelled else { return .fail(BridgeCode.nativeError) }
        if await waitForCancellation("auth.getUser") {
            return .fail(BridgeCode.nativeError)
        }
        return record("auth.getUser", [
            "uid": "local-conformance", "nickname": "", "avatar": "",
            "realname_status": "none", "phone_bound": false,
            "bindings": ["taobao": "unbound", "pdd": "unbound"],
        ])
    }

    func h5Token(readOnly: Bool, validity: BridgeCallValidity) async -> BridgeOutcome {
        guard validity.isValid, !Task.isCancelled else { return .fail(BridgeCode.nativeError) }
        if await waitForCancellation("auth.getH5Token") {
            return .fail(BridgeCode.nativeError)
        }
        // 仅核对结构的无效示例。与真实登录、会话、存储、续期和联网组件隔离。
        return record("auth.getH5Token", [
            "token": "example.invalid", "expire_at": "2000-01-01T00:00:00Z",
            "scope": readOnly ? "read_only" : "standard",
        ])
    }

    func signedRequest(
        method: String, path: String, bodyJson: String?, validity: BridgeCallValidity
    ) async -> BridgeOutcome {
        guard validity.isValid, !Task.isCancelled, method == "POST", path == "/v1/orders/claims",
              let bodyJson, AppWeb.object(bodyJson)?.isEmpty == true else { return .fail(BridgeCode.invalidParams) }
        if await waitForCancellation("net.signedRequest") {
            return .fail(BridgeCode.nativeError)
        }
        // 不提交业务。只验证空参数请求从 H5 送到了指定端口并能收到业务错误信封。
        return record("net.signedRequest", ["status": 400, "body": ["code": 10001, "message": "conformance"]])
    }

    func login() async -> BridgeOutcome {
        .fail(BridgeCode.notSupported)
    }

    func navOpen(route: String, paramsJson: String, readOnlyPagesOnly _: Bool) async -> BridgeOutcome {
        let name = route == "ProductDetail" ? "trade.openProduct" : "nav.open"
        if await waitForCancellation(name) {
            return .fail(BridgeCode.nativeError)
        }
        guard route == "ProductDetail", let params = AppWeb.object(paramsJson), Self.product(params) else {
            return .fail(BridgeCode.invalidParams)
        }
        return record("trade.openProduct", ["opened": true])
    }

    func clipboardWrite(text: String) -> BridgeOutcome {
        guard text == "conformance" else { return .fail(BridgeCode.invalidParams) }
        writtenText = text
        return record("clipboard.write")
    }

    func clipboardRead() async -> BridgeOutcome {
        if await waitForCancellation("clipboard.read") {
            return .fail(BridgeCode.nativeError)
        }
        guard let writtenText else { return .fail(BridgeCode.cancelled) }
        return record("clipboard.read", ["text": writtenText])
    }

    func setClipboardAutoDetect(enabled: Bool) -> BridgeOutcome {
        enabled ? .fail(BridgeCode.invalidParams) : record("clipboard.setAutoDetect")
    }

    func pushStatus() async -> BridgeOutcome {
        if await waitForCancellation("perm.getPushStatus") {
            return .fail(BridgeCode.nativeError)
        }
        return await base.pushStatus()
    }

    func requestPermission(type: String, isStillValid: @escaping @MainActor () -> Bool) async -> BridgeOutcome {
        guard isStillValid(), type == "photos" else { return .fail(BridgeCode.notSupported) }
        count("perm.request")
        if selection.named("perm.request/negative/photos_cancelled") {
            return .fail(BridgeCode.cancelled)
        }
        if selection.named("perm.request/negative/photos_granted") {
            return .ok(["granted": true])
        }
        if selection.named("perm.request/negative/photos_denied") {
            return .ok(["granted": false])
        }
        return .fail(BridgeCode.notSupported)
    }

    func track(name: String) -> BridgeOutcome {
        name == "conformance_probe" ? record("track.event") : .fail(BridgeCode.invalidParams)
    }

    func reportRejected(method _: String, code _: Int) {}
}

extension DebugConformanceProbe: BridgeTradeActions, BridgeImages, InviteSharing {
    private static let images = ["https://example.com/conformance.png"]
    static func product(_ params: [String: Any]) -> Bool {
        params["platform"] as? String == "taobao" && params["product_key"] as? String == "conformance-probe"
    }

    var hasCurrentPage: Bool {
        !Task.isCancelled
    }

    func openSupport(isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome {
        if await waitForCancellation("cs.open") {
            return .fail(BridgeCode.nativeError)
        }
        guard isCurrent() else { return .fail(BridgeCode.nativeError) }
        return record("cs.open", ["opened": false])
    }

    func openBrowser(_ url: String, isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome {
        guard isCurrent(), url == "https://example.com/conformance" else { return .fail(BridgeCode.notAllowed) }
        return record("ext.openBrowser")
    }

    func convertAndOpen(
        _ params: [String: Any], isCurrent: @escaping @MainActor () -> Bool
    ) async -> BridgeOutcome {
        guard isCurrent(), Self.product(params) else { return .fail(BridgeCode.invalidParams) }
        return record("trade.convertAndOpen", ["jumped": false, "step": "scheme"])
    }

    func authorizePlatform(
        _ platform: String, isCurrent: @escaping @MainActor () -> Bool
    ) async -> BridgeOutcome {
        guard isCurrent(), platform == "taobao" else { return .fail(BridgeCode.invalidParams) }
        return record("trade.authorize", ["status": "unbound"])
    }

    func previewImages(_ urls: [String], at index: Int) -> BridgeOutcome {
        guard urls == Self.images, index == 0 else { return .fail(BridgeCode.invalidParams) }
        return record("media.previewImage")
    }

    func closeImagePreview() {}

    func saveImages(_ urls: [String], isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome {
        if let photo {
            return await photo.save(urls, isCurrent: isCurrent)
        }
        guard isCurrent(), urls == Self.images else { return .fail(BridgeCode.invalidParams) }
        if await waitForCancellation("media.saveImage") {
            return .fail(BridgeCode.nativeError)
        }
        count("media.saveImage")
        let item: ShareImageResult = if selection.named("media.saveImage/negative/photos_denied") {
            .failed(.permissionDenied)
        } else if selection.named("media.saveImage/negative/photos_cancelled") {
            .cancelled
        } else if selection.named("media.saveImage/negative/native_error") {
            .failed(.decodeFailed)
        } else {
            .saved
        }
        return AppBridgeServices.result(ShareImageReport([item]))
    }

    func shareInvite(
        _ content: [String: Any], isCurrent: @escaping @MainActor () -> Bool
    ) async -> BridgeOutcome {
        guard isCurrent(), content["type"] as? String == "image", content["images"] as? [String] == Self.images else {
            return .fail(BridgeCode.invalidParams)
        }
        if selection.named("share.open/negative/cancelled") {
            count("share.open")
            return .fail(BridgeCode.cancelled)
        }
        return record("share.open", ["shared": false])
    }
}
#endif
