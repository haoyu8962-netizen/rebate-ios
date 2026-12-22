import CouliNetwork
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
    private let network: AppNetwork
    private let router: Router
    private let lifetimes: WebRouteLifetimes
    /// 详情交给分享页的商品卡（按商品键；点【分享赚】时放、分享页组合时取走）。路由参数不收 item_ref，摘要也要卡片里的价格，
    /// 所以经进程内交接；取不到时分享页照常生成（契约：缺 item_ref 不是错误），摘要只写平台与文案标题段。
    private var handoffs: [String: [String: Any]] = [:]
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
    func open(from product: [String: Any]) {
        guard let platform = product["platform"] as? String, !platform.isEmpty,
              let key = product["product_key"] as? String, !key.isEmpty,
              router.path.last?.route != Self.route
        else { return }
        handoffs[key] = product
        var values: [String: JSONValue] = ["platform": .string(platform), "product_key": .string(key)]
        if let link = product["link_id"] as? String, !link.isEmpty {
            values["link_id"] = .string(link)
        }
        router.open(RouteRequest(route: Self.route, values: values, from: .inApp))
    }

    /// 一个路由目的地一份页面配置（页面实例 = 一个执行器 = 一个幂等键；退出再进是新目的地、新键）。
    func page(_ destination: RouteDestination) -> ProductSharePageConfig {
        let key = destination.params["product_key"]?.stringValue ?? ""
        let product = handoffs.removeValue(forKey: key)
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
        lifetimes.register(destination) { [weak controller] in
            controller?.leave()
        }
        let page = ProductSharePageConfig(controller: controller, texts: texts, product: product)
        let router = router
        page.onBack = { router.close(destination) }
        page.onAuthorize = { _ in
            router.open(RouteRequest(route: Self.authManageRoute, from: .inApp))
        }
        page.onCopy = { [weak self] text in
            self?.clipboard?.writer.write(text) ?? false
        }
        return page
    }
}
