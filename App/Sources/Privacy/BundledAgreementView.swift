import DesignSystem
import SwiftUI

struct AgreementRouteView: View {
    let online: H5RouteView
    @EnvironmentObject private var web: AppWeb

    var body: some View {
        if let current = web.privacy.agreements?.document(for: online.destination) {
            BundledAgreementView(document: current, draft: false)
        } else if let bundle = BundledAgreements.current, let document = bundle.localCopy(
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
    var current = false

    @AccessibilityFocusState private var focused: Int?
    private static let top = -1

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                    Text(verbatim: current ? ShellDraftTexts.onlineVersion(document.version)
                        : ShellDraftTexts.documentVersion(document.version, draft: draft))
                        .couliFont(.footnote)
                        .foregroundColor(draft ? CouliColor.brandEmphasis : CouliColor.textSecondary)
                        .accessibilityIdentifier("agreement.version")
                        .accessibilityFocused($focused, equals: Self.top)
                        .id(Self.top)
                    ForEach(document.blocks.indices, id: \.self) { index in
                        block(document.blocks[index])
                            .accessibilityFocused($focused, equals: index)
                            .id(index)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(CouliSpacing.s4)
            }
            .background(CouliColor.backgroundCanvas.ignoresSafeArea())
            .navigationTitle(document.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                if !document.chapterIndices.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        outline(proxy)
                    }
                }
            }
            .accessibilityIdentifier("agreement.offline." + document.type)
        }
    }

    private func outline(_ proxy: ScrollViewProxy) -> some View {
        Menu {
            Button(ShellDraftTexts.documentTop) {
                proxy.scrollTo(Self.top, anchor: .top)
                focused = Self.top
            }
            .accessibilityIdentifier("agreement.top")
            ForEach(document.chapterIndices, id: \.self) { index in
                Button(document.blocks[index].text) {
                    proxy.scrollTo(index, anchor: .top)
                    focused = index
                }
                .accessibilityIdentifier("agreement.jump.\(index)")
            }
        } label: {
            Label(ShellDraftTexts.documentOutline, systemImage: "list.bullet")
        }
        .accessibilityIdentifier("agreement.outline")
    }

    @ViewBuilder
    private func block(_ value: BundledAgreement.Block) -> some View {
        if value.style == .heading {
            Text(verbatim: value.text)
                .couliFont(value.role == .topic ? .body : .title, weight: .couliBold)
                .foregroundColor(CouliColor.textPrimary)
                .padding(.top, value.role == .title ? 0 : CouliSpacing.s2)
                .accessibilityAddTraits(.isHeader)
        } else if value.role == .field, let split = value.text.firstIndex(of: "\n") {
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                Text(verbatim: String(value.text[..<split]))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                Text(verbatim: String(value.text[value.text.index(after: split)...]))
                    .couliFont(.body)
                    .foregroundColor(CouliColor.textPrimary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        } else {
            Text(verbatim: value.text)
                .couliFont(value.role == .metadata ? .footnote : .body)
                .foregroundColor(value.role == .metadata ? CouliColor.textSecondary : CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
