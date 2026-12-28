import BridgeHost
import CouliNetwork
import Foundation
import Generated
import Product
import ProductSearch
import Router
import SwiftUI
import Trade
import UIKit

/// App 侧的分享商品页（APP-13s）：详情【分享赚】的入口判定与打开、ProductShare 页面配置的组合（ShareController + ApiClient +
/// 请求归属 + 图片取数 + 剪贴板写入口 + 出口），路由真正出栈时让执行器 leave（同 AppSearch 的出栈判定）。
@MainActor
final class AppShare {
    static let route = "ProductShare"
    /// 30101 / 30111【去授权】打开的授权管理页（routes.json AuthManage，in_app）。
    static let authManageRoute = "AuthManage"

    let texts = AppShareTexts()
    /// 剪贴板唯一写入口（APP-07）。未接入时不能确认写入成功。
    weak var clipboard: AppClipboard?
    weak var me: AppMe?
    weak var web: AppWeb?
    private let copyContexts = ShareCopyContexts()
    private let network: AppNetwork
    private let router: Router
    private let lifetimes: WebRouteLifetimes
    /// 仅在同一会话、平台、商品和来源中交接一次。本地摘要和 item_ref 不写入路由。
    private var handoffs: [UUID: (owner: RequestOwnership, product: [String: Any])] = [:]
    static let hub = "ShareHub"
    func shareable(_ card: [String: Any]) -> Bool {
        guard let current = clipboard?.products.visible(card), let code = current["platform"] as? String,
              canShare(on: code) else { return false }
        return Self.validCard(current)
    }

    private func canShare(on platform: String) -> Bool {
        me?.canPromote == true && available && clipboard?.purchaseSource?.purchaseStatus(platform: platform) == "on"
    }

    static func validCard(_ card: [String: Any]) -> Bool {
        guard let key = card["product_key"] as? String, (3...128).contains(key.unicodeScalars.count),
              card["availability"] as? String == "ok", card["rebate_basis"] as? String == "normal",
              let amount = card["rebate_min_fen"] as? NSNumber,
              CFGetTypeID(amount) != CFBooleanGetTypeID(), !CFNumberIsFloatType(amount), amount.int64Value > 0,
              card["stale"] as? Bool != true, (card["age_sec"] as? Int ?? 0) <= 300 else { return false }
        return true
    }

    /// 网格、大图与相册用同一次受限下载的字节。
    var fetchImage: ShareImageStore.Fetch = { url in
        try await ShareImageDownload.fetch(url)
    }

    init(network: AppNetwork, router: Router, lifetimes: WebRouteLifetimes) {
        self.network = network
        self.router = router
        self.lifetimes = lifetimes
    }

    /// 本构建的 Router 能打开 ProductShare：路由表里有、since.ios 不晚于本端版本（契约 since 为 null 的内测 / Release 包为 false，
    /// 详情不画【分享赚】；Debug 带 `-CouliRouteAvailable ProductShare` 时为 true）。
    var available: Bool {
        Self.available(routes: router.routes)
    }

    static func available(routes: [String: RouteSpec], version: String = AppRouting.appVersion) -> Bool {
        guard let since = routes[route]?.sinceIOS else { return false }
        let plain = version.split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        return AppMe.versionAtLeast(plain, since)
    }

    /// 详情【分享赚】：带 platform、product_key（有来源 link 时带 link_id）经 Router 打开 ProductShare（守卫照常检查登录、绑手机）。
    /// 栈顶已经是分享页时不再推一页（快速双击只开一页）。
    @discardableResult
    func open(from product: [String: Any], origin: UUID) -> Bool {
        guard router.path.last?.id == origin, shareable(product),
              let platform = product["platform"] as? String, !platform.isEmpty,
              let key = product["product_key"] as? String, !key.isEmpty,
              router.path.last?.route != Self.route
        else { return false }
        let owner = network.ownershipNow()
        var values: [String: JSONValue] = ["platform": .string(platform), "product_key": .string(key)]
        if let link = product["link_id"] as? String, !link.isEmpty {
            values["link_id"] = .string(link)
        }
        let result = router.open(RouteRequest(route: Self.route, values: values, from: .inApp))
        guard result.kind == .open, let opened = router.path.last, opened.route == Self.route,
              opened.id != origin, opened.params == values else { return false }
        let id = opened.id
        handoffs[id] = (owner, product)
        lifetimes.register(opened) { [weak self] in self?.handoffs[id] = nil }
        return true
    }

    private func wireAlbum(_ controller: ShareController, _ id: UUID) {
        guard let web else { return }
        controller.album.save = { [weak web] data, valid in
            guard let web else { return ShareImageReport(Array(repeating: .cancelled, count: data.count)) }
            return await web.photoWriter.save(data.map(SharePhotoWriter.Input.displayed)) { [weak web] in
                guard valid(), let web, web.routing.router.path.last?.id == id else { return false }
                let state = web.callerState(fromForceUpdatePage: false)
                return state.loggedIn && state.privacy == BridgePrivacy.consented && state.update == BridgeUpdateState
                    .supported
            }
        }
        controller.album.onReport = { [weak web] report in
            web?.tracker.track(TrackerEvents.shareSaveImages(
                page: Self.route, total: report.total, succeeded: report.succeeded,
                failed: report.failed, cancelled: report.cancelled
            ))
        }
    }

