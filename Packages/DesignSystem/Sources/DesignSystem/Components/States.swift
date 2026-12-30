import SwiftUI
import UIKit

// MARK: - EmptyState / ErrorState

/// 错误态：同空态结构，三角图标。出现时立即播报「标题，说明」，播报完把读屏焦点移到【重试】
/// （adaptation-a11y-spec §10「加载失败：立即读，焦点到【重试】」）。
/// 先播报再移焦：移焦会打断正在读的播报，所以等系统的「播报结束」通知（只认本错误态那一条）再移；
/// 通知没来时按兜底时长移焦；读屏没开时不等。规则见 `ErrorStateFocusCoordinator`。
public struct ErrorState: View {
    private let title: String
    private let message: String?
    private let retryTitle: String
    private let retry: () -> Void
    @AccessibilityFocusState private var retryFocused: Bool
    @State private var coordinator = ErrorStateFocusCoordinator()

    public init(title: String, message: String? = nil, retryTitle: String, retry: @escaping () -> Void) {
        self.title = title
        self.message = message
        self.retryTitle = retryTitle
        self.retry = retry
    }

    private var announcement: String {
        ErrorStateFocusCoordinator.announcement(title: title, message: message)
    }

    public var body: some View {
        StateLayout(
            icon: .alert,
            title: title,
            message: message,
            actionTitle: retryTitle,
            action: retry,
            actionFocus: $retryFocused
        )
        // 标题 / 说明变化（换了一次错误）视为新的错误态：重新播报、重新移焦；同一错误重绘不重复。
        .task(id: announcement) {
            let effects = coordinator.appear(
                announcement: announcement,
                voiceOverRunning: UIAccessibility.isVoiceOverRunning
            )
            apply(effects)
            guard coordinator.isWaitingForAnnouncement else {
                return
            }
            try? await Task.sleep(nanoseconds: ErrorStateFocusCoordinator.fallbackDelayNanos)
            guard !Task.isCancelled else {
                return
            }
            apply(coordinator.fallbackElapsed())
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.announcementDidFinishNotification)) {
            let finished = $0.userInfo?[UIAccessibility.announcementStringValueUserInfoKey] as? String
            apply(coordinator.announcementFinished(finished))
        }
    }

    private func apply(_ effects: [ErrorStateFocusCoordinator.Effect]) {
        for effect in effects {
            switch effect {
            case let .announce(text):
                // 默认（非排队）播报：立即读，打断当前朗读。
                UIAccessibility.post(notification: .announcement, argument: text)
            case .focusRetry:
                retryFocused = true
            }
        }
    }
}

/// ErrorState 的播报与移焦顺序（纯逻辑，单测覆盖）：
/// 1. 出现（或换成新的错误内容）：播报一次「标题，说明」；读屏没开时同时移焦（无需等待）。
/// 2. 读屏开着：等本条播报的「播报结束」通知再移焦到【重试】（不认别的播报的结束通知）；
///    通知丢失时兜底时长到了也移焦。移焦只做一次，之后的通知 / 兜底都不再动焦点。
/// 3. 同一内容重绘不重复播报、不重复移焦。
struct ErrorStateFocusCoordinator: Equatable {
    enum Effect: Equatable {
        case announce(String)
        case focusRetry
    }

    enum Phase: Equatable {
        case idle
        case waitingForAnnouncement(String)
        case focused(String)
    }

    /// 兜底：播报结束通知迟迟不来时（被系统丢弃等），过这么久也把焦点移到【重试】。
    static let fallbackDelayNanos: UInt64 = 8_000_000_000

    private(set) var phase: Phase = .idle

    static func announcement(title: String, message: String?) -> String {
        [title, message].compactMap(\.self).joined(separator: PriceTerms.spokenPause)
    }

    var isWaitingForAnnouncement: Bool {
        if case .waitingForAnnouncement = phase {
            return true
        }
        return false
    }

    mutating func appear(announcement: String, voiceOverRunning: Bool) -> [Effect] {
        switch phase {
        case let .waitingForAnnouncement(current) where current == announcement:
            return []
        case let .focused(current) where current == announcement:
            return []
        default:
            break
        }
        if voiceOverRunning {
            phase = .waitingForAnnouncement(announcement)
            return [.announce(announcement)]
        }
        phase = .focused(announcement)
        return [.announce(announcement), .focusRetry]
    }

    mutating func announcementFinished(_ finished: String?) -> [Effect] {
        guard case let .waitingForAnnouncement(current) = phase, finished == current else {
            return []
        }
        phase = .focused(current)
        return [.focusRetry]
    }

