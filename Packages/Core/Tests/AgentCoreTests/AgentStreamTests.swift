@testable import AgentCore
import Foundation
import XCTest

final class AgentStreamTests: XCTestCase {
    func testArbitraryByteBoundariesAndHeartbeats() throws {
        var decoder = AgentStreamDecoder()
        let wire = "\u{feff}: ping\r\n\r\nevent: text.delta\r\nid: 2\r\n" +
            "data: {\"seq\":2,\r\ndata: \"delta\":\"找到🦊\"}\r\n\r\n"
        let frames = try wire.utf8.flatMap { try decoder.feed(Data([$0])) }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?.event, "text.delta")
        XCTAssertEqual(frames.first?.id, 2)
        XCTAssertEqual(frames.first?.data, Data("{\"seq\":2,\n\"delta\":\"找到🦊\"}".utf8))
    }

    func testDoesNotReleasePartialEvents() throws {
        var decoder = AgentStreamDecoder()
        let prefix = "event: meta\nid: 1\ndata: {}\n"
        XCTAssertTrue(try decoder.feed(Data(prefix.utf8)).isEmpty)
        let frames = try decoder.feed(Data("\nevent: done\nid: 2\ndata: {}\n\n".utf8))
        XCTAssertEqual(frames.map(\.event), ["meta", "done"])
    }

    func testRejectsOversizeBeforeNewlineAndBoundsCombinedData() {
        var decoder = AgentStreamDecoder()
        XCTAssertThrowsError(try decoder.feed(Data(repeating: 65, count: 65_553)))
        var second = AgentStreamDecoder()
        let first = String(repeating: "x", count: 32_768)
        XCTAssertThrowsError(try second.feed(Data("event: card\nid: 2\ndata: \(first)\ndata: \(first)\n\n".utf8)))
    }

    func testIgnoresCommentsButRejectsIncompleteIdentity() {
        var decoder = AgentStreamDecoder()
        XCTAssertThrowsError(try decoder.feed(Data(": ping\n\nevent: card\ndata: {}\n\n".utf8)))
    }
}
