import Foundation
@testable import Trade
import XCTest

@MainActor
final class ShareImageWindowTests: XCTestCase {
    func testPreviewKeepsOnlyCurrentAndAdjacentImagesAndReleasesBytesOnExit() async throws {
        let store = ShareImageStore(fetch: { _ in Data([1]) }, decode: { _ in NSObject() })
        let urls = try (0..<20).map { try XCTUnwrap(URL(string: "https://h5.couli.invalid/\($0).png")) }
        store.preview(urls, at: 8)
        XCTAssertEqual(store.states.keys.sorted(), [7, 8, 9])
        for _ in 0..<100 where !store.isLoaded(8) {
            await Task.yield()
        }
        XCTAssertNotNil(store.data(8))
        store.preview(urls, at: 19)
        XCTAssertEqual(store.states.keys.sorted(), [18, 19])
        XCTAssertNil(store.data(8))
        XCTAssertNil(store.image(8))
        store.preview(urls, at: 0)
        XCTAssertEqual(store.states.keys.sorted(), [0, 1])
        store.cancel()
        for _ in 0..<10 {
            await Task.yield()
        }
        XCTAssertTrue(store.states.isEmpty)
        XCTAssertNil(store.data(0))
    }
}