    mutating func fallbackElapsed() -> [Effect] {
        guard case let .waitingForAnnouncement(current) = phase else {
            return []
        }
        phase = .focused(current)
        return [.focusRetry]
    }
}

/// 空态 / 错误态共用的排法（`EmptyState.swift` 也用）。
struct StateLayout: View {
    let icon: CouliIcon
    let title: String
    let message: String?
    let actionTitle: String?
    var actionKind = CouliButtonKind.secondary
    var showsIllustration = true
    var verticalPadding = CouliSpacing.s8
    /// 图标的测量编号（缺省 nil 不量）。
    var iconProbeID: String?
    let action: () -> Void
    /// 按钮的读屏焦点绑定（ErrorState 用来把焦点移到【重试】）；nil 时不绑定。
    var actionFocus: AccessibilityFocusState<Bool>.Binding?

    var body: some View {
        VStack(spacing: CouliSpacing.s3) {
            if showsIllustration {
                RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous)
                    .fill(CouliColor.backgroundMuted)
                    .frame(
                        width: CouliPendingTokenMetric.emptyIllustration,
                        height: CouliPendingTokenMetric.emptyIllustration
                    )
                    .overlay(
                        CouliIconView(icon, size: CouliPendingTokenMetric.emptyIcon)
                            .foregroundColor(CouliColor.textSecondary)
                            .modifier(OptionalProbe(id: iconProbeID, role: "icon"))
                    )
                    .accessibilityHidden(true)
                    .padding(.bottom, CouliSpacing.s3)
            }
            VStack(spacing: CouliSpacing.s1) {
                Text(verbatim: title)
                    .couliFont(.body, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                if let message {
                    Text(verbatim: message)
                        .couliFont(.footnote)
                        .foregroundColor(CouliColor.textSecondary)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            if let actionTitle {
                CouliButton(actionTitle, kind: actionKind, action: action)
                    .modifier(OptionalAccessibilityFocus(binding: actionFocus))
                    .padding(.top, CouliSpacing.s2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, verticalPadding)
        .padding(.horizontal, CouliSpacing.s4)
    }
}

/// 有编号时上报测量，没有时原样返回。
private struct OptionalProbe: ViewModifier {
    let id: String?
    let role: String

    func body(content: Content) -> some View {
        if let id {
            content.couliProbe(id, role: role)
        } else {
            content
        }
    }
}

/// 有绑定时挂 `accessibilityFocused`，没有时原样返回。
private struct OptionalAccessibilityFocus: ViewModifier {
    let binding: AccessibilityFocusState<Bool>.Binding?

    func body(content: Content) -> some View {
        if let binding {
            content.accessibilityFocused(binding)
        } else {
            content
        }
    }
}

// MARK: - Skeleton

/// 骨架块：中性浅底、小圆角（GUIDE §3「骨架屏」）。读屏忽略，容器另给「加载中」状态。
public struct SkeletonBlock: View {
    private let width: CGFloat?
    private let height: CGFloat

    public init(width: CGFloat? = nil, height: CGFloat) {
        self.width = width
        self.height = height
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous)
            .fill(CouliColor.backgroundMuted)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .accessibilityHidden(true)
    }
}

/// 列表商品卡骨架（GUIDE §3「搜索结果加载骨架」）：白卡 + 96 图片块 + 右栏三条（100% / 70% / 40%）+ 右下按钮块 88×36。
public struct ProductCardSkeleton: View {
    private let accessibilityLabel: String

    /// - Parameter accessibilityLabel: 容器读屏名称（「加载中」类字典文案）。
    public init(accessibilityLabel: String) {
        self.accessibilityLabel = accessibilityLabel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            HStack(alignment: .top, spacing: CouliSpacing.s3) {
                SkeletonBlock(width: CouliComponentMetric.listImage, height: CouliComponentMetric.listImage)
                GeometryReader { proxy in
                    VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                        SkeletonBlock(width: proxy.size.width, height: CouliSpacing.s4)
                        SkeletonBlock(width: proxy.size.width * 0.7, height: CouliSpacing.s4)
                        SkeletonBlock(width: proxy.size.width * 0.4, height: CouliSpacing.s6)
                    }
                }
                .frame(height: CouliComponentMetric.listImage)
            }
            HStack {
                Spacer()
                SkeletonBlock(width: CouliSpacing.s16 + CouliSpacing.s6, height: CouliSpacing.s8 + CouliSpacing.s1)
            }
        }
        .couliCard(padding: CouliSpacing.s3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
    }
}
