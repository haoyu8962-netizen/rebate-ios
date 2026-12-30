import DesignSystem
import SwiftUI

/// 手机号输入（D10-1223 / D10-1230 判据 1）：短信登录页与绑定手机号页共用这一个组件，改这里两页一起生效。
/// 系统单行输入框（不用纵向轴）：号码任何字号、任何宽度都只占一行、不在数字中间换行，放不下时框内横向滚动，不缩字号。
/// 只显示本地手机号。粘贴、系统自动填充或已有号码通过相同的校验后再去掉区号，错误输入留给用户修改。
struct PhoneNumberField<Focus: Hashable>: View {
    let text: Binding<String>
    let placeholder: String
    let label: String
    let clearLabel: String
    let identifier: String
    let focus: FocusState<Focus>.Binding
    let focusValue: Focus
    var hint = ""
    var error = false
    var locked = false
    var showsClear: Bool
    let onClear: () -> Void
    @State private var replacement: String?
    @ScaledMetric(relativeTo: CouliTextStyle.title.relativeTo)
    private var lineHeight = CouliTextStyle.title.baseSize * CouliTextStyle.title.lineHeightMultiple

    private var localNumber: Binding<String> {
        Binding(
            get: { replacement ?? PhoneNumber.inputText(text.wrappedValue) },
            set: { typed in
                let local = PhoneNumber.inputText(typed)
                // 系统编辑器仍持有自动填充的原串，下一次视图更新再把校验过的本地号码写回。
                replacement = local == typed ? nil : typed
                text.wrappedValue = local
            }
        )
    }

    var body: some View {
        inputRow
            .onChange(of: replacement) { value in
                if value != nil {
                    replacement = nil
                }
            }
            .background(
                RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                    .fill(locked ? CouliColor.backgroundMuted : CouliColor.backgroundSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                    .strokeBorder(border, lineWidth: isEditing ? CouliComponentMetric.controlBorderWidth * 2
                        : CouliComponentMetric.controlBorderWidth)
            )
    }

    private var isEditing: Bool {
        !locked && focus.wrappedValue == focusValue
    }

    private var border: Color {
        if error {
            return CouliColor.statusErrorText
        }
        if isEditing {
            return CouliColor.focusRing
        }
        return locked ? CouliColor.borderSubtle : CouliColor.borderControl
    }

    /// 未聚焦且有号码时，号码用框内可横滑的一行字显示（系统单行框未聚焦时放不下会截成省略号、藏掉末几位）；点它进入输入。
    private var showsReadout: Bool {
        focus.wrappedValue != focusValue && !text.wrappedValue.isEmpty
    }

    private var inputRow: some View {
        HStack(spacing: 0) {
            TextField(text: localNumber,
                      prompt: Text(verbatim: placeholder).foregroundColor(CouliColor.textSecondary)) {
                Text(verbatim: label)
            }
            .couliFont(.title)
            .foregroundColor(showsReadout ? Color.clear : CouliColor.textPrimary)
            .keyboardType(.phonePad)
            .textContentType(.telephoneNumber)
            .disabled(locked)
            .padding(.horizontal, CouliSpacing.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                if showsReadout {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(verbatim: localNumber.wrappedValue)
                            .couliFont(.title)
                            .foregroundColor(CouliColor.textPrimary)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, CouliSpacing.s3)
                            .frame(maxHeight: .infinity)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if !locked {
                            focus.wrappedValue = focusValue
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .focused(focus, equals: focusValue)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityHint(Text(verbatim: hint))
            .accessibilityIdentifier(identifier)
            if showsClear, !locked {
                Button {
                    onClear()
                    focus.wrappedValue = focusValue
                } label: {
                    CouliIconView(.close, size: CouliComponentMetric.iconMedium)
                        .foregroundColor(CouliColor.textSecondary)
                        .couliHitTarget()
                }
                .buttonStyle(CouliPlainButtonStyle())
                .accessibilityLabel(Text(verbatim: clearLabel))
                .accessibilityIdentifier(identifier + "Clear")
            }
        }
        .frame(minHeight: max(CouliComponentMetric.controlMinHeight + CouliSpacing.s1,
                              lineHeight + 2 * CouliSpacing.s2))
    }
}

extension View {
    /// 绑定手机号页的顶栏底色铺到状态栏，滚动正文在栏下裁切。
    func loginTopBarChrome() -> some View {
        frame(maxWidth: .infinity)
            .background(CouliColor.backgroundCanvas.ignoresSafeArea(edges: .top))
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(CouliColor.borderSubtle)
                    .frame(height: CouliComponentMetric.controlBorderWidth)
                    .accessibilityHidden(true)
            }
            .zIndex(1)
    }
}
