import BridgeHost
import Clipboard
@testable import Couli
import Foundation
import Router
import XCTest

extension ClipboardWiringTests {
    private struct WebPasteFixture {
        let rig: Fixture
        let reader: DelayedClipboardReader
        let page: UUID
    }

    private func webPasteFixture() -> WebPasteFixture {
        let (fixture, reader) = automaticFixture()
        fixture.state.guest = false
        let page = RouteDestination(route: "Help")
        let app = fixture.clipboard
        app.pathChanged([page])
        app.sceneActive()
        return WebPasteFixture(rig: fixture, reader: reader, page: page.id)
    }

    func testWebPasteExplicitActionReturnsOnlyToCallingPage() async {
        let context = webPasteFixture()
        let (fixture, reader, page) = (context.rig, context.reader, context.page)
        let app = fixture.clipboard
        app.autoSwitch.set(false)
        let work = Task { @MainActor in await app.bridgePaste(page: page) }
        await waitUntil("未发起粘贴") { !reader.callbacks.isEmpty }
        let second = await app.bridgePaste(page: page)
        XCTAssertEqual(second.code, BridgeCode.nativeError)
        XCTAssertEqual(reader.callbacks.count, 1)
        let input = "  邀请码 K7M2QX\n\(link)  "
        app.automatic.active = false
        reader.send(.text(input))
        reader.send(.text("second"))
        app.sceneActive()
        let reply = await work.value
        XCTAssertEqual(reply.code, BridgeCode.ok)
        XCTAssertEqual(reply.data?["text"] as? String, input)
        XCTAssertNil(app.automatic.bridge)
        XCTAssertNil(app.result)
        XCTAssertEqual(app.parseCount, 0)
        XCTAssertTrue(fixture.api.bodies.isEmpty)
        XCTAssertEqual(fixture.system.writes, 0)
    }

    func testWebPasteLosesOwnershipOnSessionPagePrivacyOrCancellation() async {
        let changes: [(Fixture) -> Void] = [
            { $0.state.privacy = .notDecided },
            { $0.state.epoch += 1 },
            { $0.state.session += 1 },
            { $0.state.overlay = "step_up" },
            { $0.clipboard.sceneBackground() },
            { $0.clipboard.pathChanged([RouteDestination(route: "Help")]) },
            { $0.clipboard.sessionChanged() },
        ]
        for (index, change) in changes.enumerated() {
            let context = webPasteFixture()
            let (fixture, reader, page) = (context.rig, context.reader, context.page)
            let app = fixture.clipboard
            let work = Task { @MainActor in await app.bridgePaste(page: page) }
            await waitUntil("未发起粘贴") { !reader.callbacks.isEmpty }
            change(fixture)
            reader.send(.text(link))
            let reply = await work.value
            XCTAssertEqual(reply.code, BridgeCode.cancelled, "变更 \(index)")
            XCTAssertNil(reply.data)
            XCTAssertNil(app.automatic.bridge)
            XCTAssertTrue(reader.operations.first?.isCancelled == true)
        }
    }

    func testWebPasteCancellationAfterReceiptAndLateResultCannotFulfillNextRequest() async {
        let context = webPasteFixture()
        let (fixture, reader, page) = (context.rig, context.reader, context.page)
        let app = fixture.clipboard
        let work = Task { @MainActor in await app.bridgePaste(page: page) }
        await waitUntil("未发起粘贴") { !reader.callbacks.isEmpty }
        work.cancel()
        reader.send(.text(link))
        let reply = await work.value
        XCTAssertEqual(reply.code, BridgeCode.cancelled)
        let next = Task { @MainActor in await app.bridgePaste(page: page) }
        await waitUntil("未发起第二次粘贴") { reader.callbacks.count == 2 }
        reader.send(.text(link), at: 0)
        reader.send(.empty)
        let answer = await next.value
        XCTAssertEqual(answer.code, BridgeCode.ok)
        XCTAssertEqual(answer.data?["text"] as? String, "")
    }

    func testWebPasteTimeoutAndUnavailabilityHaveExplicitOutcomes() async {
        let context = webPasteFixture()
        let (fixture, reader, page) = (context.rig, context.reader, context.page)
        let app = fixture.clipboard
        let invalid = await app.bridgePaste(page: UUID())
        XCTAssertEqual(invalid.code, BridgeCode.cancelled)
        XCTAssertEqual(reader.callbacks.count, 0)
        let timeout = await app.bridgePaste(page: page, deadline: .milliseconds(35))
        XCTAssertEqual(timeout.code, BridgeCode.nativeError)
        XCTAssertTrue(reader.operations.first?.isCancelled == true)
        let samples: [(ClipboardReadResult, Int)] = [
            (.denied, BridgeCode.cancelled), (.unavailable, BridgeCode.nativeError),
        ]
        for (index, sample) in samples.enumerated() {
            let work = Task { @MainActor in await app.bridgePaste(page: page) }
            await waitUntil("未发起粘贴") { reader.callbacks.count == index + 2 }
            reader.send(sample.0)
            let reply = await work.value
            XCTAssertEqual(reply.code, sample.1)
            XCTAssertNil(reply.data)
        }
        XCTAssertNil(app.automatic.deniedAt)
    }

    func testProviderErrorsOnlyExplicitCancellationCountsAsDenial() {
        let cancelled = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        let other = NSError(domain: NSURLErrorDomain, code: NSUserCancelledError)
        XCTAssertEqual(UIKitSystemClipboard.result(text: nil, error: cancelled), .denied)
        XCTAssertEqual(UIKitSystemClipboard.result(text: link, error: other), .unavailable)
        XCTAssertEqual(UIKitSystemClipboard.result(text: nil, error: nil), .unavailable)
        XCTAssertEqual(UIKitSystemClipboard.result(text: "", error: nil), .empty)
        XCTAssertEqual(UIKitSystemClipboard.result(text: link, error: nil), .text(link))
    }
}
