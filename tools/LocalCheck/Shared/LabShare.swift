import UIKit

@MainActor
enum LabShare {
    static func providers(for id: String) -> [NSItemProvider] {
        guard let fixture = ShareFixture(id) else { return [] }
        let parts = fixture.parts()
        guard parts.count == fixture.types.count else { return [] }
        return parts.enumerated().map { index, part in
            let provider = NSItemProvider()
            register(provider, type: part.type, bytes: part.bytes)
            register(provider, type: ShareFixture.marker, bytes: fixture.mark(index))
            return provider
        }
    }

    private nonisolated static func register(_ provider: NSItemProvider, type: String, bytes: Data) {
        provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { complete in
            complete(bytes, nil)
            return nil
        }
    }

    static func receive(_ providers: [NSItemProvider]) async -> LabRecord? {
        guard !Task.isCancelled, [1, 3].contains(providers.count),
              providers.allSatisfy({ $0.registeredTypeIdentifiers.contains(ShareFixture.marker) }),
              let first = providers.first,
              let tag = await PartReader().read(first, type: ShareFixture.marker),
              let id = ShareFixture.ids.first(where: { tag == Data("\($0)|0".utf8) }),
              let fixture = ShareFixture(id), providers.count == fixture.types.count else { return nil }
        for (index, provider) in providers.enumerated() {
            let types = Set(provider.registeredTypeIdentifiers)
            guard types == [ShareFixture.marker, fixture.types[index]] else { return nil }
            if index > 0, await PartReader().read(provider, type: ShareFixture.marker) != fixture.mark(index) {
                return nil
            }
        }
        let parts = fixture.parts()
        guard parts.count == providers.count else { return nil }
        for (provider, part) in zip(providers, parts) {
            guard let bytes = await PartReader().read(provider, type: part.type),
                  part.accepts(bytes) else { return nil }
        }
        return Task.isCancelled ? nil : fixture.record()
    }

    static func run() async -> [LabRecord] {
        var output: [LabRecord] = []
        for id in ShareFixture.ids {
            guard !Task.isCancelled, let fixture = ShareFixture(id) else { return [] }
            let received = await receive(providers(for: id))
            guard !Task.isCancelled else { return [] }
            output.append(received ?? fixture.failed)
        }
        return output
    }
}

/// 取消或提供方不响应时在主线程结束一次。迟到的附件不再触发更新。
@MainActor
private final class PartReader {
    private var waiting: CheckedContinuation<Data?, Never>?
    private var timeout: Task<Void, Never>?
    private var progress: Progress?

    func read(_ provider: NSItemProvider, type: String) async -> Data? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                waiting = continuation
                timeout = Task {
                    try? await Task.sleep(for: .seconds(3))
                    if !Task.isCancelled {
                        finish(nil)
                    }
                }
                progress = provider.loadDataRepresentation(forTypeIdentifier: type) { @Sendable data, error in
                    let valid = error == nil && (data?.count ?? 0) <= 64 * 1024 ? data : nil
                    Task { @MainActor in self.finish(valid) }
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(nil) }
        }
    }

    private func finish(_ bytes: Data?) {
        guard let waiting else { return }
        self.waiting = nil
        timeout?.cancel()
        timeout = nil
        if bytes == nil {
            progress?.cancel()
        }
        progress = nil
        waiting.resume(returning: bytes)
    }
}
