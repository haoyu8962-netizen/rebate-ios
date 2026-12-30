@testable import Clipboard
@testable import Couli
import Foundation
import Router
import SecureStore
import XCTest

private struct ClipboardSpec: Decodable {
    let manualPasteInviteDedup: Section

    struct Section: Decodable {
        let flows: [Flow]
    }

    struct Flow: Decodable {
        let name: String
        let given: [String: String]
        let steps: [Step]
    }

    struct Step: Decodable {
        let op: String
        let entry: String?
        let text: String?
        let ms: Int64?
        let then: String?
        let expect: Expectation?
    }

    struct Expectation: Decodable {
        let show: Bool?
        let uploads: Int?
        let fallback: Bool?
        let code: String?
        let inviteRecords: Int?
        let productRecords: Int?
    }
}

@MainActor
private final class ClipboardScenario {
    let rig: ClipboardWiringTests.Fixture
    let reader: DelayedClipboardReader
    let secure = MemorySecureStore()
    let clock = ScenarioClock()
    var sourcePage: UUID?
    var app: AppClipboard {
        rig.clipboard
    }

    final class ScenarioClock {
        var now: Int64 = 1_800_000_000_000
    }

    init(_ test: ClipboardWiringTests, guest: Bool) {
        let time = clock
        (rig, reader) = test.automaticFixture(clock: { time.now }, salt: KeychainClipboardSalt(secure: secure))
        rig.state.guest = guest
        app.sceneActive()
        reader.send(.empty)
    }

    func run(_ step: ClipboardSpec.Step, label: String) async throws {
        sourcePage = nil
        let uploads = rig.api.bodies.count
        let previous = app.result?.id
        let filled = try await perform(step, label: label)
        let current = app.result.flatMap { $0.id == previous ? nil : $0 }
        if let check = step.expect {
            assertResult(current, check: check, filled: filled, count: rig.api.bodies.count - uploads, label: label)
        }
        if let current {
            if step.then == "confirm" {
                app.confirmInvite(current.id)
            } else if step.then != "ignore" {
                app.dismissResult(current.id)
            }
        }
        if !rig.routing.router.path.isEmpty {
            rig.routing.router.path = []
        }
    }

    private func perform(_ step: ClipboardSpec.Step, label: String) async throws -> String? {
        var filled: String?
        let text = step.text ?? ""
        switch step.op {
        case "foreground":
            app.sceneBackground()
            rig.routing.router.path = []
            rig.system.changeCount += 1
            app.sceneActive()
            if app.automatic.task != nil {
                reader.send(.text(text))
            }
            await waitUntil("自动识别未结束 \(label)") { self.app.automatic.task == nil }
        case "paste":
            let entry = try XCTUnwrap(step.entry)
            if entry == ManualPasteAction.entrySearchTyping {
                rig.routing.router.path = [RouteDestination(route: AppClipboard.searchRoute)]
            }
            sourcePage = rig.routing.router.path.last?.id
            app.pasted(entry: entry, text: text)
            await app.waitForParse()
        case "fill_input":
            rig.routing.router.path = [RouteDestination(route: "InviteBackfill")]
            filled = InviteCodeExtractor.extract(text)
        case "bridge_read":
            await pasteIntoWebPage(text)
        case "app_write":
            XCTAssertTrue(app.writer.write(text), label)
        default:
            try changeState(step)
        }
        return filled
    }

    private func pasteIntoWebPage(_ text: String) async {
        let page = RouteDestination(route: AppClipboard.helpRoute)
        rig.routing.router.path = [page]
        let work = Task { @MainActor in await app.bridgePaste(page: page.id) }
        await waitUntil("网页未开始读取") { self.app.automatic.bridge != nil }
        reader.send(.text(text))
        let reply = await work.value
        XCTAssertEqual(reply.data?["text"] as? String, text)
    }

    private func changeState(_ step: ClipboardSpec.Step) throws {
        switch step.op {
        case "wait":
            clock.now += try XCTUnwrap(step.ms)
        case "login", "logout", "switch_account":
            rig.state.guest = step.op == "logout"
            rig.state.session += 1
            app.sessionChanged()
        case "withdraw_consent", "basic_mode":
            rig.state.privacy = step.op == "basic_mode" ? .basicMode : .notDecided
            app.privacyChanged(rig.state.privacy)
        case "consent_again":
            rig.state.privacy = .consented
            app.privacyChanged(.consented)
            app.autoSwitch.set(true)
        case "salt_rotate":
            try rig.store.clipboardSalt.saveSalt(Data(repeating: 5, count: 32))
        case "salt_unavailable", "salt_restore":
            secure.failReads = step.op == "salt_unavailable"
        default: XCTFail("未处理的步骤 \(step.op)")
        }
    }

    private func countValid(_ history: PromptHistory) -> Int {
        if !secure.failReads, let data = try? rig.store.clipboardSalt.loadSalt(),
           ClipboardFingerprint(data)?.saltID != rig.store.read(ClipboardFingerprints.marker) {
            return 0
        }
        return history.stamps().filter { ClipboardClassifier.withinWindow(clock.now - $0.atMs) }.count
    }

    private func assertResult(_ current: ClipboardResult?, check: ClipboardSpec.Expectation,
                              filled: String?, count: Int, label: String) {
        let shown = if case .inviteConfirm = current?.kind {
            true
        } else {
            false
        }
        let fallback: Bool = switch current?.kind {
        case .notice, .networkFailed, .unrecognized: true
        default: rig.routing.router.path.last?.route == AppClipboard.searchRoute && rig.routing.router.path.last?
            .id != sourcePage
        }
        if let show = check.show {
            XCTAssertEqual(shown, show, label)
        }
        if let uploads = check.uploads {
            XCTAssertEqual(count, uploads, label)
        }
        if let expected = check.fallback {
            XCTAssertEqual(fallback, expected, label)
        }
        if let code = check.code {
            XCTAssertEqual(filled, code, label)
        }
        if let records = check.inviteRecords {
            XCTAssertEqual(countValid(app.inviteHistory), records, label)
        }
        if let records = check.productRecords {
            XCTAssertEqual(countValid(app.history), records, label)
        }
    }
}

extension ClipboardWiringTests {
    /// 与 contracts/snapshot 同步，按步骤执行，不复制上游的预期到另一份数据表里。
    func testAllSharedInviteDedupFlows() async throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("contracts/snapshot/specs/client/clipboard-vectors.json")
        let spec = try JSONDecoder().decode(ClipboardSpec.self, from: Data(contentsOf: path))
        let flows = spec.manualPasteInviteDedup.flows
        XCTAssertEqual(flows.count, 17)
        XCTAssertEqual(flows.flatMap(\.steps).count, 95)
        for flow in flows {
            let scenario = ClipboardScenario(self, guest: flow.given["session"] == "guest")
            for (index, step) in flow.steps.enumerated() {
                try await scenario.run(step, label: "\(flow.name) #\(index + 1) \(step.op)")
            }
        }
    }
}
