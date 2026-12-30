/// 本页面打开的路由名（都在 routes.json 里登记；SearchWiringTests 逐个核对）。
enum AppSearchRoutes {
    static let search = "Search"
    static let productDetail = "ProductDetail"
    /// 【问问 AI】：AI 助手的 Tab 根路由（routes.json AgentChat）。
    static let agentChat = "AgentChat"
    static let all = [search, productDetail, agentChat]
}

/// 购买按钮的 spm（03 §4.7 page.module.slot；三端命名待统一，H10 同口径，TODO(N-28)）。
enum AppSearchSpm {
    static let productBottom = "ProductDetail.bottom.buy"
    static let searchList = "Search.list.buy"
}
