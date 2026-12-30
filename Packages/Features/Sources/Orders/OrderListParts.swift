import DesignSystem
import Generated
import OrderCore
import SwiftUI
import UIKit

// APP-08v-a 订单列表与详情的小部件：带测量的文字、单号 +【复制】排法（详情商品卡）、一个金额的一行。
// 测量只在有接收方（Debug 测试宿主）时上报，Release 没有接收方、不多画任何视图。

/// 令牌文字 + 测量（实际字号随系统字号缩放，与 `couliFont` 同一缩放曲线）。`probeID` 为 nil 时不量。
struct OrderProbedText: View {
    let text: String
    let style: CouliTextStyle
    var weight: Font.Weight = .regular
    var monospacedDigits = false
    var probeID: String?
    @ScaledMetric private var size: CGFloat

    init(_ text: String, style: CouliTextStyle, weight: Font.Weight = .regular, monospacedDigits: Bool = false,
         probeID: String? = nil) {
        self.text = text
        self.style = style
        self.weight = weight
        self.monospacedDigits = monospacedDigits
        self.probeID = probeID
        _size = ScaledMetric(wrappedValue: style.baseSize, relativeTo: style.relativeTo)
    }

    var body: some View {
        let label = Text(verbatim: text).couliFont(style, weight: weight, monospacedDigits: monospacedDigits)
        if let probeID {
            label.couliTextProbe(probeID, role: "text", text: text, fontSize: size, baseFontSize: style.baseSize)
        } else {
            label
        }
    }
}

extension View {
    /// 可选编号的测量（nil 不量）。
    @ViewBuilder
    func orderProbe(_ id: String?, role: String = "box") -> some View {
        if let id {
            couliProbe(id, role: role)
        } else {
            self
        }
    }
}

// MARK: - 单号 +【复制】

/// 列表卡右列的「订单号 {no}」+【复制】（brief §2.2）：单号 12 次文字等宽数字；自购单【复制】12 强调色紧随、命中区 44（不撑高行）；
/// 分享单只显示脱敏原样、没有【复制】。整卡读屏另由卡片给出，这里的文字不单独进读屏；【复制】是独立的第二个目标。
/// 单号任何字号、宽度都不在中间断（D10-1230 判据 1）：按顺序取第一种放得下的排法——
/// ① 一行「订单号 单号【复制】」；② 「订单号 单号」一行、【复制】换到下一行；③ 「订单号」/ 单号 / 【复制】各一行；
/// ④ 单号整段也放不下：「订单号 单号」一行在框内横向滚动（末端渐隐 + 滚动指示器，D10-1265）、【复制】在下一行。【复制】离开单号那一行时带描边（D10-1223 按钮口径）。
/// 测量：`.number` = 「订单号 + 单号」的实际排版框（横滑时是滚动内容里的文字框），`.copy.label` = 【复制】字，`.copy` = 命中区。
struct OrderListNumber: View {
    let summary: OrderSummary
    let texts: OrderTexts
    let probe: String
    let onCopy: (String) -> Void
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = CouliTextStyle.caption.baseSize

