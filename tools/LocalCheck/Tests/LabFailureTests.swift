import Foundation
@testable import LocalCheck
import XCTest

@MainActor
final class LabFailureTests: XCTestCase {
    private let files = FileManager.default
    private let marker = "com.couli.localchecks.fixture"
    private let text = "public.utf8-plain-text"

    private func scratchDirectory() throws -> URL {
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func testCSVFailureDoesNotReplaceThePreviousJSONOrEraseUnrelatedContent() async throws {
        let directory = try scratchDirectory()
        defer { try? files.removeItem(at: directory) }
        let store = LabStore(directory: directory)
        let previous = await LabRunner.run(.callback)
        try store.replace(previous)
        let saved = try store.export()
        let csv = directory.appendingPathComponent("LocalCheck.csv")
        let json = directory.appendingPathComponent("LocalCheck.json")
        XCTAssertEqual(saved.csv.resolvingSymlinksInPath(), csv.resolvingSymlinksInPath())
        XCTAssertEqual(saved.json.resolvingSymlinksInPath(), json.resolvingSymlinksInPath())
        let original = try Data(contentsOf: json)
        XCTAssertFalse(original.isEmpty)
        XCTAssertFalse(try Data(contentsOf: csv).isEmpty)

        // 先改变待导出内容，若 JSON 已被提前覆盖，逐字节比较才能检出。
        let extra = await LabRunner.run(.jump)
        try store.replace(extra)
        XCTAssertGreaterThan(store.records.count, previous.count)
        try files.removeItem(at: csv)
        try files.createDirectory(at: csv, withIntermediateDirectories: false)
        let unrelated = csv.appendingPathComponent("unrelated.txt")
        let sentinel = Data("do-not-delete".utf8)
        try sentinel.write(to: unrelated)

        XCTAssertThrowsError(try store.export())
        XCTAssertEqual(try Data(contentsOf: json), original)
        XCTAssertEqual(try Data(contentsOf: unrelated), sentinel)
        XCTAssertEqual(store.records.count, previous.count + extra.count)
    }

    func testCorruptLastRunRemainsDiscoverableUntilExplicitlyCleared() async throws {
        let directory = try scratchDirectory()
        defer { try? files.removeItem(at: directory) }
        let unrelated = directory.appendingPathComponent("unrelated.json")
        let sentinel = Data("untouched".utf8)
        try sentinel.write(to: unrelated)
        let store = LabStore(directory: directory)
        XCTAssertFalse(store.hasLocalFiles)
        let valid = await LabRunner.run(.callback)
        try store.replace(valid)
        let path = directory.appendingPathComponent("last-run.json")
        XCTAssertTrue(files.fileExists(atPath: path.path))
        try Data("[{".utf8).write(to: path)

        let reopened = LabStore(directory: directory)
        XCTAssertTrue(reopened.records.isEmpty)
        XCTAssertTrue(reopened.hasLocalFiles, "记录无法解码时仍须允许用户清理")
        try reopened.clear()
        XCTAssertFalse(reopened.hasLocalFiles)
        XCTAssertFalse(files.fileExists(atPath: path.path))
        XCTAssertFalse(LabStore(directory: directory).hasLocalFiles)
        XCTAssertEqual(try Data(contentsOf: unrelated), sentinel)
    }

    func testCancelWhileLoadingReturnsNilBeforeLateValidBytesAndNeverPersists() async throws {
        let directory = try scratchDirectory()
        defer { try? files.removeItem(at: directory) }
        let store = LabStore(directory: directory)
        let complete = await LabRunner.run(.share)
        XCTAssertEqual(complete.count, 16)
        let source = try XCTUnwrap(LabShare.providers(for: "share.taobao.text").first)
        let tag = try await bytes(source, marker)
        let content = try await bytes(source, text)
        await checkUncancelledDelivery(tag: tag, content: content)
        let gate = PendingBody()
        let provider = delayed(tag: tag, content: content, gate: gate)
        var deliveries: [LabRecord?] = []
        let worker = Task { @MainActor in
            let received = await LabShare.receive([provider])
            deliveries.append(received)
            if let received {
                try store.replace(complete.map { $0.id == received.id ? received : $0 })
            }
        }
        defer {
            worker.cancel()
            gate.release()
        }
        guard await until({ gate.started }) else {
            XCTFail("未进入正文加载阶段")
            return
        }
        XCTAssertTrue(deliveries.isEmpty, "正文仍未送达，不应有接收结果")
        worker.cancel()
        // 提供方的超时为 3 秒。先验证取消已单独结束等待，再交付迟到的正确正文。
        let endedBeforeData = await until { !deliveries.isEmpty }
        XCTAssertTrue(endedBeforeData, "取消必须及时结束，不能靠正文送达或超时收尾")
        gate.release()
        try await worker.value
        await Task.yield()
        XCTAssertEqual(deliveries, [nil])
        XCTAssertFalse(store.hasLocalFiles)
        XCTAssertTrue(LabStore(directory: directory).records.isEmpty)
    }

    private func checkUncancelledDelivery(tag: Data, content: Data) async {
        let gate = PendingBody()
        let provider = delayed(tag: tag, content: content, gate: gate)
        let worker = Task { @MainActor in await LabShare.receive([provider]) }
        guard await until({ gate.started }) else {
            worker.cancel()
            gate.release()
            XCTFail("对照组未进入正文加载阶段")
            return
        }
        gate.release()
        let record = await worker.value
        XCTAssertEqual(record?.id, "share.taobao.text", "相同的标记和正文在未取消时必须能接收")
        XCTAssertEqual(record?.passed, true)
    }

    private func until(_ condition: () -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(1))
        while !condition(), ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func delayed(tag: Data, content: Data, gate: PendingBody) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: marker, visibility: .all) { @Sendable reply in
            reply(tag, nil)
            return nil
        }
        provider.registerDataRepresentation(forTypeIdentifier: text, visibility: .all) { @Sendable reply in
            let progress = Progress(totalUnitCount: 1)
            gate.hold {
                reply(content, nil)
                progress.completedUnitCount = 1
            }
            return progress
        }
        return provider
    }

    private func bytes(_ provider: NSItemProvider, _ type: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type) { @Sendable data, error in
                if let data {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                }
            }
        }
    }
}

// NSItemProvider 可以在任意队列索取正文。只在锁内交换回调，在锁外执行一次。
private final class PendingBody: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (() -> Void)?
    var started: Bool {
        lock.withLock { callback != nil }
    }

    func hold(_ completion: @escaping () -> Void) {
        lock.withLock { callback = completion }
    }

    func release() {
        let completion = lock.withLock {
            defer { callback = nil }
            return callback
        }
        completion?()
    }
}
