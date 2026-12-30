import SwiftUI

struct SampleList: View {
    let page: LabPage
    @ObservedObject var model: LabModel

    var body: some View {
        let items = model.rows(page)
        List {
            Section {
                RunControl(model: model, page: page)
            } footer: {
                Text(LabText.string(noteKey))
            }
            ForEach(groups(items), id: \.self) { group in
                Section {
                    if page == .paste {
                        PasteSummary(group: group, stats: PasteStatistics(records: items, group: group))
                    }
                    ForEach(items.filter { $0.group == group }) { record in
                        NavigationLink {
                            DetailsList(record: record)
                        } label: {
                            HStack {
                                Text(record.title)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Image(systemName: record.passed ? "checkmark.circle" : "exclamationmark.triangle")
                                    .foregroundStyle(record.passed ? Color.secondary : Color.red)
                            }
                        }
                        .accessibilityLabel(
                            record.title + "，" + LabText.string(record.passed ? "check.pass" : "check.fail")
                        )
                        .accessibilityIdentifier("result." + record.id)
                    }
                } header: {
                    Text(LabText.string((page == .paste ? "paste." : "platform.") + group))
                        .textCase(nil)
                }
            }
            if items.isEmpty, model.running == nil {
                Section {
                    Label(LabText.format("check.ready", page.sampleIDs.count), systemImage: page.icon)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var noteKey: String {
        if page == .paste, PasteBoardSession.reuseOnSimulator {
            return "paste.note.simulator"
        }
        return page.rawValue + ".note"
    }

    private func groups(_ items: [LabRecord]) -> [String] {
        items.reduce(into: []) { result, item in
            if !result.contains(item.group) {
                result.append(item.group)
            }
        }
    }
}

extension LabRecord {
    var title: String {
        switch page {
        case .share: LabText.string("share." + (details["kind"] ?? "invalid"))
        case .paste: LabText.format("paste.sample", String(id.suffix(1)))
        case .jump, .callback: LabText.string(id)
        }
    }
}

struct ResultsList: View {
    @ObservedObject var model: LabModel
    @State private var confirming = false

    var body: some View {
        List {
            if model.records.isEmpty {
                Section {
                    Label("home.none", systemImage: "tray")
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("results.empty")
                }
            } else {
                Section {
                    ForEach(LabPage.allCases) { page in
                        if !model.rows(page).isEmpty {
                            NavigationLink {
                                SampleList(page: page, model: model)
                            } label: {
                                LabeledContent(page.title, value: model.count(page))
                            }
                        }
                    }
                } header: {
                    Text(model.count())
                } footer: {
                    Text("check.disclaimer")
                }
            }
            if !model.records.isEmpty || model.hasLocalFiles {
                Section {
                    if model.records.isEmpty {
                        Text("check.local.unreadable").foregroundStyle(.secondary)
                    } else {
                        Button(action: model.export) {
                            Label("check.export", systemImage: "square.and.arrow.down")
                        }
                        .accessibilityIdentifier("results.export")
                        if model.exported {
                            Text("check.saved").accessibilityIdentifier("results.saved")
                            Text("check.location").font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    Button("check.reset", role: .destructive) { confirming = true }
                        .accessibilityIdentifier("results.clear")
                } footer: {
                    Text("check.scope")
                }
                .disabled(model.running != nil)
                if let failure = model.failure {
                    Text(LabText.string(failure)).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("home.summary")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $confirming) {
            NavigationStack {
                List {
                    Section {
                        Text("check.reset.confirm").font(.headline)
                        Text("check.reset.description").foregroundStyle(.secondary)
                    }
                    Section {
                        Button("check.reset", role: .destructive) {
                            confirming = false
                            model.clear()
                        }
                        .accessibilityIdentifier("confirm.clear")
                        Button("check.cancel", role: .cancel) { confirming = false }
                            .accessibilityIdentifier("cancel.clear")
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }
}
