import DesignSystem
import Generated
import OrderCore
import SwiftUI

/// 平台和月份共用系统半屏。固定标题和关闭按钮，正文只有一个滚动区。
struct OrderFilterContent: View {
    @ObservedObject var config: OrderListPageConfig
    @ObservedObject var controller: OrderListController
    let request: OrderFilterRequest
    var didLoad: () -> Void = {}

    private var texts: OrderTexts {
        config.texts
    }

    private var snapshot: OrderListSnapshot {
        controller.snapshot
    }

    var body: some View {
        let platform = request.kind == .platform
        return CouliSheet(
            title: texts.text(platform ? OrderKeys.filterPlatform : OrderKeys.filterMonth),
            closeLabel: texts.text(OrderKeys.filterClose),
            closeID: "orders.filter.close",
            alwaysScrollBody: true,
            systemPresentation: true,
            onClose: { config.closeFilter(request) },
            content: {
                if platform {
                    options(OrderPlatformOptions.platforms, selected: snapshot.query.platform) {
                        $0.map { texts.text("platform." + $0) } ?? texts.text(OrderKeys.allPlatforms)
                    }
                } else {
                    VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                        OrderProbedText(texts.text(OrderKeys.monthNote), style: .footnote, probeID: "orders.sheet.note")
                            .foregroundColor(CouliColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        options(OrderMonthOptions.months(snapshot.earliestVisibleDate, nowMs: config.now()),
                                selected: snapshot.query.month) { option in
                            option.flatMap(OrderFormat.monthParts).map {
                                texts.format(OrderKeys.monthItem, ["year": $0.year, "month": $0.month])
                            } ?? texts.text(OrderKeys.allMonths)
                        }
                    }
                }
            },
            actions: { EmptyView() }
        )
    }

    private func options(_ values: [String], selected: String?, label: @escaping (String?) -> String) -> some View {
        let options: [String?] = [nil] + values
        return VStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                if option != nil {
                    sheetDivider
                }
                sheetRow(label(option), selected: selected == option, id: option ?? "all",
                         platform: request.kind == .platform ? option : nil) {
                    let before = controller.readSequence
                    config.selectFilter(option, in: request)
                    if controller.readSequence != before {
                        didLoad()
                    }
                }
            }
        }
    }

    /// 选项间 1 分隔线（`border.subtle`）。
    var sheetDivider: some View {
        Rectangle().fill(CouliColor.borderSubtle).frame(height: 1).accessibilityHidden(true)
    }

    /// 半屏选项行（≥ 44，iOS 命中区；系统半屏内预留缩放余量）：平台项前 20 官方图标（装饰，读屏只读平台名一次）；选中 17/600 `brand.emphasis` + 右侧圆圈对勾。
    func sheetRow(_ label: String, selected: Bool, id: String, platform: String? = nil,
                  action: @escaping () -> Void) -> some View {
        let probe = "orders.sheet.option.\(id)"
        return Button(action: action) {
            HStack(spacing: CouliSpacing.s2) {
                if let platform, PlatformIcon.hasBuiltinImage(platform) {
                    PlatformIcon(platformCode: platform, size: .select)
                        .couliProbe(probe + ".icon", role: "icon")
                }
                OrderProbedText(label, style: .body, weight: selected ? .couliSemibold : .regular,
                                probeID: probe + ".label")
                    .foregroundColor(selected ? CouliColor.brandEmphasis : CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: CouliSpacing.s2)
                if selected {
                    CouliIconView(.check, size: CouliComponentMetric.iconMedium)
                        .foregroundColor(CouliColor.brandEmphasis)
                        .couliProbe(probe + ".check", role: "icon")
                }
            }
            .frame(minHeight: CouliHitTarget.systemSheetMinimum)
            .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle())
        .disabled(snapshot.blocked)
        .couliProbe(probe, role: "row")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("orders.option.\(id)")
    }
}
