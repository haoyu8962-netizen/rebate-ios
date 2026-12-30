import Charts
import DesignSystem
import ProductSearch
import SwiftUI

struct PriceTrendPanel: View {
    @ObservedObject var controller: PriceTrendController
    let quote: TrendQuote
    let texts: SearchTexts

    private var folded: Bool {
        controller.phase == .folded
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            Button {
                if folded {
                    controller.expand()
                } else {
                    controller.fold()
                }
            } label: {
                HStack(spacing: CouliSpacing.s2) {
                    CouliIconView(.barChart, size: CouliSpacing.s5)
                        .foregroundColor(CouliColor.brandEmphasis)
                        .accessibilityHidden(true)
                    Text(verbatim: texts.text(quote.titleKey))
                        .couliFont(.body, weight: .couliSemibold)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    CouliIconView(.chevronDown, size: CouliSpacing.s4)
                        .foregroundColor(CouliColor.textSecondary)
                        .rotationEffect(.degrees(folded ? 0 : 180))
                        .accessibilityHidden(true)
                }
                .foregroundColor(CouliColor.textPrimary)
                .frame(minHeight: CouliHitTarget.minimum)
                .contentShape(Rectangle())
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
            .accessibilityLabel(Text(verbatim: texts.text(quote.titleKey)))
            .accessibilityValue(Text(verbatim: texts.text(folded ? "price_trend.collapsed" : "price_trend.expanded")))
            .accessibilityIdentifier("trend.toggle")
            .disabled(folded && controller.retryBlocked)
            content
        }
        .padding(.horizontal, CouliSpacing.s4)
        .padding(.top, CouliSpacing.s1)
        .padding(.bottom, folded ? CouliSpacing.s1 : CouliSpacing.s4)
        .background(RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous)
            .fill(CouliColor.backgroundSurface))
    }

    @ViewBuilder private var content: some View {
        switch controller.phase {
        case .folded:
            EmptyView()
        case .loading:
            ProgressView()
                .tint(CouliColor.brandEmphasis)
                .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
                .accessibilityLabel(Text(verbatim: texts.text("state.loading")))
                .accessibilityIdentifier("trend.loading")
        case .noData:
            caption(texts.text("price_trend.empty"))
                .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
                .accessibilityIdentifier("trend.empty")
        case let .failed(error):
            caption(SearchErrorText.text(error, texts: texts, currentPlatform: controller.platform))
                .accessibilityIdentifier("trend.error")
            Button { controller.retry() } label: {
                Text(verbatim: texts.text("state.retry"))
                    .couliFont(.body, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textLink)
                    .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.button))
            .disabled(controller.retryBlocked)
            .accessibilityIdentifier("trend.retry")
        case let .ready(trend):
            loaded(trend)
        }
    }

    @ViewBuilder private func loaded(_ trend: ProductPriceTrend) -> some View {
        if let current = quote.currentFen, let mode = trend.modeFen {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: CouliSpacing.s4) {
                    metric("price_trend.current", current).fixedSize()
                    Spacer(minLength: 0)
                    metric("price_trend.mode", mode).fixedSize()
                }
                VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                    metric("price_trend.current", current)
                    metric("price_trend.mode", mode)
                }
            }
        }
        TrendChart(trend: trend, texts: texts)
        if let first = trend.points.first, let current = quote.currentFen, let low = trend.points.map(\.fen).min() {
            caption(texts.format("price_trend.summary", [
                "start_date": first.id, "current": CouliFormat.money(fen: current), "low": CouliFormat.money(fen: low),
            ]))
            .accessibilityIdentifier("trend.summary")
        }
        caption(texts.text(trend.sourceKey))
            .accessibilityIdentifier("trend.source")
        if trend.modeFen != nil, quote.currentFen != nil {
            caption(texts.text(trend.noteKey))
                .accessibilityIdentifier("trend.note")
        }
    }

    private func metric(_ key: String, _ amount: Int64) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            caption(texts.text(key))
            Text(verbatim: CouliFormat.money(fen: amount))
                .couliFont(.title, weight: .couliSemibold)
                .monospacedDigit()
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(key)
    }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text)
            .couliFont(.footnote)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 横轴使用自然日的间隔，点选只落在有记录的日期，滚动手势交给详情页。
private struct TrendChart: View {
    let trend: ProductPriceTrend
    let texts: SearchTexts
    @State private var selection: Int?

    private var index: Int {
        min(selection ?? trend.points.count - 1, trend.points.count - 1)
    }

    private var point: ProductPriceTrend.Point {
        trend.points[index]
    }

    private var value: String {
        point.id + "  " + CouliFormat.money(fen: point.fen)
    }

    var body: some View {
        VStack(spacing: CouliSpacing.s2) {
            chart
            ViewThatFits(in: .horizontal) {
                HStack(spacing: CouliSpacing.s1) {
                    boundary(trend.points.first)
                    Spacer(minLength: 0)
                    selected.fixedSize()
                    Spacer(minLength: 0)
                    boundary(trend.points.last)
                }
                selected
            }
            Text(verbatim: texts.text("price_trend.select"))
                .couliFont(.caption)
                .foregroundColor(CouliColor.textSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: texts.text(trend.sourceKey)))
        .accessibilityValue(Text(verbatim: value))
        .accessibilityHint(Text(verbatim: texts.text("price_trend.select.a11y")))
        .accessibilityIdentifier("trend.chart")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: selection = min(index + 1, trend.points.count - 1)
            case .decrement: selection = max(0, index - 1)
            @unknown default: break
            }
        }
    }

    private var selected: some View {
        Text(verbatim: point.dayLabel + "  " + CouliFormat.money(fen: point.fen))
            .couliFont(.body, weight: .couliSemibold)
            .foregroundColor(CouliColor.brandEmphasis)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }

    private func boundary(_ item: ProductPriceTrend.Point?) -> some View {
        Text(verbatim: item?.dayLabel ?? "")
            .couliFont(.caption)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize()
    }

    private var chart: some View {
        // 纵轴用整数分的相对值，避免接近相同的大额报价在绘图时丢掉小数位。
        let base = trend.points.map(\.fen).min() ?? 0
        let range = Int((trend.points.map(\.fen).max() ?? base) - base)
        return Chart {
            RuleMark(x: .value("day", point.offsetDays))
                .foregroundStyle(CouliColor.borderControl)
            ForEach(trend.points) { record in
                LineMark(x: .value("day", record.offsetDays), y: .value("fen", Int(record.fen - base)))
                    .foregroundStyle(CouliColor.brandPrimary)
                    .interpolationMethod(.stepEnd)
                PointMark(x: .value("day", record.offsetDays), y: .value("fen", Int(record.fen - base)))
                    .foregroundStyle(CouliColor.brandEmphasis)
                    .symbolSize(record.id == point.id ? CouliSpacing.s10 * 2 : CouliSpacing.s4)
            }
        }
        .chartYScale(domain: range == 0 ? -1...1 : 0...range, range: .plotDimension(padding: CouliSpacing.s3))
        .chartXScale(range: .plotDimension(padding: CouliSpacing.s2))
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine().foregroundStyle(CouliColor.borderSubtle)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap in
                        let position = tap.location.x - geometry[proxy.plotAreaFrame].minX
                        if let day = proxy.value(atX: position, as: Int.self) {
                            selection = trend.points.indices.min {
                                abs(trend.points[$0].offsetDays - day) < abs(trend.points[$1].offsetDays - day)
                            }
                        }
                    })
            }
        }
        .frame(height: CouliSpacing.s16 * 2)
    }
}
