import DesignSystem
import SwiftUI

struct AgentDisclaimer: View {
    let lines: [String]
    let texts: (String) -> String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            Text(verbatim: texts("card.disclaimer_title"))
                .couliFont(.title, weight: .couliSemibold)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(verbatim: texts("agent.disclaimer.commission")).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .couliFont(.body)
            }
            CouliButton(texts("card.disclaimer_close"), fillsWidth: true) { dismiss() }
        }
        .padding(CouliSpacing.s4)
        .background(CouliColor.backgroundSurface)
        .accessibilityAction(.escape) { dismiss() }
    }
}