    var body: some View {
        let number = OrderNumberDisplay.view(summary)
        if let raw = number.text {
            let text = texts.format(OrderKeys.orderNo, ["no": raw])
            let range = text.range(of: raw)
            let prefix = range.map { String(text[..<$0.lowerBound]) } ?? ""
            let rest = range.map { String(text[$0.lowerBound...]) } ?? text
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s2) {
                    line(text).probedNumber(probe, text: text, size: size)
                    if number.copyable {
                        copyInline(raw)
                    }
                }
                VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                    line(text).probedNumber(probe, text: text, size: size)
                    if number.copyable {
                        copyBoxed(raw)
                    }
                }
                VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                    // 两行按令牌行高（12 → 18）排，同多行正文
                    VStack(alignment: .leading, spacing: 0) {
                        line(prefix.trimmingCharacters(in: .whitespaces)).couliLineBox(.caption)
                        line(rest).couliLineBox(.caption)
                    }
                    .probedNumber(probe, text: text, size: size)
                    if number.copyable {
                        copyBoxed(raw)
                    }
                }
                VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                    CouliDigitsScroller(probe: probe + ".number") {
                        line(text).probedNumber(probe, text: text, size: size)
                    }
                    // 单号由整卡一项读出；横滑条本身不进读屏（否则多出一个空名称的停留点，NUM-WRAP r2 S2-1）
                    .accessibilityHidden(true)
                    if number.copyable {
                        copyBoxed(raw)
                    }
                }
            }
            .foregroundColor(CouliColor.textSecondary)
        }
    }

    /// 一行不折的文字（单号整段）。
    private func line(_ value: String) -> some View {
        Text(verbatim: value).couliFont(.caption, monospacedDigits: true)
            .lineLimit(1)
            .fixedSize()
            .accessibilityHidden(true)
    }

    private func copyLabel() -> some View {
        OrderProbedText(texts.text(OrderKeys.copy), style: .caption, probeID: probe + ".copy.label")
            .foregroundColor(CouliColor.brandEmphasis)
            .fixedSize()
            .accessibilityHidden(true)
    }

    /// 紧跟单号的【复制】：视觉是字，命中区 44 居中盖住字、不参与行高。
    private func copyInline(_ raw: String) -> some View {
        copyLabel()
            .overlay { copyButton(raw) }
    }

    /// 换到下一行的【复制】：描边按钮（D10-1223），命中区 = 按钮框（≥ 44）。
    private func copyBoxed(_ raw: String) -> some View {
        Button {
            onCopy(raw)
        } label: {
            copyLabel()
                .couliTextButtonOutline(true)
                .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle())
        .couliProbe(probe + ".copy", role: "hit")
        .accessibilityLabel(Text(verbatim: copySpoken(raw)))
        .accessibilityIdentifier("order.copy")
    }

    /// 【复制】读「复制订单号 {本行完整单号}」（FU-IOS-A11Y-05，D10-1248 ⑨：列表与详情同读完整单号，同屏各行能区分）。
    private func copySpoken(_ raw: String) -> String {
        texts.format(OrderKeys.copySpoken, ["no": raw])
    }

    private func copyButton(_ raw: String) -> some View {
        Button {
            onCopy(raw)
        } label: {
            Color.clear
                .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle())
        .couliProbe(probe + ".copy", role: "hit")
        .accessibilityLabel(Text(verbatim: copySpoken(raw)))
        .accessibilityIdentifier("order.copy")
    }
}

private extension View {
    /// 单号测量：框 = 「订单号 + 单号」的实际排版框。
    func probedNumber(_ probe: String, text: String, size: CGFloat) -> some View {
        couliTextProbe(probe + ".number", role: "text", text: text, fontSize: size,
                       baseFontSize: CouliTextStyle.caption.baseSize)
    }
}

// MARK: - 一个金额（标签 + 金额）

/// 「预估返 ¥2.34」这样一行（列表卡末行、详情大金额、详情实付行共用）：标签与金额同一行；放不下时金额换到标签下一行；金额段本身也放不下
/// （320 宽、辅助字号档）时在框内横向滚动（末端渐隐，同单号排法）。金额段始终单行、不截断、不缩字。金额为 nil 时只有标签（不补 0）。
/// 颜色由调用方给（foregroundColor）。`probe`：金额段测量编号（标签另报 `<probe>.label`）。
struct OrderAmountLine: View {
    let label: String
    let amount: String?
    let style: CouliTextStyle
    let weight: Font.Weight
    let probe: String?
    @ScaledMetric private var size: CGFloat

    init(label: String, amount: String?, style: CouliTextStyle, weight: Font.Weight, probe: String?) {
        self.label = label
        self.amount = amount
        self.style = style
        self.weight = weight
        self.probe = probe
        _size = ScaledMetric(wrappedValue: style.baseSize, relativeTo: style.relativeTo)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s1) {
                labelText.fixedSize()
                amountText
            }
            VStack(alignment: .leading, spacing: 0) {
                labelText
                amountText
            }
            VStack(alignment: .leading, spacing: 0) {
                labelText
                if amount != nil {
                    CouliDigitsScroller(probe: probe.map { $0 + ".scroller" }) { amountText }
                }
            }
        }
    }

    private var labelText: some View {
        OrderProbedText(label, style: style, weight: weight, probeID: probe.map { $0 + ".label" })
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var amountText: some View {
        if let amount {
            CouliUnbreakableText(amount, size: style.baseSize, weight: weight, relativeTo: style.relativeTo,
                                 probeID: probe, role: "amount", lineHeightMultiple: style.lineHeightMultiple,
                                 naturalWidth: naturalWidth(amount))
                .id(size)
        }
    }

    /// 同一字体（系统字体、等宽数字）下金额段的单行宽度（APP-06v K6：隐藏副本在环境变化时不一定再报一次）。
    private func naturalWidth(_ text: String) -> CGFloat {
        let uiWeight: UIFont.Weight = switch weight {
        case .bold: .bold
        case .semibold: .semibold
        case .medium: .medium
        default: .regular
        }
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: uiWeight)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }
}
