import DesignSystem
import SwiftUI

// MARK: - 小件

/// 协议链接（共性 6、8）：独立的 44pt 命中区（宽、高都不小于命中区下限），读屏为链接。
struct AgreementLinkButton: View {
    let title: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .couliFont(.footnote)
                .foregroundColor(CouliColor.brandEmphasis)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isLink)
        .accessibilityIdentifier(id)
    }
}

/// 协议行里的连接字（「和」「，」）：读屏跳过（复选框与两个链接已表达完整含义）。
struct PlainPiece: View {
    let text: String
    let primary: Bool

    init(_ text: String, primary: Bool = false) {
        self.text = text
        self.primary = primary
    }

    var body: some View {
        Text(verbatim: text)
            .couliFont(.footnote)
            .foregroundColor(primary ? CouliColor.textPrimary : CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: CouliHitTarget.minimum)
            .accessibilityHidden(!primary)
    }
}

/// 用协议名定位整句里的可访问链接，正文、连接词和注册说明均保留契约原文。
@MainActor
struct LoginTerms {
    let prefix: String
    let agreement: String
    let between: String
    let privacy: String
    let suffix: String

    var hint: String {
        String(suffix.drop(while: { $0.isPunctuation }))
    }

    var punctuation: String {
        String(suffix.prefix(while: { $0.isPunctuation }))
    }

    init(_ sentence: String, texts: LoginTexts) {
        agreement = texts.text(LoginKeys.agreeAgreement)
        privacy = texts.text(LoginKeys.agreePrivacy)
        guard let first = sentence.range(of: agreement), let second = sentence[first.upperBound...].range(of: privacy)
        else {
            prefix = texts.text(LoginKeys.agreePrefix)
            between = texts.text(LoginKeys.agreeAnd)
            suffix = texts.text(LoginKeys.agreeSuffix) + texts.text(LoginKeys.agreeHint)
            return
        }
        prefix = String(sentence[..<first.lowerBound])
        between = String(sentence[first.upperBound..<second.lowerBound])
        suffix = String(sentence[second.upperBound...])
    }
}

/// BR-TEXT-14 时间向上取整。先减再除，避免极长的服务端等待时间加一档时溢出。
enum LoginWaitCopy {
    @MainActor
    static func format(seconds: Int, first: Bool, texts: LoginTexts) -> String {
        let key = first ? "login.get_code.wait" : LoginKeys.codeCountdown
        switch seconds {
        case 3600...:
            return texts.format(key + "_hour", ["h": String((seconds - 1) / 3600 + 1)])
        case 61...:
            return texts.format(key + "_min", ["m": String((seconds - 1) / 60 + 1)])
        default:
            return texts.format(key, ["n": String(max(0, seconds))])
        }
    }
}

/// 标签在按钮之外，不改系统登录按钮的样式、点击范围和读屏动作。不可用的方法不显示。
struct PreviousLoginTag<Content: View>: View {
    @ObservedObject var model: LoginViewModel
    let method: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        if model.config.previousMethod == method, !model.config.restricted {
            VStack(alignment: .trailing, spacing: CouliSpacing.s1) {
                CouliTag(model.text("login.last_method_tag"), style: .neutralInfo)
                    .accessibilityIdentifier("login.previous." + method)
                content()
            }
        } else {
            content()
        }
    }
}
