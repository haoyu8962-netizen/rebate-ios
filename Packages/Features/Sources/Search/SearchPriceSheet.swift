import DesignSystem
import SwiftUI

/// 搜索价格半屏。预设与手填只改草稿，确定后才按整数分筛选。
struct SearchPriceSheet: View {
    let texts: SearchTexts
    @Binding var minText: String
    @Binding var maxText: String
    let presets: [SearchPricePreset]
    let canApply: Bool
    let onClose: () -> Void
    let onApply: (Int64?, Int64?) -> Bool
    @State private var selected: SearchPricePreset?
    @State private var rejections = 0
    @FocusState private var focused: Field?

    private enum Field {
        case lower
        case upper
    }

    private var issue: SearchPriceRange.Issue? {
        guard rejections > 0, case let .failure(error) = SearchPriceRange.parse(minText, maxText) else { return nil }
        return error
    }

    var body: some View {
        CouliSheet(
            title: texts.text(SearchKeys.filterPrice),
            closeLabel: texts.text(SearchKeys.sheetClose),
            onClose: onClose
        ) {
            choices
            fields
            if let issue {
                Text(verbatim: texts.text(issue.messageKey))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.statusErrorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .couliAnnounceThenFocus(texts.text(issue.messageKey), trigger: rejections)
                    .accessibilityIdentifier("search.price.invalid")
            }
            Text(verbatim: texts.text(SearchKeys.sheetNote))
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } actions: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: CouliSpacing.s3) { buttons }
                VStack(spacing: CouliSpacing.s3) { buttons }
            }
        }
        .onAppear {
            selected = presets.first { $0.range.minimumText == minText && $0.range.maximumText == maxText }
        }
    }

    @ViewBuilder private var choices: some View {
        if !presets.isEmpty {
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s2) {
                ForEach(presets, id: \.self) { preset in
                    FilterChip(title: texts.text(preset.labelKey), selected: selected == preset) {
                        setPreset(selected == preset ? nil : preset)
                    }
                    .accessibilityIdentifier("search.price.preset." + preset.rawValue)
                }
            }
        }
    }

    private var fields: some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s2) {
            field(.lower, text: $minText, invalid: issue?.lowerInvalid == true)
            field(.upper, text: $maxText, invalid: issue?.upperInvalid == true)
        }
    }

    private func field(_ edge: Field, text: Binding<String>, invalid: Bool) -> some View {
        let title = texts.text(edge == .lower ? SearchKeys.sheetMin : SearchKeys.sheetMax)
        let input = Binding(
            get: { text.wrappedValue },
            set: { value in
                selected = nil
                text.wrappedValue = value
            }
        )
        return VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            Text(verbatim: title)
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            TextField(text: input) { Text(verbatim: title) }
                .keyboardType(.decimalPad)
                .couliFont(.body)
                .foregroundColor(CouliColor.textPrimary)
                .padding(.horizontal, CouliSpacing.s3)
                .frame(minHeight: CouliHitTarget.minimum)
                .background(
                    RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                        .strokeBorder(invalid ? CouliColor.statusErrorText : CouliColor.borderControl, lineWidth: 1)
                )
                .focused($focused, equals: edge)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityIdentifier(edge == .lower ? "search.price.min" : "search.price.max")
        }
        .frame(minWidth: CouliSpacing.s16 * 2)
    }

    @ViewBuilder private var buttons: some View {
        CouliButton(texts.text(SearchKeys.sheetReset), kind: .secondary, fillsWidth: true) {
            setPreset(nil)
        }
        .accessibilityIdentifier("search.price.reset")
        CouliButton(texts.text(SearchKeys.sheetConfirm), kind: .primary,
                    isEnabled: canApply, fillsWidth: true, action: confirm)
            .accessibilityIdentifier("search.price.confirm")
    }

    private func setPreset(_ preset: SearchPricePreset?) {
        focused = nil
        selected = preset
        minText = preset?.range.minimumText ?? ""
        maxText = preset?.range.maximumText ?? ""
        rejections = 0
    }

    private func confirm() {
        guard canApply else { return }
        focused = nil
        switch SearchPriceRange.parse(minText, maxText) {
        case .failure:
            // 同一句提示再次点确定也要播报。错误发生时保留草稿，不请求搜索。
            rejections += 1
        case let .success(range):
            rejections = 0
            _ = onApply(range.lower, range.upper)
        }
    }
}
