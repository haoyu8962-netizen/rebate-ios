// TODO(N-16) 待法务定稿，不得提审：本文件为设计稿与 iOS 实际功能对应的草稿（契约 texts.default.json 还没有键，
// contracts/README：privacy.first_launch.* 等待法务，规划/06 Q-F14）。提审前（QA-07）必须换成文案字典的键，
// 并删除本文件。只允许 App 外壳（首启弹窗、二次说明、基本模式页、Tab 栏）引用；Feature 目录不得出现中文。
//
// 来源：design-hifi/project/LaunchPrivacy.dc.html、LaunchSecondNotice.dc.html、BasicMode.dc.html、HomeGuest.dc.html。

/// 外壳草稿文字（集中一处）。
enum ShellDraftTexts {
    // MARK: 首启弹窗（LaunchPrivacy）

    /// TODO(N-16) 待法务定稿，不得提审。
    static let launchTitle = "个人信息保护提示"
    /// TODO(N-16) 待法务定稿，不得提审。
    static let launchIntro = "欢迎使用凑狸。使用前请阅读以下说明："
    /// TODO(N-16) 待法务定稿，不得提审。
    static let launchPoints = [
        "同意后，我们会收集设备信息。你登录、查询订单或申请提现时，我们还会处理手机号等必要信息，详见《个人信息收集清单》。",
        "你可以在《第三方 SDK 共享清单》中查看本版本使用的第三方服务和信息共享情况。",
        "你可以在「设置」的「隐私中心」查看清单和撤回同意，也可以在「设置」中注销账号。",
    ]

    // MARK: 协议链接（首启弹窗、二次说明）

    /// TODO(N-16) 待法务定稿，不得提审。
    static let linkPrivacyPolicy = "《隐私政策》"
    /// TODO(N-16) 待法务定稿，不得提审。
    static let linkUserAgreement = "《用户协议》"
    /// TODO(N-16) 待法务定稿，不得提审。
    static let linkCollectionList = "《个人信息收集清单》"
    /// TODO(N-16) 待法务定稿，不得提审。
    static let linkSdkList = "《第三方 SDK 共享清单》"

    static let documentOutline = "章节目录"
    static let documentTop = "回到顶部"
    static let loadingPolicy = "正在读取最新隐私政策"
    static let sendingConsent = "正在确认同意记录"
    static let continueReview = "返回确认"
    static let renewalTitle = "请确认新版隐私政策"
    static let renewalIntro = "隐私政策已更新。继续使用完整功能前，请阅读并确认相关协议。"
    static let policyUnavailable = "暂时无法读取最新隐私政策，请联网后重试。你也可以先使用基本模式。"
    static let consentUnconfirmed = "暂时无法确认同意记录是否已保存。请重新查看协议后再确认。"
    static let reloadPolicy = "重新查看"

    static func onlineVersion(_ version: Int32) -> String {
        "当前版本 · 第 \(version) 版"
    }

    static func documentVersion(_ version: Int32, draft: Bool) -> String {
        draft ? "内部审阅稿 · 尚未生效" : "离线副本 · 第 \(version) 版"
    }

    // MARK: 二次说明（LaunchSecondNotice）

    /// TODO(N-16) 待法务定稿，不得提审。
    static let secondTitle = "温馨提示"
    /// TODO(N-16) 待法务定稿，不得提审。
    static let secondBody = "不同意的话，只能用基本模式浏览首页、搜索和商品详情，不能登录，也拿不到返利。之后随时可以点【开启完整功能】重新选择。"

    // MARK: 基本模式页（BasicMode）

    // 基本模式搜索入口的占位与首页同键（APP-11v G-V09：`search.placeholder`，见 HomeTextDrafts），这里不再另写。
    /// 【设置】入口的读屏名称。TODO(N-16) 待法务定稿，不得提审。
    static let settingsLabel = "设置"

    // MARK: Tab 栏

    /// TODO(N-16) 待法务定稿，不得提审。
    static let tabHome = "首页"
    /// TODO(N-16) 待法务定稿，不得提审。
    static let tabAgent = "AI 助手"
    static let tabSearch = "搜索"
    /// TODO(N-16) 待法务定稿，不得提审。
    static let tabOrders = "订单"
    /// TODO(N-16) 待法务定稿，不得提审。
    static let tabMe = "我的"
}
