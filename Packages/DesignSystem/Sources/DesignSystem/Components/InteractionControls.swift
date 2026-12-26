import SwiftUI

/// 无取值的条件由系统 Toggle 维护开关语义。带取值的条件、热词、历史记录由 Button 打开或提交。
public struct FilterChip: View {
    private enum Interaction {
        case toggle(Binding<Bool>)
        case action(selected: Bool, showsChevron: Bool, perform: () -> Void)
    }

    private let title: String
    private let interaction: Interaction

    public init(title: String, isOn: Binding<Bool>) {
        self.title = title
        interaction = .toggle(isOn)
    }

    public init(title: String, selected: Bool = false, showsChevron: Bool = false, action: @escaping () -> Void) {
        self.title = title
        interaction = .action(selected: selected, showsChevron: showsChevron, perform: action)
    }

    public var body: some View {
        Group {
            switch interaction {
            case let .toggle(isOn):
                Toggle(isOn: isOn) { label(selected: isOn.wrappedValue, chevron: false) }
                    .toggleStyle(.button)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(isOn.wrappedValue ? CouliColor.brandEmphasis : CouliColor.textPrimary)
            case let .action(selected, chevron, perform):
                Button(action: perform) {
                    label(selected: selected, chevron: chevron)
                        .padding(.horizontal, CouliSpacing.s3)
                        .padding(.vertical, CouliSpacing.s1)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .tint(selected ? CouliColor.brandEmphasis : CouliColor.textPrimary)
                .overlay {
                    Capsule().strokeBorder(selected ? CouliColor.brandEmphasis : CouliColor.borderControl)
                        .allowsHitTesting(false)
                }
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .buttonBorderShape(.capsule)
        .accessibilityShowsLargeContentViewer { Text(verbatim: title) }
    }

    private func label(selected: Bool, chevron: Bool) -> some View {
        HStack(spacing: CouliSpacing.s1) {
            if selected {
                Image(systemName: "checkmark")
                    .accessibilityHidden(true)
            }
            Text(verbatim: title)
                .fixedSize(horizontal: false, vertical: true)
            if chevron {
                CouliIconView(.chevronDown, size: CouliComponentMetric.iconSmall, relativeTo: .footnote)
                    .accessibilityHidden(true)
            }
        }
        .couliFont(.footnote, weight: selected ? .couliSemibold : .regular)
        .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
        .contentShape(Rectangle())
    }
}

/// 系统文本框，保留选择、输入法和粘贴能力。格式校验和提交由页面负责。
public struct CouliTextField: View {
    public enum Kind: Sendable {
        case plain
        case note
        case phone
        case verificationCode
        case password
    }

    private let title: String
    private let kind: Kind
    @Binding private var text: String

    public init(_ title: String, text: Binding<String>, kind: Kind = .plain) {
        self.title = title
        _text = text
        self.kind = kind
    }

    public var body: some View {
        field
            .textFieldStyle(.roundedBorder)
            .couliFont(.body)
            .tint(CouliColor.brandEmphasis)
            .frame(minHeight: CouliHitTarget.minimum)
            .accessibilityLabel(Text(verbatim: title))
    }

    private var prompt: Text {
        Text(verbatim: title).foregroundColor(CouliColor.textSecondary)
    }

    /// 登录、绑定和通用表单共用单行电话输入框。字号、边框和清除按钮留给外层布局。
    public static func phoneInput(_ title: String, text: Binding<String>, prompt: Text) -> some View {
        TextField(text: text, prompt: prompt) { Text(verbatim: title) }
            .keyboardType(.phonePad)
            .textContentType(.telephoneNumber)
    }

    @ViewBuilder
    private var field: some View {
        switch kind {
        case .plain:
            TextField(text: $text, prompt: prompt) { Text(verbatim: title) }
        case .note:
            TextField(text: $text, prompt: prompt, axis: .vertical) { Text(verbatim: title) }
                .lineLimit(2...5)
        case .phone:
            Self.phoneInput(title, text: $text, prompt: prompt)
        case .verificationCode:
            TextField(text: $text, prompt: prompt) { Text(verbatim: title) }
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
        case .password:
            SecureField(text: $text, prompt: prompt) { Text(verbatim: title) }
                .textContentType(.password)
        }
    }
}

/// 开关保留系统样式与语义。标题可附带页面提供的说明。
public struct CouliSwitch<Label: View>: View {
    @Binding private var isOn: Bool
    private let label: Label

    public init(isOn: Binding<Bool>, @ViewBuilder label: () -> Label) {
        _isOn = isOn
        self.label = label()
    }

    public var body: some View {
        Toggle(isOn: $isOn) { label }
            .toggleStyle(.switch)
            .tint(CouliColor.brandPrimary)
    }
}

/// 协议单项确认。默认值、可用状态和同意后的操作由调用方决定。
public struct CouliCheckbox: View {
    @Binding private var isOn: Bool
    private let title: String

    public init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    public var body: some View {
        Toggle(isOn: $isOn) {
            Text(verbatim: title)
                .couliFont(.body)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(AgreementToggleStyle())
    }
}

private struct AgreementToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s2) {
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "checkmark.circle")
                    .foregroundColor(enabled && configuration.isOn ? CouliColor.brandEmphasis : CouliColor
                        .textSecondary)
                    .accessibilityHidden(true)
                configuration.label
                    .foregroundColor(enabled ? CouliColor.textPrimary : CouliColor.textSecondary)
            }
            .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

public extension View {
    /// 数字键盘没有 Return 键。只收起键盘，不发送验证码、不提交表单。
    func couliNumericKeyboardDone(_ title: String, active: Bool, dismiss: @escaping () -> Void) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            CouliNumericKeyboardBar(title, active: active, dismiss: dismiss)
        }
    }
}

/// 数字键盘工具栏。系统的悬浮键盘工具栏在部分系统版本上会遮住底部操作。
/// 普通表单用 couliNumericKeyboardDone 预留空间。系统半屏把本组件和其他操作放在同一个底栏。
public struct CouliNumericKeyboardBar: View {
    private let title: String
    private let active: Bool
    private let dismiss: () -> Void
    @State private var shown = false

    public init(_ title: String, active: Bool, dismiss: @escaping () -> Void) {
        self.title = title
        self.active = active
        self.dismiss = dismiss
    }

    public var body: some View {
        VStack(spacing: 0) {
            if active, shown {
                HStack {
                    Spacer()
                    Button(action: dismiss) {
                        Text(verbatim: title)
                            .couliFont(.body, weight: .couliMedium)
                            .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                            .contentShape(Rectangle())
                    }
                    .tint(CouliColor.brandEmphasis)
                    .accessibilityIdentifier("input.keyboard.done")
                }
                .padding(.horizontal, CouliSpacing.s4)
                .background(.bar)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            shown = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            shown = false
        }
    }
}
