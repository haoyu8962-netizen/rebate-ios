import CouliNetwork
import DesignSystem
import MeCore
import SwiftUI
import UIKit

/// 个人信息副本，复用隐私中心的分组列表和系统文件选择器。
public struct DataCopyScreen: View {
    @ObservedObject private var controller: DataCopyController
    @ObservedObject private var gate: RetryAfterGate
    @Environment(\.scenePhase) private var scene
    private let texts: MeTexts

    public init(controller: DataCopyController) {
        self.controller = controller
        gate = controller.gate
        texts = controller.deps.texts
    }

    public var body: some View {
        bodyContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CouliColor.backgroundCanvas.ignoresSafeArea())
            .meNavigation(texts.text("data_copy.title"))
            .privacySensitive()
            .task {
                if controller.phase == .idle {
                    controller.load()
                }
            }
            .onChange(of: scene) { value in
                if value == .background {
                    controller.pause()
                } else if value == .active {
                    controller.prune()
                    if controller.phase == .idle {
                        controller.load()
                    }
                }
            }
            .task(id: controller.rows) { await pruneExpired() }
            .sheet(item: exportBinding) { file in
                CopyPicker(file: file) { controller.dismiss(file.id) }
                    .ignoresSafeArea()
            }
    }

    private var exportBinding: Binding<CopyExportFile?> {
        let ticket = controller.document?.id
        return Binding(get: { controller.document }, set: { file in
            if file == nil, let ticket {
                controller.dismiss(ticket)
            }
        })
    }

    private func pruneExpired() async {
        guard let expiry = controller.rows.map(\.expiresAt).min() else { return }
        let wait = expiry - controller.deps.env.displayNowMillis()
        if wait > 0 {
            do { try await Task.sleep(for: .milliseconds(wait)) } catch { return }
        }
        if !Task.isCancelled {
            controller.prune()
        }
    }

    @ViewBuilder
    private var bodyContent: some View {
        switch controller.phase {
        case .idle, .loading:
            ProgressView().accessibilityLabel(Text(verbatim: texts.text("me.loading")))
        case .failed:
            ErrorState(
                title: texts.text("me.load_failed"),
                message: texts.text(controller.message ?? "data_copy.failed"),
                retryTitle: texts.text("me.retry"),
                retry: controller.load
            )
            .disabled(gate.blocked)
            .accessibilityIdentifier("copy.error")
        case .loaded:
            if controller.rows.isEmpty {
                EmptyState(title: texts.text("data_copy.empty"), message: controller.message.map(texts.text),
                           actionTitle: texts.text("me.retry"), action: controller.load)
                    .disabled(gate.blocked)
                    .accessibilityIdentifier("copy.empty")
            } else {
                list
            }
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                Text(verbatim: texts.text("data_copy.detail"))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let key = controller.message {
                    Text(verbatim: texts.text(key))
                        .couliFont(.footnote)
                        .foregroundColor(CouliColor.textPrimary)
                        .accessibilityIdentifier("copy.notice")
                }
                ForEach(controller.rows) { row in
                    card(row)
                }
            }
            .padding(.horizontal, CouliSpacing.s4)
            .padding(.top, CouliSpacing.s2)
            .padding(.bottom, CouliSpacing.s4)
            .meContentWidth()
        }
        .accessibilityIdentifier("copy.list")
    }

    private func card(_ item: PersonalCopy) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            Text(verbatim: texts.format(
                "data_copy.generated",
                ["time": CouliFormat.timeMinute(epochMillis: item.generatedAt)]
            ))
            .couliFont(.body, weight: .couliSemibold)
            .foregroundColor(CouliColor.textPrimary)
            Text(verbatim: texts.format(
                "data_copy.expires",
                ["time": CouliFormat.timeMinute(epochMillis: item.expiresAt)]
            ))
            .couliFont(.footnote)
            .foregroundColor(CouliColor.textSecondary)
            CouliButton(texts.text("data_copy.download"), isLoading: controller.busy == item.id,
                        isEnabled: !gate.blocked && controller.busy == nil && controller.document == nil,
                        fillsWidth: true) {
                controller.download(item)
            }
            .accessibilityIdentifier("copy.download")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(CouliSpacing.s4)
        .couliCard()
    }
}

private struct CopyPicker: UIViewControllerRepresentable {
    let file: CopyExportFile
    let finish: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(finish)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [file.local], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_: UIDocumentPickerViewController, context _: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finish: @MainActor () -> Void
        init(_ finish: @escaping @MainActor () -> Void) {
            self.finish = finish
        }

        func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
            finish()
        }

        func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt _: [URL]) {
            finish()
        }
    }
}
