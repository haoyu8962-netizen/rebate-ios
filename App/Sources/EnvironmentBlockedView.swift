import DesignSystem
import Generated
import SwiftUI

/// 启动对账清理失败（自动重试一次后仍失败）时的阻断页：一句说明 +「重试」。不进入正常界面。
/// 文案取包内默认文案：通用失败用 error.50001 的 fallback（不带追踪号），按钮用 external_page.retry。
/// TODO(APP-02): 契约补通用键（如 common.load_failed / common.retry）后改用通用键。
struct EnvironmentBlockedView: View {
    let retry: () -> Void

    var body: some View {
        ZStack {
            CouliColor.backgroundCanvas
                .ignoresSafeArea()
            VStack(spacing: CouliSpacing.s4) {
                Text(verbatim: DefaultTexts.fallback("error.50001") ?? "")
                    .couliFont(.body)
                    .foregroundColor(CouliColor.textPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("environment.blocked.message")
                Button(action: retry) {
                    Text(verbatim: DefaultTexts.text("external_page.retry") ?? "")
                        .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                }
                .accessibilityIdentifier("environment.blocked.retry")
            }
            .padding(CouliSpacing.s6)
        }
    }
}
