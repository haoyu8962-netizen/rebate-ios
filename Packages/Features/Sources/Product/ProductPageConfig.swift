import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// 详情页用到的文案键（三端同名）。契约已有的（error.*、external_page.retry）直接取；其余在 App 草稿表 SearchDraftTexts
/// （TODO(N-27) 待定稿，不得提审）。本模块不出现中文。
public enum ProductKeys {
    public static let title = "product.title"
    public static let back = "product.back"
    public static let askAI = "product.ask_ai"
    public static let image = "product.image"
    public static let research = "product.research"
    public static let priceStale = "card.price_stale"
    public static let settleNote = "product.settle_note"
    public static let retry = "external_page.retry"
    /// 购买超时条（ProductBuyTimeout，契约 buy.timeout）。
    public static let buyTimeout = "buy.timeout"
    /// 比价原因行与相似商品入口（ProductPriceCompareCancelled，BR-PRICE-08；契约 no_rebate.price_compare*）。
    public static let compareReason = "no_rebate.price_compare"
    public static let similar = "no_rebate.price_compare.similar"
    /// 明确未安装、全部路径失败后的说明（ProductJumpNotInstalled，BR-ATTR-27 ②；草稿 TODO(N-28)）。
    public static let notInstalled = "trade.not_installed"
    /// 淘宝未安装、本次走了口令复制步骤后的主按钮字【复制淘口令】（ProductJumpNotInstalled-v2，G-D11 草稿键，CT-16f）。
    public static let copyTpwd = "trade.not_installed.copy_tpwd"
    /// 底栏组合胶囊左段【分享赚】（商品详情 v3；草稿键，APP-13s）。
    public static let share = "product.share"
    /// 30143（商品信息已失效，请重新搜索，error-codes navigate → Search）。
    static let refExpiredCode = 30143
}

/// 详情页配置（App 组合：执行器、文案、跳转出口）。
@MainActor
public final class ProductPageConfig: ObservableObject {
    public let controller: ProductDetailController
    public let texts: SearchTexts
    public var onBack: () -> Void = {}
    /// 30143 回到搜索；深链不可售则在同平台查找其它商品。
    public var onResearch: () -> Void = {}
    /// 标题及动作文案共用 App 与粘贴识别使用的可信商品名判定。
    public var searchAlternative: (String?) -> (name: String?, action: String)
    /// 【问问 AI】（经 Router 打开 AgentChat，routes.json 登记的 AI 助手路由；页面本身在 APP-10）。
    @Published public var showAgent = true
    /// 仅在 features.flags.jd_plus_note 明确开启且当前商品属于京东时展示。
    @Published public var showJDPlusNote = false
    public var onAskAI: () -> Void = {}
    /// 接入真实客服通道后可用，不依赖 AI 是否开放。
    public var onContact: (@MainActor () -> Void)?
    public var shop: ProductShopController?
    enum Surface: Equatable {
        case gallery, offer, feedback(ObjectIdentifier)
    }

    @Published private var presented: Surface?
    public var presentingProductSheet: Bool {
        presented != nil
    }

    // 一次只保留当前弹层。旧弹层的迟到关闭不能解除新弹层的互斥与读屏隔离。
    func setPresented(_ surface: Surface, _ showing: Bool) {
        if showing {
            shop?.cancel()
            presented = surface
        } else if presented == surface {
            presented = nil
        }
    }

    /// 下架会整列替换详情，价格失效会单独移除反馈入口。此时原视图未必还能收到 onDismiss。
    func removeUnavailableContent(entirePage: Bool) {
        if let feedback, feedback.isPresented {
            feedback.close()
        }
        if entirePage {
            presented = nil
        } else if case .feedback = presented {
            presented = nil
        }
    }

    /// 购买意图（APP-06b：App 交给 OpenPurchaseController.buy）。
    public var onBuyIntent: (_ product: [String: Any]) -> Void = { _ in }
    /// 【看看相似商品】（BR-PRICE-08：同平台、原样标题；详情首次进入、没点过购买也可用，共性第 15 条）。
    public var onSimilar: (_ product: [String: Any]) -> Void = { _ in }
    /// 【分享赚】（APP-13s：经 Router 打开 ProductShare）。nil = 本构建的 Router 打不开 ProductShare（since 未发布：内测 / Release 包），
    /// 底栏不画这一段。
    public var canShare: ([String: Any]) -> Bool = { _ in false }
    public var onShare: ((_ product: [String: Any]) -> Void)?
    /// 本页的购买执行器（APP-06b）：底栏按钮的加载 / 限流 / 安装提示、超时条；浮层由 App 盖在页面之上。
    public var purchase: OpenPurchaseController?
    /// 独立读取的历史报价。配置缺失或当前模式不可读时不显示入口。
    @Published public var priceTrend: ProductPriceTrendController?
    @Published public var feedback: ProductFeedbackController? {
        didSet {
            if let oldValue, oldValue !== feedback {
                setPresented(.feedback(ObjectIdentifier(oldValue)), false)
            }
        }
    }

    /// 待跟单卡（APP-08 G07：外跳回到前台后拉一次，只显示同平台那一张；设计稿 ProductPendingTrack 在内容与底栏之间）。App 给，卡片视图在
    /// Orders 功能模块；nil = 不显示。
    public var pendingTrack: AnyView?

    public init(controller: ProductDetailController, texts: SearchTexts) {
        self.controller = controller
        self.texts = texts
        searchAlternative = { _ in (nil, texts.text(ProductKeys.research)) }
    }
}
