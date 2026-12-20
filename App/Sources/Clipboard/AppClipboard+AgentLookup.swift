import DesignSystem
import Foundation

/// 助手页的商品查询粘贴入口（AppClipboard 的助手分支）。
extension AppClipboard {
    // 助手胶囊只做商品查询，普通文本、空白和邀请码均不发给助手或解析接口。
    static let agentOrigin = "tab:" + AppSearchRoutes.agentChat
    static let agentLookup = "product_lookup"

    func beginAgentLookup() -> PasteDelivery? {
        guard currentOrigin() == Self.agentOrigin else { return nil }
        return beginPaste(entry: Self.agentLookup)
    }
}
