import DesignSystem
import ProductSearch
import SwiftUI

/// 与系统分享和大图预览互斥。每个回调都指向展示时的那一份确认。
@MainActor
struct ShareCopyPresentation: ViewModifier {
    @ObservedObject var config: ProductSharePageConfig
    @State private var height: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        let id = config.copyReceipt?.id
        let visibleID = config.visibleCopy?.id
        content
            .background {
                GeometryReader { frame in
                    Color.clear
                        .onAppear { height = frame.size.height }
                        .onChange(of: frame.size.height) { height = $0 }
                }
            }
            .sheet(item: Binding(get: { config.visibleCopy }, set: { item in
                if item == nil, let id {
                    config.dismissCopy(id)
                }
            })) { receipt in
                // 小屏半屏会挡住文案末端的口令或价格说明。大字和长文案也从系统展开档开始。
                let expand = receipt.fullText && (height < 700 || typeSize > .large || receipt.text.count > 160)
                ShareCopySheet(config: config, receipt: receipt, expand: expand)
            }
            .onChange(of: visibleID) { current in
                if current == nil, let id {
                    config.dismissCopy(id)
                }
            }
            .onChange(of: scenePhase) { _ in config.invalidateCopy() }
            .onDisappear { config.invalidateCopy() }
    }
}

private struct ShareCopySheet: View {
    @ObservedObject var config: ProductSharePageConfig
    let receipt: ShareCopyReceipt
    let expand: Bool

    private var texts: SearchTexts {
        config.texts
    }

    var body: some View {
        if config.visibleCopy?.id == receipt.id {
            CouliSheet(
                title: texts.text(receipt.titleKey), closeLabel: texts.text("feedback.close"),
                closeID: "share.receipt.close", alwaysScrollBody: true, systemPresentation: true,
                startsExpanded: expand, onClose: dismiss
            ) {
                Text(verbatim: texts.text(receipt.messageKey))
                    .couliFont(.body, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("share.receipt.message")
                Text(verbatim: receipt.text)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(CouliSpacing.s3)
                    .background(CouliColor.backgroundMuted)
                    .clipShape(RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous))
                    .privacySensitive()
                    .accessibilityIdentifier("share.receipt.preview")
            } actions: {
                if receipt.offersWechat {
                    CouliButton(texts.text("share.open_wechat"), fillsWidth: true) {
                        config.openWechat(receipt.id)
                    }
                    .accessibilityIdentifier("share.receipt.openWechat")
                }
                CouliButton(texts.text("share.copy.return"), kind: .secondary, fillsWidth: true, action: dismiss)
                    .accessibilityIdentifier("share.receipt.back")
            }
        }
    }

    private func dismiss() {
        config.dismissCopy(receipt.id)
    }
}
