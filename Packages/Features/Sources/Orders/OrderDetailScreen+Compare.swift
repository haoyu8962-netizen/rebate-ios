import DesignSystem
import Generated
import OrderCore
import SwiftUI

extension OrderDetailScreen {
    /// 标识按 is_price_compare 显示。有比价差额行或无返利句时，「查看说明」跟在那一行。
    func compareStatus(_ summary: OrderSummary, withHelp: Bool) -> some View {
        let tag = CouliTag(texts.text(OrderKeys.compareTag), style: .outline)
            .accessibilityIdentifier("orderDetail.compareTag")
            .couliProbe("orderDetail.compareTag", role: "tag")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: CouliSpacing.s2) {
                statusTitle(summary).fixedSize()
                tag.fixedSize()
                if withHelp {
                    helpLink(reserve: true).fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                statusTitle(summary)
                tag
                if withHelp {
                    helpLink(reserve: true)
                }
            }
        }
    }

    var compareTarget: RouteTarget? {
        guard config.isCurrent, !controller.isLeft, controller.ownerCurrent,
              let detail = controller.snapshot.detail else { return nil }
        return PriceCompareEntry.view(detail, helpLinks: config.helpLinks(), routes: Routes.all)
    }

    var compareSummary: some View {
        OrderCompareSummary(texts: texts) { readArticle in
            guard compareSummaryPresented else { return }
            openArticleOnDismiss = readArticle
            compareSummaryPresented = false
        }
    }

    func cancelCompareSummary() {
        openArticleOnDismiss = false
        compareSummaryPresented = false
    }

    /// 先收起半屏，再按当前订单与当前配置打开文章。下拉、关闭、文章撤下、离页和换号都不会跳转。
    func compareSummaryDismissed() {
        let readArticle = openArticleOnDismiss
        openArticleOnDismiss = false
        guard let target = compareTarget else { return }
        if readArticle {
            config.onOpen(target)
        } else {
            compareHelpFocused = true
        }
    }
}

private struct OrderCompareSummary: View {
    let texts: OrderTexts
    let close: (_ readArticle: Bool) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        VStack(spacing: CouliSpacing.s3) {
            HStack(spacing: CouliSpacing.s2) {
                Text(verbatim: texts.text(OrderKeys.compareTitle))
                    .couliFont(.title, weight: .couliSemibold)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                Button {
                    close(false)
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.medium))
                        .couliHitTarget()
                }
                .buttonStyle(CouliPlainButtonStyle())
                .accessibilityLabel(Text(verbatim: texts.text(OrderKeys.filterClose)))
                .accessibilityIdentifier("orderDetail.compare.close")
            }
            ScrollView {
                Text(verbatim: texts.text(OrderKeys.compareBody))
                    .couliFont(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            CouliButton(texts.text(OrderKeys.compareArticle), fillsWidth: true) { close(true) }
                .accessibilityIdentifier("orderDetail.compare.article")
        }
        .foregroundColor(CouliColor.textPrimary)
        .padding(.horizontal, CouliSpacing.s5)
        .padding(.top, CouliSpacing.s5)
        .padding(.bottom, CouliSpacing.s3)
        .background(CouliColor.backgroundSurface.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orderDetail.compare.summary")
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { titleFocused = true }
    }
}
