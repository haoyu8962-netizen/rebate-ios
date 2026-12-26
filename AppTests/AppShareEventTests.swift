@testable import Couli
import Generated
import Trade
import XCTest

@MainActor
final class AppShareEventTests: XCTestCase {
    func testOnlyStepAndResultAreReported() {
        func check(_ action: ShareInteraction, _ name: String, _ fields: [String: TrackValue]) {
            let event = AppShare.event(action)
            XCTAssertEqual(event.page, "ProductShare")
            XCTAssertEqual(event.name, name)
            XCTAssertEqual(event.fields, fields)
            XCTAssertTrue(event.missingRequired.isEmpty)
        }
        check(.generated(success: true), "share_generate", ["result": .string("success")])
        check(.generated(success: false), "share_generate", ["result": .string("failed")])
        check(.copied(.fullText), "share_copy", ["kind": .string("full_text")])
        check(.copied(.tpwdOnly), "share_copy", ["kind": .string("tpwd_only")])
        check(.copied(.linkOnly), "share_copy", ["kind": .string("link_only")])
        check(.cancelled(.edit), "share_cancel", ["stage": .string("edit")])
        check(.cancelled(.generate), "share_cancel", ["stage": .string("generate")])
        check(.cancelled(.handoff), "share_cancel", ["stage": .string("handoff")])
    }

    func testHandoffNeverReportsDelivered() {
        let cases: [(ShareHandoffOutcome, String)] = [
            (.completed, "handed_off"), (.failed, "failed"), (.cancelled, "cancelled"),
        ]
        for (status, value) in cases {
            let event = AppShare.event(.handoff(status))
            XCTAssertEqual(event.name, "share_handoff")
            XCTAssertEqual(event.fields, ["handoff_channel": .string("system"), "result": .string(value)])
        }
    }
}
