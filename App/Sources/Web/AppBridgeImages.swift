import BridgeHost
import Foundation
import Generated
import Product
import SwiftUI
import Trade
import UIKit

/// 仅受信页面的当前文档可启动图片操作。图片地址另按配置的自有域和已验签来源逐一核对。
extension AppBridgeServices: BridgeImages {
    func previewImages(_ urls: [String], at index: Int) -> BridgeOutcome {
        guard let web, let container, web.pageTrade.active == nil, web.routing.router.path.last?.id == container else {
            return .fail(BridgeCode.nativeError)
        }
        guard let targets = mediaTargets(urls) else { return .fail(BridgeCode.notAllowed) }
        return web.imagePreview.open(container: container, urls: targets, index: index)
    }

    func closeImagePreview() {
        if let container {
            web?.imagePreview.close(container: container)
        }
    }

    func saveImages(_ urls: [String], isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome {
        guard let web, let container, web.pageTrade.active == nil, web.routing.router.path.last?.id == container,
              web.imagePreview.active == nil, isCurrent() else { return .fail(BridgeCode.nativeError) }
        guard let targets = mediaTargets(urls) else { return .fail(BridgeCode.notAllowed) }
        let valid = { @MainActor [weak self, weak web] in
            isCurrent() && web?.routing.router.path.last?.id == container && self?.mediaTargets(urls) == targets
        }
        let report = await web.photoWriter.save(targets.map(SharePhotoWriter.Input.remote), isCurrent: valid)
        guard valid() else { return .fail(BridgeCode.nativeError) }
        web.tracker.track(TrackerEvents.shareSaveImages(
            page: AppWeb.page, total: report.total, succeeded: report.succeeded,
            failed: report.failed, cancelled: report.cancelled
        ))
        return Self.result(report)
    }

    private func mediaTargets(_ urls: [String]) -> [URL]? {
        guard let web else { return nil }
        return Self.targets(urls, domains: WebConfigReader.shareDomains(configJson: web.configJson),
                            origins: web.config.store.trustedOrigins)
    }

    static func targets(_ urls: [String], domains: [String], origins: [String]) -> [URL]? {
        guard !urls.isEmpty else { return nil }
        var targets: [URL] = []
        for raw in urls {
            guard let url = InviteShareURL.poster(raw, domains: domains, origins: origins),
                  ShareImageDownload.acceptable(url) else { return nil }
            targets.append(url)
        }
        return targets
    }

    /// 保留逐项摘要，只有至少存成一张时才返回成功。
    static func result(_ report: ShareImageReport) -> BridgeOutcome {
        if report.succeeded > 0, report.cancelled == 0 {
            return .ok(report.bridgeData)
        }
        let code: Int = if report.cancelled > 0 || report.items.contains(.failed(.permissionDenied)) {
            BridgeCode.cancelled
        } else if report.total > 0, report.items.allSatisfy({ $0 == .failed(.timeout) }) {
            BridgeCode.timeout
        } else {
            BridgeCode.nativeError
        }
        return BridgeOutcome(code: code, data: report.bridgeData)
    }
}

@MainActor
final class WebImagePreview: ObservableObject {
    @MainActor
    struct Item: Identifiable {
        let id = UUID()
        let container: UUID
        let urls: [URL]
        let index: Int
        let store = ShareImageStore(fetch: { try await ShareImageDownload.fetch($0) }, decode: { UIImage(data: $0) })
    }

    @Published private(set) var active: Item?

    func open(container: UUID, urls: [URL], index: Int) -> BridgeOutcome {
        guard active == nil else { return .fail(BridgeCode.nativeError) }
        guard urls.indices.contains(index) else { return .fail(BridgeCode.invalidParams) }
        active = Item(container: container, urls: urls, index: index)
        return .ok()
    }

    func close(container: UUID, ticket: UUID? = nil) {
        guard let item = active, item.container == container, ticket == nil || item.id == ticket else { return }
        item.store.cancel()
        active = nil
    }
}

struct WebImagePresentation: ViewModifier {
    @ObservedObject var preview: WebImagePreview
    let id: UUID

    func body(content: Content) -> some View {
        let current = preview.active?.container == id ? preview.active : nil
        content.fullScreenCover(item: Binding(get: { current }, set: { newValue in
            if newValue == nil, let current {
                preview.close(container: id, ticket: current.id)
            }
        })) { item in
            RemoteImageGallery(urls: item.urls, index: item.index, texts: AppShareTexts(), store: item.store) {
                preview.close(container: id, ticket: item.id)
            }
        }
    }
}
