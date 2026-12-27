import ClientCore
@testable import Couli
import Foundation
import Photos
import Trade
import XCTest

@MainActor
final class SharePhotoWriterTests: XCTestCase {
    private let first = Data([1])
    private let second = Data([2])
    private var current = true
    private var writes: [Data] = []
    private var asks = 0
    private var now = ContinuousClock.now
    private var advance = 0

    func testPermissionBeforeAnyDownloadsOrWrites() async throws {
        let denied = writer(answer: PermissionResultRaw.denied, fetch: { _, _ in
            XCTFail("未授权不下载")
            return Data()
        })
        let remote = try XCTUnwrap(URL(string: "https://media.couli.invalid/i.png"))
        let report = await denied.save([.remote(remote), .displayed(first)]) { true }
        XCTAssertEqual(report.items, [.failed(.permissionDenied), .failed(.permissionDenied)])
        XCTAssertEqual(asks, 1)
        XCTAssertTrue(writes.isEmpty)
    }

    func testCancelledAndInvalidStart() async {
        let cancelled = writer(answer: PermissionResultRaw.cancelled)
        let firstReport = await cancelled.save([.displayed(first)]) { true }
        let secondReport = await cancelled.save([.displayed(first)]) { false }
        XCTAssertEqual(firstReport.cancelled, 1)
        XCTAssertEqual(secondReport.cancelled, 1)
        XCTAssertEqual(asks, 1)
        XCTAssertTrue(writes.isEmpty)
    }

    func testOutcomesAreOrderedAndFailureDoesNotStopNextImage() async throws {
        let remote = try XCTUnwrap(URL(string: "https://media.couli.invalid/i.png"))
        let batch = writer(fetch: { _, seconds in
            XCTAssertEqual(seconds, 15)
            throw ShareImageIssue.unsupportedType
        })
        let images: [SharePhotoWriter.Input] = [
            .displayed(first),
            .remote(remote),
            .displayed(Data()),
            .displayed(second),
        ]
        let result = await batch.save(images) { true }
        XCTAssertEqual(result.items, [.saved, .failed(.unsupportedType), .failed(.decodeFailed), .saved])
        XCTAssertEqual(writes, [first, second])
        XCTAssertEqual(asks, 1)
    }

    func testInvalidationBetweenWritesAndDuringDownload() async throws {
        let batch = SharePhotoWriter(ask: { _ in self.granted() }, fetch: { _, _ in Data() }, write: { data in
            self.current = false
            self.writes.append(data)
            return .saved
        })
        let result = await batch.save([.displayed(first), .displayed(second)]) { self.current }
        XCTAssertEqual(result.items, [.saved, .cancelled])
        current = true
        let other = writer(fetch: { _, _ in
            self.current = false
            return Data([3])
        })
        let remote = try XCTUnwrap(URL(string: "https://media.couli.invalid/i.png"))
        let lost = await other.save([.remote(remote), .displayed(second)]) { self.current }
        XCTAssertEqual(lost.items, [.cancelled, .cancelled])
        XCTAssertEqual(writes, [first])
    }

    func testPerImageAndBatchTimeoutPreventLateCommit() async throws {
        let remote = try XCTUnwrap(URL(string: "https://media.couli.invalid/i.png"))
        let batch = writer(fetch: { _, _ in
            self.now += .seconds(16)
            return Data([1])
        })
        let late = await batch.save([.remote(remote), .displayed(second)]) { true }
        XCTAssertEqual(late.items, [.failed(.timeout), .saved])
        advance = 30
        let expired = await batch.save(Array(repeating: .displayed(first), count: 4)) { true }
        XCTAssertEqual(expired.items, [.saved, .saved, .failed(.timeout), .failed(.timeout)])
        XCTAssertEqual(writes, [second, first, first])
    }

    func testConcurrentRequestDoesNotSkipExplanationAndCancelledExplanationDoesNotPromptSystem() async {
        let permissions = AppPermissions(status: { _ in PermissionStatusRaw.notAsked }, systemRequest: { _ in
            XCTFail("用户没有点继续")
            return PermissionStatusRaw.granted
        })
        let task = Task { await permissions.request("photos") }
        for _ in 0..<100 where permissions.rationale == nil {
            await Task.yield()
        }
        let shown = permissions.rationale?.id
        XCTAssertNotNil(shown)
        let duplicate = await permissions.request("push")
        XCTAssertEqual(duplicate.resultRaw, PermissionResultRaw.cancelled)
        XCTAssertEqual(permissions.rationale?.id, shown)
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result.resultRaw, PermissionResultRaw.cancelled)
        XCTAssertNil(permissions.rationale)
    }

    func testOnlyContinueAllowsSingleSystemRequest() async throws {
        let permissions = AppPermissions(status: { _ in PermissionStatusRaw.notAsked }, systemRequest: { name in
            XCTAssertEqual(name, "photos")
            self.asks += 1
            return PermissionStatusRaw.granted
        })
        let task = Task { await permissions.request("photos") }
        for _ in 0..<100 where permissions.rationale == nil {
            await Task.yield()
        }
        XCTAssertEqual(permissions.rationale?.purposeKey, "perm.photos.purpose")
        XCTAssertEqual(asks, 0)
        let id = try XCTUnwrap(permissions.rationale?.id)
        permissions.continueFromRationale(id)
        permissions.continueFromRationale(id)
        let result = await task.value
        XCTAssertTrue(result.granted)
        XCTAssertEqual(asks, 1)
    }

    #if targetEnvironment(simulator)
    /// 只在单独创建的测试模拟器授权后启用。只写入仓库内一张测试图，不读相册。
    func testSimulatorPhotoKitAddsOneAsset() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["COULI_TEST_PHOTO_ADD"] == "1")
        let permission = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        let data = DebugFakeShareFixtures.redCircle
        XCTAssertEqual(permission, .authorized)
        guard permission == .authorized else { return }
        try ShareImageDownload.validate(data, mime: "image/png")
        let result = await SharePhotoWriter(permissions: AppPermissions()).save([.displayed(data)]) { true }
        XCTAssertEqual(result.items, [.saved])
    }
    #endif

    private func granted() -> PermissionResult {
        PermissionResult(permission: "photos", resultRaw: PermissionResultRaw.granted)
    }

    private func writer(
        answer: String = PermissionResultRaw.granted,
        fetch: @escaping SharePhotoWriter.Fetch = { _, _ in Data() }
    ) -> SharePhotoWriter {
        SharePhotoWriter(ask: { _ in
            self.asks += 1
            return PermissionResult(permission: "photos", resultRaw: answer)
        }, fetch: fetch, write: { data in
            self.writes.append(data)
            self.now += .seconds(self.advance)
            return .saved
        }, now: { self.now })
    }
}
