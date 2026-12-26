import Foundation
import Purchase
import SwiftUI
import Trade

/// 同一时刻只有一个交易。仅发起交易的可信容器显示它的原生弹窗。
@MainActor
final class WebTradePresentation: ObservableObject {
    struct Active {
        let id: UUID
        let controller: OpenPurchaseController
        let texts: AppSearchTexts
    }

    @Published private(set) var active: Active?

    func present(_ controller: OpenPurchaseController, trade: AppTrade, id: UUID) {
        active = Active(id: id, controller: controller, texts: trade.texts)
    }

    func close(_ controller: OpenPurchaseController) {
        if active?.controller === controller {
            active = nil
        }
    }
}

struct WebTradeOverlay: ViewModifier {
    @ObservedObject var presentation: WebTradePresentation
    let id: UUID

    func body(content: Content) -> some View {
        let active = presentation.active
        // 不在条件分支里重建底层 WKWebView，否则页面会在等待 JS 回调时被销毁。
        content
            .disabled(active?.id == id)
            .allowsHitTesting(active?.id != id)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(active?.id == id)
            .overlay {
                if let active, active.id == id {
                    Color.clear
                        .allowsHitTesting(false)
                        .purchaseOverlay(active.controller, texts: active.texts, host: .search)
                }
            }
    }
}