    /// 一个路由目的地一份页面配置（页面实例 = 一个执行器 = 一个幂等键；退出再进是新目的地、新键）。
    func page(_ destination: RouteDestination) -> ProductSharePageConfig {
        let key = destination.params["product_key"]?.stringValue ?? ""
        let original = handoffs.removeValue(forKey: destination.id)
        let product = original.flatMap { transfer -> [String: Any]? in
            guard transfer.owner == network.ownershipNow(),
                  transfer.product["product_key"] as? String == key,
                  transfer.product["platform"] as? String == destination.params["platform"]?.stringValue,
                  transfer.product["link_id"] as? String == destination.params["link_id"]?.stringValue
            else { return nil }
            return clipboard?.products.visible(transfer.product)
        }
        let request = ShareController.Request(
            platform: destination.params["platform"]?.stringValue ?? "",
            productKey: key,
            itemRef: (product?["item_ref"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            sourceLinkId: destination.params["link_id"]?.stringValue
        )
        let images = ShareImageStore(fetch: fetchImage) { UIImage(data: $0) }
        let network = network
        let texts = texts
        let controller = ShareController(
            request: request, api: network.client, images: images,
            ownershipNow: { network.ownershipNow() },
            fallbackBasis: { coupon in texts.text(coupon ? "price_basis" : "price_basis.general") }
        )
        wireAlbum(controller, destination.id)
        controller.onInteraction = { [weak web] action in
            web?.tracker.track(Self.event(action))
        }
        controller.onMinor = { [weak self] in self?.me?.promotionBlocked = true }
        let page = ProductSharePageConfig(controller: controller, texts: texts, product: product)
        bindAvailability(page, destination: destination, product: product, owner: original?.owner)
        let router = router
        page.showingPhotoGuide = { [weak web] in web?.permissions.settingsGuide != nil }
        page.onBack = { router.close(destination) }
        page.onAuthorize = { [weak controller] _ in
            guard controller?.sessionCurrent == true, router.path.last?.id == destination.id else { return }
            router.open(RouteRequest(route: Self.authManageRoute, from: .inApp))
        }
        wireCopy(page, destination: destination)
        return page
    }

    private func wireCopy(_ page: ProductSharePageConfig, destination: RouteDestination) {
        copyContexts.register(page, web: web)
        page.copyContextCurrent = { [weak self, weak web] in
            guard let self, let web, self.web === web, !destination.readonly, !web.privacy.isPrompting,
                  router.path.last?.id == destination.id, web.routing.router.path.last?.id == destination.id,
                  UIApplication.shared.applicationState == .active else { return false }
            let state = web.callerState(fromForceUpdatePage: false)
            return state.loggedIn && state.privacy == BridgePrivacy.consented && state.update == BridgeUpdateState
                .supported
        }
        #if DEBUG && targetEnvironment(simulator)
        if DebugShareCopy.requested {
            // 测试参数不合法、夹具尚未接通时仍然禁止触及真实设备能力。
            return
        }
        #endif
        page.onCopy = { [weak self, weak page] text in
            guard let page, page.controller.canAct, page.copyContextCurrent() else { return false }
            return self?.clipboard?.writer.write(text) ?? false
        }
    }
}

extension AppShare {
    private func bindAvailability(_ page: ProductSharePageConfig, destination: RouteDestination,
                                  product: [String: Any]?, owner: RequestOwnership?) {
        let controller = page.controller
        let request = controller.request
        let products = clipboard?.products
        controller.accessFailure = { [weak self, weak products] in
            guard let self, let products, !destination.readonly, let owner, network.ownershipNow() == owner,
                  router.path.contains(where: { $0.id == destination.id }), canShare(on: request.platform) else {
                return .unavailable(code: nil, reason: LocalRejectReason.sessionChanged)
            }
            if let stop = products.stop(platform: request.platform, productKey: request.productKey) {
                return .refused(code: stop.reason.rawValue, reason: nil)
            }
            return nil
        }
        let token = products.map { Self.observeProduct(controller, products: $0, title: product?["title"] as? String) }
        let access = ShareCopyContexts.observeEligibility(page, me: me, clipboard: clipboard)
        lifetimes.register(destination) { [weak controller, weak page] in
            access?.cancel()
            token?.cancel()
            page?.invalidateCopy()
            controller?.leave()
        }
    }

    static func observeProduct(_ controller: ShareController, products: ProductSession,
                               title: String?) -> SearchObservation {
        let request = controller.request
        // 分享接口转链权限不足不能推断为商品停购，只有明确的下架才回写到其他入口。
        controller.onRefusal = { [weak products] code in
            guard code == ProductStop.Reason.offShelf.rawValue,
                  let stop = ProductStop(reason: .offShelf, platform: request.platform, productKey: request.productKey,
                                         title: title, duringPurchase: false) else { return }
            products?.record(stop)
        }
        return products.observe { [weak products, weak controller] key in
            guard key == request.productKey,
                  let stop = products?.stop(platform: request.platform, productKey: request.productKey) else { return }
            controller?.stopSharing(code: stop.reason.rawValue)
        }
    }
}
