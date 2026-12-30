import SwiftUI

/// 购买失败的列表提示。静态文字与操作都能单独读出，窄屏或大字时将操作换至下一行。
public struct ProductStopBanner: View {
    private let message: String
    private let button: String
    private let close: String
    private let action: () -> Void
    private let dismiss: () -> Void

    public init(message: String, button: String, close: String, action: @escaping () -> Void,
                dismiss: @escaping () -> Void) {
        self.message = message
        self.button = button
        self.close = close
        self.action = action
        self.dismiss = dismiss
    }

    public var body: some View {
        HStack(spacing: CouliSpacing.s1) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: CouliSpacing.s2) {
                    notice.fixedSize()
                    Spacer(minLength: 0)
                    search.fixedSize()
                }
                .accessibilityElement(children: .contain)
                VStack(alignment: .leading, spacing: 0) {
                    notice
                    search
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
            }
            .accessibilitySortPriority(1)
            Button(action: dismiss) {
                Image(systemName: "xmark").couliFont(.footnote, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textSecondary)
                    .frame(width: CouliHitTarget.minimum, height: CouliHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CouliPlainButtonStyle())
            .accessibilityLabel(Text(verbatim: close))
            .accessibilityIdentifier("product.stop.close")
        }
        .padding(.leading, CouliSpacing.s4)
        .padding(.trailing, CouliSpacing.s1)
        .padding(.vertical, CouliSpacing.s1)
        .background(CouliColor.brandSubtle)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("product.stop.banner")
    }

    private var notice: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: message)
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("product.stop.reason")
        }
        .frame(minHeight: CouliHitTarget.minimum, alignment: .leading)
        .accessibilityElement(children: .contain)
        // 同行的按钮比文字高，系统可能按上缘先读按钮。两种排版均先说明原因再提供操作。
        .accessibilitySortPriority(2)
    }

    private var search: some View {
        CouliButton(button, kind: .text, size: .compact, action: action)
            .accessibilityIdentifier("product.stop.similar")
            .accessibilitySortPriority(1)
    }
}
