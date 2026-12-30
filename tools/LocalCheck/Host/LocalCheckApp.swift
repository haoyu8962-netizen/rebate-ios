import SwiftUI

@main
struct LocalCheckApp: App {
    @StateObject private var model = LabModel()
    @State private var path: [LabPage] = []
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $path) {
                HomeList(model: model)
                    .navigationDestination(for: LabPage.self) { page in
                        SampleList(page: page, model: model)
                    }
            }
            .onOpenURL { url in
                guard let page = LabRunner.destination(url) else { return }
                model.cancel()
                path = [page]
            }
            .onChange(of: phase) { next in
                if next == .background {
                    model.cancel()
                }
            }
        }
    }
}

private struct HomeList: View {
    @ObservedObject var model: LabModel

    var body: some View {
        List {
            Section {
                RunControl(model: model, page: nil)
            } header: {
                Text("home.intro")
            } footer: {
                Text("home.note")
            }
            Section("home.actions") {
                page(.share)
                page(.paste)
            }
            Section("home.routes") {
                page(.jump)
                page(.callback)
            }
            Section {
                NavigationLink {
                    ResultsList(model: model)
                } label: {
                    Label("home.summary", systemImage: "list.bullet.rectangle")
                }
                .accessibilityIdentifier("home.summary")
            } footer: {
                Text("home.caution")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("app.title")
    }

    private func page(_ page: LabPage) -> some View {
        LabRouteRow(page: page, countText: model.rows(page).isEmpty ? nil : model.count(page))
    }
}

struct RunControl: View {
    @ObservedObject var model: LabModel
    let page: LabPage?

    private var runTitle: String {
        guard let page else { return LabText.string("home.run") }
        return LabText.string(model.rows(page).isEmpty ? "check.started" : "check.run")
    }

    var body: some View {
        if let running = model.running {
            HStack {
                ProgressView()
                Text(LabText.format("check.progress", running.title))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("check.cancel", action: model.cancel)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("home.cancel")
            }
        } else {
            Button {
                model.run(page)
            } label: {
                Label(runTitle, systemImage: "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier(page == nil ? "home.run" : "page.run")
            if model.completed, page == nil || page.map({ !model.rows($0).isEmpty }) == true {
                let hasDiff = (page.map(model.rows) ?? model.records).contains { !$0.passed }
                Label(model.count(page), systemImage: hasDiff ? "exclamationmark.circle" : "checkmark.circle")
                    .foregroundStyle(hasDiff ? Color.red : Color.primary)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("home.complete")
            }
            if let failure = model.failure {
                Text(LabText.string(failure)).foregroundStyle(.red)
            }
        }
    }
}
