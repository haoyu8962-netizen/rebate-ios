@testable import WalletCore
import XCTest

@MainActor
final class PendingAbandonPromptTests: XCTestCase {
    private var fixture: App13a1PipelineFixture!

    override func setUp() async throws {
        try await super.setUp()
        App13a1Stub.reset()
        fixture = App13a1PipelineFixture()
    }

    override func tearDown() async throws {
        fixture.closePanel()
        fixture = nil
        App13a1Stub.reset()
        try await super.tearDown()
    }

    private func pending(_ key: String = "same-key", summary: String = "summary", busy: Bool = false) -> PendingView {
        PendingView(key: key, summary: summary, createdAtMillis: 1000, inFlight: busy)
    }

    func testAReplacedOrBusyRecordInvalidatesItsPrompt() throws {
        let flow = fixture.flow
        for update in [pending("new"), pending(summary: "changed"), pending(busy: true), nil] {
            let record = pending()
            flow.reconcile(record)
            flow.askAbandon(key: record.key, owner: fixture.owner)
            let initial = try XCTUnwrap(flow.state.abandonPrompt)
            flow.reconcile(record)
            XCTAssertEqual(flow.state.abandonPrompt, initial)
            flow.reconcile(update)
            XCTAssertNil(flow.state.abandonPrompt)
            flow.cancelAbandon(initial)
            flow.abandon(initial, owner: fixture.owner)
            XCTAssertEqual(flow.state.pending, update)
        }
        XCTAssertTrue(App13a1Stub.requests.isEmpty)
    }

    func testPromptCannotBeReplacedByDoubleTapOrConsumedByAnotherOwner() throws {
        let flow = fixture.flow
        flow.reconcile(pending())
        flow.askAbandon(key: "same-key", owner: fixture.owner)
        let first = try XCTUnwrap(flow.state.abandonPrompt)
        flow.askAbandon(key: "same-key", owner: fixture.owner)
        flow.cancelAbandon(nil)
        flow.abandon(nil, owner: fixture.owner)
        flow.abandon(first, owner: .none)
        XCTAssertEqual(flow.state.abandonPrompt, first)
        flow.cancelAbandon(first)
        XCTAssertNil(flow.state.abandonPrompt)
        flow.askAbandon(key: "same-key", owner: fixture.owner)
        let second = try XCTUnwrap(flow.state.abandonPrompt)
        XCTAssertNotEqual(first, second)
        flow.abandon(first, owner: fixture.owner)
        flow.cancelAbandon(first)
        XCTAssertEqual(flow.state.abandonPrompt, second)
        XCTAssertEqual(flow.state.pending, pending())
        XCTAssertTrue(App13a1Stub.requests.isEmpty)
    }
}
