import BridgeHost
import Foundation
import SwiftUI
import UIKit

/// 只承接受信邀请页的系统分享。桥协议先做来源、会话、版本、链接形态和参数校验。
extension AppBridgeServices: InviteSharing {
    func shareInvite(_ content: [String: Any], isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome {
        guard let web, let container, web.routing.router.path.last?.route == "InviteShare",
              web.routing.router.path.last?.id == container, isCurrent() else { return .fail(BridgeCode.notSupported) }
        let active = { @MainActor [weak web] in
            isCurrent() && web?.routing.router.path.last?.id == container
        }
        let domains = WebConfigReader.shareDomains(configJson: web.configJson)
        let items: [Any]
        switch content["type"] as? String {
        case "link":
            guard let raw = content["url"] as? String, let title = content["title"] as? String,
                  let url = InviteShareURL.landing(raw, domains: domains) else { return .fail(BridgeCode.notAllowed) }
            let label = [title, content["desc"] as? String].compactMap(\.self).joined(separator: "\n")
            items = [label, url]
        case "image":
            guard let urls = content["images"] as? [String], urls.count == 1, let raw = urls.first,
                  let url = InviteShareURL.poster(raw, domains: domains, origins: web.config.store.trustedOrigins)
            else { return .fail(BridgeCode.notSupported) }
            guard let image = await InvitePosterLoader.image(url),
                  active() else { return .fail(BridgeCode.nativeError) }
            items = [image]
        default:
            return .fail(BridgeCode.notSupported)
        }
        guard active() else { return .fail(BridgeCode.nativeError) }
        return await web.invitePanel.show(items, for: container, isCurrent: active)
    }
}

/// 邀请入口只发自有域的邀请落地链接。海报可来自配置的自有域或已验签的可信站点。
enum InviteShareURL {
    static func landing(_ raw: String, domains: [String]) -> URL? {
        guard let url = https(raw), let host = url.host?.lowercased(), domains.contains(host),
              url.path.range(of: "^/i/[2-9A-HJ-NP-Z]{6}$", options: .regularExpression) != nil else { return nil }
        return url
    }

    static func poster(_ raw: String, domains: [String], origins: [String]) -> URL? {
        guard let url = https(raw), let host = url.host?.lowercased(),
              domains.contains(host) || origins.contains(where: { https($0)?.host?.lowercased() == host })
        else { return nil }
        return url
    }

    private static func https(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        return url
    }
}

/// 邀请海报保持原有 8 MiB 上限，与多图保存共用下载和解码检查。
private enum InvitePosterLoader {
    static func image(_ url: URL) async -> UIImage? {
        guard let data = try? await ShareImageDownload.fetch(url, limit: 8 * 1024 * 1024) else { return nil }
        return UIImage(data: data)
    }
}

/// 面板只从当前邀请页出示。取消、页面离开和桥失效均结算，旧回调不能完成后来的请求。
@MainActor
final class InviteSharePanel {
    weak var anchor: UIViewController?
    var container: UUID?
    private var ticket: UUID?
    private var continuation: CheckedContinuation<Bool, Never>?
    private weak var presented: UIActivityViewController?

    func show(_ items: [Any], for id: UUID, isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome {
        guard isCurrent(), container == id, let anchor, anchor.view.window != nil, !items.isEmpty,
              ticket == nil, anchor.presentedViewController == nil else { return .fail(BridgeCode.nativeError) }
        let attempt = UUID()
        ticket = attempt
        let completed = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
                presented = sheet
                sheet.excludedActivityTypes = [.saveToCameraRoll]
                sheet.popoverPresentationController?.sourceView = anchor.view
                sheet.popoverPresentationController?.sourceRect = anchor.view.bounds
                sheet.completionWithItemsHandler = { [weak self] _, done, _, _ in
                    Task { @MainActor in self?.finish(attempt, completed: done) }
                }
                anchor.present(sheet, animated: true)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(attempt) }
        }
        return isCurrent() ? .ok(["shared": completed]) : .fail(BridgeCode.cancelled)
    }

    func detach(_ host: UIViewController) {
        guard anchor === host else { return }
        if let ticket {
            cancel(ticket)
        }
        container = nil
        anchor = nil
    }

    private func cancel(_ attempt: UUID) {
        guard attempt == ticket else { return }
        presented?.dismiss(animated: false)
        finish(attempt, completed: false)
    }

    private func finish(_ attempt: UUID, completed: Bool) {
        guard ticket == attempt else { return }
        ticket = nil
        presented = nil
        continuation?.resume(returning: completed)
        continuation = nil
    }
}

struct InviteShareAnchor: UIViewControllerRepresentable {
    let panel: InviteSharePanel
    let id: UUID

    func makeCoordinator() -> InviteSharePanel {
        panel
    }

    func makeUIViewController(context _: Context) -> UIViewController {
        let host = UIViewController()
        host.view.isUserInteractionEnabled = false
        panel.anchor = host
        panel.container = id
        return host
    }

    func updateUIViewController(_: UIViewController, context _: Context) {}

    static func dismantleUIViewController(_ host: UIViewController, coordinator: InviteSharePanel) {
        coordinator.detach(host)
    }
}
