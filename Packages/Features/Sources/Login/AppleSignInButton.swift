import AuthenticationServices
import DesignSystem
import SwiftUI
import UIKit

/// 【通过 Apple 登录】：系统官方按钮（`ASAuthorizationAppleIDButton`，03 §3.5、§10.2；APP-17-ios-apple），图形、文字、读屏名都由系统画，
/// 不自绘。浅色外观取黑底白字，深色取白底黑字。
///
/// 不用 SwiftUI 的 `SignInWithAppleButton`：它一点就直接发起系统授权，而这里要先确认协议、再向服务端取 nonce，点击只交给 `action`。
///
/// 高度与【获取验证码】（`CouliButton` 单行标题）同一套排版：用隐藏的同字号文字撑出来，随字号长高；系统按钮按高度放大文字，放不下时自己缩小。
struct AppleSignInButton: View {
    /// 进行中（转圈）时的读屏名；平时读屏名由系统按钮自带。
    let title: String
    let isEnabled: Bool
    let isLoading: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    static let identifier = "login.apple"

    var body: some View {
        Text(verbatim: title)
            .couliFont(.body, weight: .couliSemibold)
            .lineLimit(1)
            .padding(.vertical, CouliComponentMetric.buttonPaddingBlock)
            .frame(maxWidth: .infinity, minHeight: CouliComponentMetric.buttonMinHeight)
            .hidden()
            .overlay {
                if isLoading {
                    // 官方按钮不能往里加东西：进行中原位换成转圈，占位不变，页面不跳
                    ZStack {
                        Color.clear
                        ProgressView().progressViewStyle(.circular)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: title))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier(Self.identifier)
                    .disabled(true)
                } else {
                    // 外观切换时重建系统按钮。禁用交给系统控件与读屏容器，不在按钮上叠透明度。
                    OfficialAppleButton(
                        style: colorScheme == .dark ? .white : .black, isEnabled: isEnabled, action: action
                    )
                    .id(colorScheme)
                    .allowsHitTesting(isEnabled)
                }
            }
    }
}

private struct OfficialAppleButton: UIViewRepresentable {
    let style: ASAuthorizationAppleIDButton.Style
    let isEnabled: Bool
    let action: () -> Void

    func makeUIView(context _: Context) -> AppleButtonContainer {
        AppleButtonContainer(style: style)
    }

    func updateUIView(_ view: AppleButtonContainer, context: Context) {
        view.action = action
        view.setEnabled(isEnabled && context.environment.isEnabled)
    }
}

/// 系统按钮的容器，补两件它自己做不到的事：
/// - 它自带「宽 130…375、高 30…64」的约束，大屏通栏和大字号会超出：按 frame 铺满，不加约束，不与它冲突；
/// - 它的读屏状态固定只报「按钮」，不可用时也不报「变暗」，外面设了也不生效：由容器当读屏元素，名字仍取系统按钮的。
final class AppleButtonContainer: UIView {
    let button: ASAuthorizationAppleIDButton
    var action: () -> Void = {}

    init(style: ASAuthorizationAppleIDButton.Style) {
        button = ASAuthorizationAppleIDButton(type: .signIn, style: style)
        super.init(frame: .zero)
        button.cornerRadius = CouliRadius.button
        isAccessibilityElement = true
        accessibilityLabel = button.accessibilityLabel
        accessibilityIdentifier = AppleSignInButton.identifier
        button.addAction(UIAction { [weak self] _ in
            guard let self, button.isEnabled else { return }
            action()
        }, for: .touchUpInside)
        addSubview(button)
    }

    func setEnabled(_ enabled: Bool) {
        button.isEnabled = enabled
        accessibilityTraits = enabled ? .button : [.button, .notEnabled]
    }

    /// 读屏双击。
    override func accessibilityActivate() -> Bool {
        guard button.isEnabled else { return false }
        action()
        return true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = bounds
    }
}
