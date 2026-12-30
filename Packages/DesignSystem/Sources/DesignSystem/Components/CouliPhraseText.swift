import SwiftUI

/// 短标题先试整行，空间不足再按给定的词组换行。文案变动后不再匹配时使用系统换行。
public struct CouliPhraseText: View {
    private let text: String
    private let trailing: String?

    public init(_ text: String, breakingBefore trailing: String?) {
        self.text = text
        self.trailing = trailing
    }

    public var body: some View {
        if let trailing, !trailing.isEmpty, text.count > trailing.count, text.hasSuffix(trailing) {
            ViewThatFits(in: .horizontal) {
                Text(verbatim: text).fixedSize()
                Text(verbatim: String(text.dropLast(trailing.count)) + "\n" + trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: text))
        } else {
            Text(verbatim: text)
        }
    }
}
