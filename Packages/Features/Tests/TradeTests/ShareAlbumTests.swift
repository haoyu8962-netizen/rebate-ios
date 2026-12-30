import Foundation
@testable import Trade
import XCTest

@MainActor
final class ShareAlbumTests: XCTestCase {
    private let first = Data([1])
    private let second = Data([2])
    private var calls: [[Data]] = []
    private var messages: [String] = []
    private var reports: [ShareImageReport] = []
    private var valid = true

    func testSummaryIncludesPositionsAndOnlyFailureReasons() throws {
        let report = ShareImageReport([.failed(.tooLarge), .saved, .cancelled, .failed(nil)])
        XCTAssertEqual(report.total, 4)
        XCTAssertEqual(report.failed, 2)
        XCTAssertEqual(report.succeeded, 1)
        XCTAssertEqual(report.cancelled, 1)
        XCTAssertNil(report.messageKey)
        let data = report.bridgeData
        XCTAssertTrue(JSONSerialization.isValidJSONObject(data))
        let items = try XCTUnwrap(data["items"] as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["index"] as? Int }, [0, 1, 2, 3])
        XCTAssertEqual(items.compactMap { $0["status"] as? String }, ["failed", "saved", "cancelled", "failed"])
        XCTAssertEqual(items.compactMap { $0["reason"] as? String }, ["too_large"])
    }

    func testNoFalseSuccess() {
        XCTAssertEqual(ShareImageReport([.failed(.permissionDenied)]).messageKey, "share.save_images.failed")
        XCTAssertNil(ShareImageReport([.cancelled]).messageKey)
        XCTAssertNil(ShareImageReport([]).messageKey)
        let partial = ShareImageReport([.saved, .failed(.downloadFailed)])
        XCTAssertEqual(partial.messageKey, "share.save_images.partial")
        XCTAssertEqual(partial.replacements["succeeded"], "1")
        XCTAssertEqual(partial.replacements["total"], "2")
        XCTAssertEqual(ShareImageReport([.saved]).messageKey, "share.saved")
    }

    func testSingleAndGridShareSuccessesOnlyRetryFailedAndRejectRepeatedTap() async {
        let album = makeAlbum()
        start(album, [second, first, first])
        XCTAssertTrue(album.saving)
        start(album, [first])
        await settle(album)
        XCTAssertEqual(calls, [[second, first]])
        XCTAssertEqual(messages, ["share.save_images.partial"])
        start(album, [second], single: true)
        start(album, [second, first])
        await settle(album)
        start(album, [first, second])
        XCTAssertEqual(calls, [[second, first], [first]])
        XCTAssertEqual(reports.map(\.total), [2, 1])
        XCTAssertEqual(messages, ["share.save_images.partial", "share.save_images.dedup_one",
                                  "share.saved", "share.save_images.dedup_all"])
        album.leave()
        let again = makeAlbum()
        start(again, [first])
        await settle(again)
        XCTAssertEqual(calls.count, 3)
    }

    func testMissingSelectionAndInvalidSessionNeverSave() async {
        let album = makeAlbum()
        start(album, [])
        valid = false
        start(album, [first])
        valid = true
        start(album, [first])
        valid = false
        await settle(album)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertTrue(reports.isEmpty)
        XCTAssertTrue(messages.isEmpty)
    }

    func testLeaveDuringWriteCannotPublishOrStartAnotherWrite() async {
        let album = makeAlbum()
        album.save = { [weak album] _, current in
            XCTAssertTrue(current())
            album?.leave()
            XCTAssertFalse(current())
            return ShareImageReport([.saved])
        }
        start(album, [first])
        await settle(album)
        start(album, [second])
        XCTAssertFalse(album.saving)
        XCTAssertTrue(messages.isEmpty)
        XCTAssertTrue(reports.isEmpty)
    }

    func testUnexpectedCountDoesNotMarkSuccess() async {
        let album = makeAlbum()
        album.save = { _, _ in ShareImageReport([.saved]) }
        start(album, [first, second])
        await settle(album)
        start(album, [first])
        await settle(album)
        XCTAssertEqual(messages, ["share.save_images.failed", "share.saved"])
    }

    private func makeAlbum() -> ShareAlbum {
        let album = ShareAlbum()
        album.onReport = { self.reports.append($0) }
        album.save = { images, _ in
            self.calls.append(images)
            return ShareImageReport(images.count == 1 ? [.saved] : [.saved, .failed(.timeout)])
        }
        return album
    }

    private func start(_ album: ShareAlbum, _ images: [Data], single: Bool = false) {
        album.start(images, single: single, isCurrent: { self.valid }, notify: { key, _ in self.messages.append(key) })
    }

    private func settle(_ album: ShareAlbum) async {
        for _ in 0..<100 where album.saving {
            await Task.yield()
        }
        XCTAssertFalse(album.saving)
    }
}
