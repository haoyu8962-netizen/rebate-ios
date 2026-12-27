import SwiftUI

public extension View {
    /// 系统行内标题。保留原生返回和导航语义，文字与所在页面共享色板，不改系统栏材质。
    func couliInlineTitle(_ title: String, identifier: String? = nil) -> some View {
        modifier(InlineNavigationTitle(title: title, identifier: identifier))
    }
}

private struct InlineNavigationTitle: ViewModifier {
    let title: String
    let identifier: String?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(scheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(verbatim: title)
                        .couliFont(.body, weight: .couliSemibold)
                        .foregroundColor(CouliColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                        .modifier(SheetOptionalIdentifier(id: identifier))
                }
            }
    }
}
