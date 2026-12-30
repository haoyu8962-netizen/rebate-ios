import BridgeHost
import Combine
import CouliNetwork
import Foundation
import MeCore
import Product
import ProductSearch
import Router

/// 每个分享入口只登记一次。版本复查可以在同一个主线程回合内开始并结束，不能靠页面重绘发现它。
@MainActor
final class ShareCopyContexts {
    private let pages = NSHashTable<ProductSharePageConfig>.weakObjects()
    private weak var source: AppWeb?
    private var supported = false
    private var path: AnyCancellable?

    func register(_ page: ProductSharePageConfig, web: AppWeb?) {
        guard let web else { return }
        if source !== web {
            invalidate()
            source = web
            observe(web)
        }
        pages.add(page)
    }

    private func observe(_ web: AppWeb) {
        path = web.routing.router.$path.map { $0.last?.id }.removeDuplicates().dropFirst().sink { [weak self] _ in
            self?.invalidate()
        }
        web.update.observeRouterStatus { [weak self, weak web] status in
            guard let self, let web, source === web else { return }
            let allowed = AppWeb.bridgeUpdate(status) == BridgeUpdateState.supported
            guard supported != allowed else { return }
            supported = allowed
            invalidate()
        }
        web.privacy.observeState { [weak self, weak web] _ in
            guard let self, let web, source === web else { return }
            invalidate()
        }
        web.network.client.observeSessionChanges { [weak self, weak web] _ in
            let handle: @MainActor @Sendable () -> Void = { [weak self, weak web] in
                guard let self, let web, source === web else { return }
                invalidate()
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { handle() }
            } else {
                DispatchQueue.main.async { handle() }
            }
        }
    }

    private func invalidate() {
        for page in pages.allObjects {
            page.invalidateCopy()
        }
    }
}

extension ShareCopyContexts {
    /// 只跟随当前商品的平台和推广资格。无关平台下发新配置、昵称更新和刷新中的旧资料不会关掉确认。
    static func observeEligibility(_ page: ProductSharePageConfig, me: AppMe?, clipboard: AppClipboard?)
        -> AnyCancellable? {
        guard let me, let clipboard else { return nil }
        let platform = page.controller.request.platform
        let channel = clipboard.$purchaseRevision.map { [weak clipboard] _ in
            clipboard?.purchaseSource?.purchaseStatus(platform: platform) == "on"
        }.removeDuplicates().dropFirst().map { _ in () }
        let block = me.$promotionBlocked.removeDuplicates().dropFirst().map { _ in () }
        let profile = me.deps.repo.$state.removeDuplicates { previous, next in
            previous.identity == next.identity && previous.me?.inviteCode == next.me?.inviteCode
                && previous.me?.inviteBlock == next.me?.inviteBlock && previous.me?.riskState == next.me?.riskState
        }.dropFirst().map { _ in () }
        return Publishers.Merge3(channel, block, profile).sink { [weak page] _ in page?.invalidateCopy() }
    }
}
