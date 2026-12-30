import CouliNetwork
import DesignSystem
import Foundation
import Generated
import Product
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
    /// 剪贴板唯一写入口（APP-07）；nil = 不接（单测组合），复制不做事。
    weak var clipboard: AppClipboard?
    weak var me: AppMe?
    private let network: AppNetwork
    private let router: Router
    private let lifetimes: WebRouteLifetimes
    /// 仅在同一会话、平台、商品和来源中交接一次。本地摘要和 item_ref 不写入路由。
    private struct Source {
        let page: UUID
        let owner: RequestOwnership
        let product: [String: Any]
    }

    private var handoff: Source?
    private var authorization: ShareAuthorizationReturn?
    static let hub = "ShareHub"
    func shareable(_ card: [String: Any]) -> Bool {
        guard me?.canPromote == true, available, let code = card["platform"] as? String,
              clipboard?.purchaseSource?.purchaseStatus(platform: code) == "on" else { return false }
        return Self.validCard(card)
    }

    static func validCard(_ card: [String: Any]) -> Bool {
        guard let key = card["product_key"] as? String, (3...128).contains(key.unicodeScalars.count),
              card["availability"] as? String == "ok", card["rebate_basis"] as? String == "normal",
              let amount = card["rebate_min_fen"] as? NSNumber,
              CFGetTypeID(amount) != CFBooleanGetTypeID(), !CFNumberIsFloatType(amount), amount.int64Value > 0,
              card["stale"] as? Bool != true, (card["age_sec"] as? Int ?? 0) <= 300 else { return false }
        return true
    }

    /// 图片取数（生产走 URLSession.shared；Debug 本机假服务在它上面登记了测试图主机）。
    var fetchImage: ShareImageStore.Fetch = { url in
        try await URLSession.shared.data(from: url).0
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
        router.open(RouteRequest(route: Self.route, values: values, from: .inApp))
        guard let opened = router.path.last, opened.route == Self.route else { return false }
        handoff = Source(page: opened.id, owner: owner, product: product)
        lifetimes.register(opened) { [weak self] in
            if self?.handoff?.page == opened.id {
                self?.handoff = nil
            }
        }
        return true
    }

    /// 一个路由目的地一份页面配置（页面实例 = 一个执行器 = 一个幂等键；退出再进是新目的地、新键）。
    func page(_ destination: RouteDestination) -> ProductSharePageConfig {
        let key = destination.params["product_key"]?.stringValue ?? ""
        let original = handoff?.page == destination.id ? handoff : nil
        if original != nil {
            handoff = nil
        }
        let product = original.flatMap { transfer -> [String: Any]? in
            guard transfer.owner == network.ownershipNow(),
                  transfer.product["product_key"] as? String == key,
                  transfer.product["platform"] as? String == destination.params["platform"]?.stringValue,
                  transfer.product["link_id"] as? String == destination.params["link_id"]?.stringValue
            else { return nil }
            return transfer.product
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
            ownershipNow: { network.ownershipNow() }, sourceOwner: original?.owner,
            fallbackBasis: { coupon in texts.text(coupon ? "price_basis" : "price_basis.general") }
        )
        controller.onMinor = { [weak self] in self?.me?.promotionBlocked = true }
        lifetimes.register(destination) { [weak self, weak controller] in
            if self?.authorization?.origin == destination.id {
                self?.authorization = nil
            }
            controller?.leave()
        }
        let page = ProductSharePageConfig(controller: controller, texts: texts, product: product)
        wire(page, destination)
        return page
    }

    private func wire(_ page: ProductSharePageConfig, _ destination: RouteDestination) {
        let controller = page.controller
        let router = router
        page.onBack = { router.close(destination) }
        page.canPresent = { [weak self] in
            self?.router.path.last?.id == destination.id && self?.me?.canPromote == true
        }
        page.onContact = { [weak self, weak controller] in
            guard router.path.last?.id == destination.id,
                  case .failed(.refused(30153, _)) = controller?.phase else { return }
            self?.me?.customerService(from: Self.route)
        }
        wireAuthorization(page, destination)
        page.onCopy = { [weak self, weak controller] text in
            guard controller?.canAct == true, self?.router.path.last?.id == destination.id,
                  self?.me?.canPromote == true else { return false }
            return self?.clipboard?.writer.write(text) ?? false
        }
    }

    private func wireAuthorization(_ page: ProductSharePageConfig, _ destination: RouteDestination) {
        let controller = page.controller
        let network = network
        let router = router
        page.onAuthorize = { [weak self, weak controller] code in
            guard let self, let controller else { return }
            guard controller.acceptsAuthorization(code),
                  router.path.last?.id == destination.id, me?.canPromote == true, available,
                  clipboard?.purchaseSource?.purchaseStatus(platform: controller.request.platform) == "on"
            else { return }
            let previous = authorization
            authorization = nil
            router.open(RouteRequest(route: Self.authManageRoute, from: .inApp))
            guard let opened = router.path.last, opened.route == Self.authManageRoute else { return }
            let owner = network.ownershipNow()
            authorization = ShareAuthorizationReturn(
                origin: destination.id, management: opened.id, platform: controller.request.platform,
                code: code, owner: owner, rechecking: previous
            ) { [weak self, weak controller] in
                guard let self, let controller else { return false }
                return authorization?.management == opened.id && router.path.last?.id == opened.id
                    && router.path.dropLast().last?.id == destination.id && owner == network.ownershipNow()
                    && me?.canPromote == true && controller.acceptsAuthorization(code)
                    && clipboard?.purchaseSource?.purchaseStatus(platform: controller.request.platform) == "on"
            }
        }
        page.onReturn = { [weak self, weak page] in
            guard let self, let page else { return }
            receiveAuthorization(page, origin: destination.id)
        }
    }

    private func receiveAuthorization(_ page: ProductSharePageConfig, origin: UUID) {
        guard let pending = authorization, pending.origin == origin, router.path.last?.id == origin else { return }
        let controller = page.controller
        // 凭据已经交出而结果未明时，只在用户再次点击后重新查询，不重复绑定。
        authorization = nil
        guard pending.owner == network.ownershipNow(), controller.acceptsAuthorization(pending.code),
              me?.canPromote == true, available,
              clipboard?.purchaseSource?.purchaseStatus(platform: pending.platform) == "on" else { return }
        if let refusal = pending.refusal {
            controller.authorizationRefused(pending.code, refusal: refusal)
            if refusal == .conflict {
                page.toast = CouliToastMessage(AppShareTexts().text("error.30151.auth_manage"), icon: .warning)
            }
        } else if pending.needsVerification {
            authorization = pending
        } else if let row = pending.confirmed {
            controller.resumeAfterAuthorization(pending.code, confirmed: row)
        }
        if let notice = pending.takeNotice() {
            let message = pending.message(notice, AppShareTexts())
            if !message.isEmpty {
                page.toast = CouliToastMessage(message, icon: .warning)
            }
        }
    }

    /// 只有本次明确点击后由真实路由守卫推入的目标页才接续授权，其它入口照常显示授权管理。
    func authorization(for destination: UUID) -> ShareAuthorizationReturn? {
        guard let pending = authorization, pending.management == destination else { return nil }
        return pending
    }
}
