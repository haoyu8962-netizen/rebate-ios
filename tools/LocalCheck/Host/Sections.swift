import SwiftUI

struct LabRouteRow: View {
    let page: LabPage
    let countText: String?

    var body: some View {
        NavigationLink(value: page) {
            Label {
                VStack(alignment: .leading) {
                    Text(page.title).font(.headline)
                    Text(LabText.string(page.rawValue + ".subtitle"))
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let countText {
                        Text(countText).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            } icon: {
                Image(systemName: page.icon)
                    .foregroundStyle(.tint)
            }
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier("home." + page.rawValue)
    }
}

struct LabResultBadge: View {
    let passed: Bool

    var body: some View {
        Label(
            LabText.string(passed ? "check.pass" : "check.fail"),
            systemImage: passed ? "checkmark.circle" : "exclamationmark.triangle"
        )
        .font(.subheadline.weight(.medium))
        .foregroundStyle(passed ? Color.primary : Color.red)
        .fixedSize(horizontal: false, vertical: true)
    }
}
