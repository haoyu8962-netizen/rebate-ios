import DesignSystem
import ProductSearch
import SwiftUI

/// 用户主动发起的说明页。沿用购买授权的说明与控件，不启动购买，也不占用自动弹窗次数。
struct ShareAuthorizationExplanation: View {
    let code: Int
    let platform: String
    let texts: SearchTexts
    let proceed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size
    @AccessibilityFocusState private var titleFocused: Bool

    private var lines: [String] {
        let input = ["platform_name": texts.text("platform.tag." + platform)]
        var result = ["trade.auth.reason", "trade.auth.privacy"].map { texts.format($0, input) }
        if platform == "taobao" {
            result.append(texts.text("auth_manage.rebind_note"))
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            ScrollView {
                VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                    HStack(alignment: .top, spacing: CouliSpacing.s3) {
                        if PlatformIcon.hasBuiltinImage(platform) {
                            PlatformIcon(platformCode: platform, size: .sheet).accessibilityHidden(true)
                        }
                        Text(verbatim: texts.text("error.\(code)"))
                            .couliFont(.title, weight: .couliBold)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum, alignment: .leading)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityFocused($titleFocused)
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                        }
                        .accessibilityLabel(Text(verbatim: texts.text("trade.close")))
                    }
                    VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                        ForEach(lines, id: \.self) { line in
                            Text(verbatim: line)
                                .couliFont(.body)
                                .fixedSize(horizontal: false, vertical: true)
                                .foregroundColor(CouliColor.textPrimary)
                        }
                    }
                    .padding(CouliSpacing.s4)
                    .background(CouliColor.backgroundMuted, in: RoundedRectangle(cornerRadius: CouliRadius.card))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            CouliButton(texts.text(ProductShareKeys.goAuthorize), fillsWidth: true, action: proceed)
                .accessibilityIdentifier("share.auth.go")
        }
        .padding(.horizontal, CouliSpacing.s5)
        .padding(.top, CouliSpacing.s6)
        .padding(.bottom, CouliSpacing.s4)
        .presentationDetents(size.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("share.authSheet")
        .onAppear { titleFocused = true }
    }
}
