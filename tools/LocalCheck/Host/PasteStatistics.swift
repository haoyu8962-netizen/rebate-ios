import SwiftUI

/// 每个分组按完整的系统返回计算。应用内分类结果单独展示，超时不算作未命中。
struct PasteStatistics {
    let total: Int
    private let observations: [LabRecord]

    var observed: Int {
        observations.count
    }

    var unavailable: Int {
        total - observed
    }

    init(records: [LabRecord], group: String) {
        let samples = records.filter { $0.page == .paste && $0.group == group }
        total = samples.count
        observations = samples.filter { row in
            PasteSample.patterns.allSatisfy { key in
                let value = row.details[key]
                return value == "true" || value == "false"
            }
        }
    }

    func hits(_ key: String) -> Int {
        observations.filter { $0.details[key] == "true" }.count
    }

    func rate(_ key: String) -> Double? {
        guard observed > 0, PasteSample.patterns.contains(key) else { return nil }
        return Double(hits(key)) / Double(observed)
    }
}

struct PasteSummary: View {
    let group: String
    let stats: PasteStatistics

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LabText.format("paste.observed", stats.total, stats.observed, stats.unavailable))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(PasteSample.patterns, id: \.self) { key in
                LabeledContent(LabText.string("paste.pattern." + key), value: value(key))
                    .monospacedDigit()
            }
        }
        .font(.subheadline)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("paste.summary." + group)
    }

    private func value(_ key: String) -> String {
        guard let rate = stats.rate(key) else { return LabText.string("paste.unavailable") }
        let percent = rate.formatted(.percent.precision(.fractionLength(0...1)))
        return LabText.format("paste.rate", stats.hits(key), stats.observed, percent)
    }
}
