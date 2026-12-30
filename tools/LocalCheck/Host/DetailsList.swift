import SwiftUI
import UIKit

struct DetailsList: View {
    let record: LabRecord
    @State private var sharing = false

    private var data: [String: String] {
        record.details
    }

    private var jumpEvents: [[String: Any]] {
        guard let json = data["events"],
              let decoded = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else { return [] }
        return decoded as? [[String: Any]] ?? []
    }

    var body: some View {
        List {
            Section {
                LabResultBadge(passed: record.passed)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("details." + record.id)
                Text(record.id)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
            } footer: {
                Text("check.detail.note")
            }
            switch record.page {
            case .share: share
            case .paste: paste
            case .jump: jump
            case .callback: callback
            }
        }
        .navigationTitle(record.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $sharing) {
            SampleSheet(id: record.id)
                .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder
    private var share: some View {
        if record.passed {
            Section("check.sample") {
                if let text = data["text"] {
                    Text(verbatim: text)
                }
                if let url = data["url"] {
                    Text(verbatim: url)
                }
                if let width = data["width"], let height = data["height"],
                   let picture = ShareFixture(record.id)?.poster {
                    Image(uiImage: picture).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
                    LabeledContent("share.pixels", value: width + " × " + height)
                }
                if let types = data["uti"] {
                    DetailField(title: "share.formats", value: types)
                }
            }
            Section {
                Button { sharing = true } label: {
                    Label("share.local", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("share.sheet")
            } footer: {
                Text("share.guide")
            }
        } else {
            Text("share.invalid")
        }
    }

    @ViewBuilder
    private var paste: some View {
        Section("check.sample") {
            if let text = data["text"] {
                Text(verbatim: text)
            }
            if let kind = data["classification"] {
                LabeledContent("paste.kind", value: LabText.string("paste.type." + kind))
            }
        }
        Section {
            ForEach(PasteSample.patterns, id: \.self) { key in
                DetailField(title: "paste.pattern." + key,
                            value: LabText.string("paste.hit." + (data[key] ?? "missing")))
            }
        } header: {
            Text("paste.probes")
        } footer: {
            Text("paste.system")
        }
    }

    @ViewBuilder
    private var jump: some View {
        Section("check.actual") {
            if let result = data["final"] {
                Text(LabText.string("jump.end." + result))
            }
        }
        Section {
            if jumpEvents.isEmpty {
                Text("jump.noEvents")
            }
            ForEach(Array(jumpEvents.enumerated()), id: \.offset) { index, event in
                if let step = event["step"] as? String, let state = event["result"] as? String {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LabText.format("jump.step", index + 1, step))
                        Text(LabText.string("jump.event." + state)).foregroundStyle(.secondary)
                        if let reason = event["failure_reason"] as? String {
                            Text(LabText.string("jump.reason." + reason)).font(.footnote)
                        }
                    }
                }
            }
        } header: {
            Text("jump.events")
        } footer: {
            Text("jump.simulation")
        }
        if let raw = data["events"], !jumpEvents.isEmpty {
            DisclosureGroup("check.raw") {
                Text(verbatim: raw).font(.caption.monospaced())
            }
        }
    }

    private var callback: some View {
        Section {
            if let result = data["result"] {
                Text(LabText.string("callback.result." + result))
            }
        } header: {
            Text("check.actual")
        } footer: {
            Text("callback.detail")
        }
    }
}

private struct DetailField: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(LabText.string(title))
            Text(verbatim: value).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

/// 只有在用户点开已校验的分享样例后才展示系统面板。无自动选择、剪贴板或收件人。
private struct SampleSheet: UIViewControllerRepresentable {
    let id: String

    func makeUIViewController(context _: Context) -> UIActivityViewController {
        let config = UIActivityItemsConfiguration(itemProviders: LabShare.providers(for: id))
        let activity = UIActivityViewController(activityItemsConfiguration: config)
        activity.excludedActivityTypes = [
            .copyToPasteboard, .airDrop, .mail, .message, .saveToCameraRoll, .print, .addToReadingList,
            .assignToContact, .postToFacebook, .postToTwitter, .postToWeibo, .postToTencentWeibo,
        ]
        return activity
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) {}
}
