import SwiftUI
import UIKit

/// 页顶轻提示（复制、保存等）：白底浮层阴影、墨棕字、左侧 20 图标（按类型，缺省成功勾）；出现时礼貌播报同文（adaptation-a11y-spec §10）。
public struct Toast: View {
    private let message: String
    private let icon: CouliToastIcon

    public init(_ message: String, icon: CouliToastIcon = .success) {
        self.message = message
        self.icon = icon
    }

    public var body: some View {
        HStack(spacing: CouliSpacing.s2) {
            if let symbol = icon.icon {
                CouliIconView(symbol, size: CouliComponentMetric.iconMedium, relativeTo: .footnote)
                    .foregroundColor(icon.color)
            }
            Text(verbatim: message)
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, CouliSpacing.s4)
        .padding(.vertical, CouliSpacing.s3)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous).fill(CouliColor.backgroundSurface)
                .couliShadow(.floating)
        )
        .accessibilityElement(children: .combine)
    }
}

/// 一次轻提示请求。每次 `init` 生成新 `id`：同一段文字再提示一次也是新请求（会重新计时、重新播报）。
public struct CouliToastMessage: Equatable, Sendable {
    public let id: UUID
    public let text: String
    /// 左侧图标类型（缺省成功勾，既有调用不变）。
    public let icon: CouliToastIcon
    /// 不走 Toast 自己的礼貌播报（调用方另有唯一播报出口，如「我的」刷新失败要 assertive；缺省 false，既有调用不变）。
    public let silent: Bool

    public init(_ text: String) {
        self.init(text, icon: .success)
    }

    public init(_ text: String, icon: CouliToastIcon, silent: Bool = false) {
        id = UUID()
        self.text = text
        self.icon = icon
        self.silent = silent
    }
}

/// Toast 的播报规则（adaptation-a11y-spec §10）：首次出现、显示期间换成新内容、同文再提示一次，都播报一次；
/// 同一个请求（id 不变）重绘不重复播报；置空不播报。
enum ToastAnnouncement {
    static func text(previous: CouliToastMessage?, current: CouliToastMessage?) -> String? {
        guard let current, current.id != previous?.id, !current.silent else {
            return nil
        }
        return current.text
    }

    /// 礼貌播报：排队等当前朗读结束，不打断。
    @MainActor static func post(_ text: String) {
        let announcement = NSAttributedString(
            string: text,
            attributes: [.accessibilitySpeechQueueAnnouncement: true]
        )
        UIAccessibility.post(notification: .announcement, argument: announcement)
    }
}

private struct ToastModifier: ViewModifier {
    @Binding var message: CouliToastMessage?
    let duration: TimeInterval
    /// 额外下移（让出盖在同一页面里的导航栏，APP-06v-b：轻提示在导航栏下约 8）。
    let topInset: CGFloat
    let reservesSpace: Bool
    /// 上一次已播报的请求（同一请求重绘、视图重挂时不重复播报）。
    @State private var announced: CouliToastMessage?

    @ViewBuilder private var banner: some View {
        if let message {
            Toast(message.text, icon: message.icon)
                .padding(.horizontal, CouliSpacing.s4)
                .padding(.top, CouliSpacing.s2 + topInset)
                .transition(.move(edge: .top).combined(with: .opacity))
                // id 变化（首次出现、换内容、同文再提示）都会重跑：播报一次并重新计时。
                .task(id: message.id) {
                    if let text = ToastAnnouncement.text(previous: announced, current: message) {
                        announced = message
                        ToastAnnouncement.post(text)
                    }
                    try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                    if !Task.isCancelled, self.message?.id == message.id {
                        self.message = nil
                    }
                }
        }
    }

    func body(content: Content) -> some View {
        Group {
            if reservesSpace {
                VStack(spacing: 0) {
                    banner.padding(.bottom, message == nil ? 0 : CouliSpacing.s2)
                    content
                }
                .background(CouliColor.backgroundCanvas)
            } else {
                content.overlay(alignment: .top) { banner }
            }
        }
        .animation(.easeInOut, value: message)
    }
}

public extension View {
    /// 页顶轻提示；`message` 置非空即显示，`duration` 秒后自动消失。显示期间再置一个新的 `CouliToastMessage`
    /// （不论文字是否相同）会换内容、重新计时并重新播报。
    /// `topInset`：页顶有自绘导航栏时让出它的高度（缺省 0，既有调用不变）。
    /// `reservesSpace`：顶部有不可遮盖的页面操作时，在导航栏下留出提示的实际高度。
    func couliToast(_ message: Binding<CouliToastMessage?>, duration: TimeInterval = 2,
                    topInset: CGFloat = 0, reservesSpace: Bool = false) -> some View {
        modifier(ToastModifier(message: message, duration: duration, topInset: topInset, reservesSpace: reservesSpace))
    }
}
