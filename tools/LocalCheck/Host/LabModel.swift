import Foundation
import SwiftUI

@MainActor
final class LabModel: ObservableObject {
    @Published private(set) var records: [LabRecord]
    @Published private(set) var running: LabPage?
    @Published private(set) var completed = false
    @Published private(set) var exported = false
    @Published private(set) var failure: String?
    private var worker: Task<Void, Never>?
    private var batchID: UUID?
    private let store: LabStore

    init() {
        store = LabStore(directory: LocalFiles.directory)
        records = store.records
    }

    var hasLocalFiles: Bool {
        store.hasLocalFiles
    }

    func rows(_ page: LabPage) -> [LabRecord] {
        records.filter { $0.page == page }
    }

    func count(_ page: LabPage? = nil) -> String {
        let items = page.map(rows) ?? records
        if items.isEmpty {
            return LabText.string("home.none")
        }
        return LabText.format("home.count", items.filter(\.passed).count, items.count)
    }

    /// 一次操作整体提交。取消、切后台或旧任务迟到都不能覆盖上次完整记录。
    func run(_ page: LabPage?) {
        guard running == nil else { return }
        failure = nil
        completed = false
        exported = false
        let id = UUID()
        batchID = id
        running = page ?? .share
        let pages = page.map { [$0] } ?? LabPage.allCases
        worker = Task { [weak self] in
            var output: [LabRecord] = []
            do {
                for target in pages {
                    try Task.checkCancellation()
                    guard self?.batchID == id else { return }
                    self?.running = target
                    let results = await LabRunner.run(target)
                    try Task.checkCancellation()
                    guard results.count == target.sampleIDs.count else { throw CocoaError(.fileReadCorruptFile) }
                    output.append(contentsOf: results)
                }
                guard let self, batchID == id else { return }
                try store.replace(output)
                records = store.records
                completed = true
                end()
            } catch {
                guard let self, batchID == id else { return }
                if !Task.isCancelled {
                    failure = "check.error"
                }
                end()
            }
        }
    }

    func cancel() {
        worker?.cancel()
        PasteBoardSession.shared.stop()
        end()
    }

    private func end() {
        batchID = nil
        worker = nil
        running = nil
    }

    func export() {
        guard running == nil, !records.isEmpty else { return }
        failure = nil
        exported = false
        do {
            _ = try store.export()
            exported = true
        } catch {
            failure = "check.export.fail"
        }
    }

    func clear() {
        cancel()
        failure = nil
        exported = false
        do {
            try store.clear()
            records = []
            completed = false
        } catch {
            failure = "check.reset.fail"
        }
    }
}
