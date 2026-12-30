import SwiftUI
import UIKit

/// 分享入口只回显逐个字节与本工具内置样例一致的附件。拒绝时不展示、不记录外部输入。
final class EchoViewController: UIViewController {
    private var worker: Task<Void, Never>?
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        spinner.startAnimating()
        let items = extensionContext?.inputItems ?? []
        guard items.count == 1, let item = items.first as? NSExtensionItem, let providers = item.attachments else {
            presentResult(nil)
            return
        }
        worker = Task { [weak self] in
            let result = await LabShare.receive(providers)
            guard let self, !Task.isCancelled, !finished else { return }
            presentResult(result)
        }
    }

    private func presentResult(_ record: LabRecord?) {
        view.subviews.forEach { $0.removeFromSuperview() }
        let host = UIHostingController(rootView: EchoList(record: record) { [weak self] in self?.close() })
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
    }

    private func close() {
        guard !finished else { return }
        finished = true
        worker?.cancel()
        worker = nil
        extensionContext?.completeRequest(returningItems: [])
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        worker?.cancel()
    }
}

private struct EchoList: View {
    let record: LabRecord?
    let close: () -> Void
    @State private var message: String?
    private var receipt: URL {
        LocalFiles.directory.appendingPathComponent("LocalEcho.json")
    }

    var body: some View {
        NavigationStack {
            List {
                if let record, let fixture = ShareFixture(record.id) {
                    Section {
                        Label("share.banner", systemImage: "checkmark.circle")
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("echo." + record.id)
                        LabeledContent("check.platform", value: LabText.string("platform." + fixture.source))
                        LabeledContent("check.kind", value: LabText.string("share." + fixture.kind))
                    }
                    Section("check.sample") {
                        if let text = record.details["text"] {
                            Text(verbatim: text)
                        }
                        if let url = record.details["url"] {
                            Text(verbatim: url)
                        }
                        if let width = record.details["width"], let height = record.details["height"],
                           let image = fixture.poster {
                            Image(uiImage: image).resizable().scaledToFit().accessibilityHidden(true)
                            LabeledContent("share.pixels", value: width + " × " + height)
                        }
                        if let types = record.details["uti"] {
                            Text(verbatim: types).font(.caption.monospaced())
                        }
                    }
                    Section {
                        Text("share.receipt").font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Text("share.invalid").accessibilityIdentifier("echo.invalid")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let record {
                    actions(record)
                }
            }
            .navigationTitle("share.received")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("check.close", action: close).accessibilityIdentifier("echo.close")
                }
            }
        }
    }

    private func actions(_ record: LabRecord) -> some View {
        VStack(spacing: 8) {
            if let message {
                Text(LabText.string(message))
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("echo.status")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { buttons(record) }.fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 4) { buttons(record) }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    @ViewBuilder private func buttons(_ record: LabRecord) -> some View {
        Button("share.save") { save(record) }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("echo.save")
        Button("share.clear", role: .destructive, action: clear)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("echo.clear")
    }

    private func save(_ record: LabRecord) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            try LocalFiles.write(encoder.encode(record), to: receipt)
            message = "share.saved"
        } catch {
            message = "share.unsaved"
        }
    }

    private func clear() {
        do {
            if FileManager.default.fileExists(atPath: receipt.path) {
                try LocalFiles.remove(receipt)
            }
            message = "share.cleared"
        } catch {
            message = "check.reset.fail"
        }
    }
}
