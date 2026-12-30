import Charts
import DesignSystem
import ProductSearch
import SwiftUI

/// 只展开这一块才取数。选择放在折叠区外，折回、更新报价、从其他页面返回都保留采样日。
struct ProductPriceTrendPanel: View {
    @ObservedObject var model: ProductPriceTrendController
    let quote: ProductTrendQuote
    let texts: SearchTexts
    @State private var expanded = false
    @State private var selectedDay: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            Button {
                expanded.toggle()
                if expanded {
                    model.load()
                }
            } label: {
                HStack(spacing: CouliSpacing.s2) {
                    Text(verbatim: texts.text(quote.titleKey))
                        .couliFont(.body, weight: .couliSemibold)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .accessibilityHidden(true)
                }
                .frame(minHeight: CouliHitTarget.minimum)
                .contentShape(Rectangle())
            }
            .foregroundStyle(CouliColor.textPrimary)
            .accessibilityIdentifier("product.priceTrend.toggle")
            .accessibilityValue(Text(verbatim: texts.text(expanded ? "price_trend.open" : "price_trend.closed")))
            .couliProbe("product.priceTrend.toggle", role: "hit")
            if expanded {
                contents
            }
        }
        .couliCard()
    }

    @ViewBuilder private var contents: some View {
        switch model.state {
        case .idle, .loading:
            ProgressView {
                Text(verbatim: texts.text("state.loading"))
            }
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("product.priceTrend.loading")
        case .empty:
            note(texts.text("price_trend.empty"))
                .accessibilityIdentifier("product.priceTrend.empty")
        case let .failed(error):
            note(SearchErrorText.text(error, texts: texts, currentPlatform: model.platform))
                .accessibilityIdentifier("product.priceTrend.error")
            Button(action: model.retry) {
                Text(verbatim: texts.text("state.retry"))
                    .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
            }
            .disabled(model.retryBlocked)
            .accessibilityIdentifier("product.priceTrend.retry")
        case let .ready(trend):
            if let mode = trend.modeFen {
                statistics(mode: mode)
            }
            ProductTrendChart(trend: trend, quote: quote, texts: texts, selectedDay: $selectedDay)
                .couliProbe("product.priceTrend", role: "chart")
            note(texts.text("price_trend.hint"))
            note(texts.text(quote.sourceKey))
            if trend.modeFen != nil {
                note(texts.text(quote.noteKey))
            }
        }
    }

    private func statistics(mode: Int64) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: CouliSpacing.s6) {
                amount("price_trend.current", price: quote.priceFen, current: true)
                amount("price_trend.mode", price: mode, current: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                amount("price_trend.current", price: quote.priceFen, current: true)
                amount("price_trend.mode", price: mode, current: false)
            }
        }
    }

    private func amount(_ key: String, price: Int64, current: Bool) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            note(texts.text(key))
            Text(verbatim: CouliFormat.money(fen: price))
                .couliFont(.title, weight: .couliSemibold)
                .monospacedDigit()
                .foregroundStyle(current ? CouliColor.brandEmphasis : CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(verbatim: CouliFormat.moneySpoken(fen: price)))
        }
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .couliFont(.footnote)
            .foregroundStyle(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ProductTrendChart: View {
    let trend: ProductPriceTrend
    let quote: ProductTrendQuote
    let texts: SearchTexts
    @Binding var selectedDay: Int?

    private var index: Int {
        trend.points.firstIndex { $0.day == selectedDay } ?? (trend.points.count - 1)
    }

    var body: some View {
        if let first = trend.points.first, let last = trend.points.last, let low = trend.points.map(\.priceFen).min() {
            let current = trend.points[index]
            let summary = texts.format("price_trend.summary", [
                "start_date": first.date, "current": CouliFormat.moneySpoken(fen: quote.priceFen),
                "low": CouliFormat.moneySpoken(fen: low),
            ])
            chart
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("product.priceTrend.chart")
                .accessibilityLabel(Text(verbatim: summary))
                .accessibilityValue(Text(verbatim: spoken(current)))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: move(1)
                    case .decrement: move(-1)
                    @unknown default: break
                    }
                }
            HStack {
                Text(verbatim: shortDate(first))
                Spacer()
                Text(verbatim: shortDate(last))
            }
            .couliFont(.caption)
            .foregroundStyle(CouliColor.textSecondary)
            .accessibilityHidden(true)
            HStack(spacing: CouliSpacing.s2) {
                step(-1)
                selection(current)
                    .frame(maxWidth: .infinity)
                step(1)
            }
        }
    }

    private var chart: some View {
        Chart(trend.points, id: \.day) { point in
            LineMark(x: .value("day", Double(point.day)), y: .value("price", point.priceFen))
                .interpolationMethod(.stepEnd)
                .foregroundStyle(CouliColor.brandEmphasis)
            PointMark(x: .value("day", Double(point.day)), y: .value("price", point.priceFen))
                .symbolSize(point.day == trend.points[index].day ? CouliSpacing.s12 * 2 : CouliSpacing.s4)
                .foregroundStyle(CouliColor.brandEmphasis)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartXScale(range: .plotDimension(padding: CouliSpacing.s2))
        .chartYScale(domain: .automatic(includesZero: false), range: .plotDimension(padding: CouliSpacing.s2))
        .frame(height: CouliSpacing.s16 + CouliSpacing.s8)
        .chartOverlay { proxy in
            // 两轴均隐藏，图与覆盖层同宽；用图表反算日期，不按采样序号等分。
            Color.clear
                .contentShape(Rectangle())
                .simultaneousGesture(SpatialTapGesture().onEnded { select(at: $0.location.x, in: proxy) })
                .simultaneousGesture(DragGesture().onChanged { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    select(at: value.location.x, in: proxy)
                })
        }
    }

    private func select(at position: CGFloat, in proxy: ChartProxy) {
        guard let day = proxy.value(atX: position, as: Double.self) else { return }
        selectedDay = trend.points.min { abs(Double($0.day) - day) < abs(Double($1.day) - day) }?.day
    }

    private func move(_ step: Int) {
        let next = index + step
        guard trend.points.indices.contains(next) else { return }
        selectedDay = trend.points[next].day
    }

    private func step(_ delta: Int) -> some View {
        let previous = delta < 0
        return Button { move(delta) } label: {
            Image(systemName: previous ? "chevron.left" : "chevron.right")
                .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                .contentShape(Rectangle())
        }
        .keyboardShortcut(previous ? .leftArrow : .rightArrow, modifiers: [])
        .disabled(!trend.points.indices.contains(index + delta))
        .accessibilityLabel(Text(verbatim: texts.text(previous ? "price_trend.previous" : "price_trend.next")))
        .accessibilityIdentifier(previous ? "product.priceTrend.previous" : "product.priceTrend.next")
    }

    private func selection(_ point: ProductPriceTrend.Point) -> some View {
        let date = Text(verbatim: label(point))
        let price = Text(verbatim: CouliFormat.money(fen: point.priceFen)).monospacedDigit()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: CouliSpacing.s3) { date; price }
                .fixedSize(horizontal: true, vertical: false)
            VStack(spacing: CouliSpacing.s1) { date; price }
                .fixedSize(horizontal: false, vertical: true)
        }
        .couliFont(.footnote, weight: .couliSemibold)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken(point)))
        .accessibilityIdentifier("product.priceTrend.selection")
    }

    private func shortDate(_ point: ProductPriceTrend.Point) -> String {
        String(point.date.suffix(5)).replacingOccurrences(of: "-", with: "/")
    }

    private func label(_ point: ProductPriceTrend.Point) -> String {
        let parts = point.date.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]) else { return point.date }
        return texts.format("price_trend.date", ["month": String(month), "day": String(day)])
    }

    private func spoken(_ point: ProductPriceTrend.Point) -> String {
        label(point) + " " + CouliFormat.moneySpoken(fen: point.priceFen)
    }
}
