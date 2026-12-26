import DesignSystem
import SwiftUI

struct AgreementRouteView: View {
    let online: H5RouteView
    @EnvironmentObject private var web: AppWeb

    var body: some View {
        if let bundle = BundledAgreements.current, let document = bundle.localCopy(
            for: online.destination, legal: web.config.store.value(key: "legal"),
            trusted: !web.config.store.trustedOrigins.isEmpty
        ) {
            BundledAgreementView(document: document, draft: bundle.status == .reviewDraft)
        } else {
            online
        }
    }
}

/// 首启和基本模式都能离线阅读。纯文本渲染，不启动 WebView、JSBridge 或任何第三方资源。
struct BundledAgreementView: View {
    let document: BundledAgreement
    let draft: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                Text(verbatim: ShellDraftTexts.documentVersion(document.version, draft: draft))
                    .couliFont(.footnote)
                    .foregroundColor(draft ? CouliColor.brandEmphasis : CouliColor.textSecondary)
                    .accessibilityIdentifier("agreement.version")
                ForEach(document.blocks.indices, id: \.self) { index in
                    block(document.blocks[index])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(CouliSpacing.s4)
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .accessibilityIdentifier("agreement.offline." + document.type)
    }

    @ViewBuilder
    private func block(_ value: BundledAgreement.Block) -> some View {
        switch value.style {
        case .heading:
            Text(verbatim: value.text)
                .couliFont(.body, weight: .couliBold)
                .foregroundColor(CouliColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
        case .paragraph, .item:
            Text(verbatim: value.text)
                .couliFont(.body)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
