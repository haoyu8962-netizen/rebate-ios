import ClientCore
import Clipboard
@testable import Couli
import Foundation
import Router
import XCTest

@MainActor
final class DelayedClipboardReader: AutomaticClipboardReader {
    private(set) var callbacks: [@MainActor (ClipboardReadResult) -> Void] = []
    private(set) var operations: [Progress] = []

    func readText(_ completion: @escaping @MainActor (ClipboardReadResult) -> Void) -> Progress? {
        let progress = Progress(totalUnitCount: 1)
        operations.append(progress)
        callbacks.append(completion)
        return progress
    }

    func send(_ value: ClipboardReadResult, at index: Int? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let position = index ?? callbacks.count - 1
        guard callbacks.indices.contains(position) else {
            return XCTFail("没有待交付的读取", file: file, line: line)
        }
        callbacks[position](value)
    }
}

extension ClipboardWiringTests {
    func automaticFixture(clock: (() -> Int64)? = nil,
                          salt: any ClipboardSaltStore = MemoryClipboardSaltStore())
        -> (Fixture, DelayedClipboardReader) {
        let fixture = make(clock: clock, salt: salt)
        let reader = DelayedClipboardReader()
        let app = fixture.clipboard
        app.automatic.reader = reader
        app.windowAttached(app.tab.id, focused: true, interactive: true)
        fixture.system.changeCount = 7
        return (fixture, reader)
    }

    func testApprovalMayFinishWhileInactiveAndConsumesOneRead() async throws {
        let (fixture, reader) = automaticFixture()
        let app = fixture.clipboard
        app.sceneActive()
        app.automatic.active = false
        app.windowAttached(app.tab.id, focused: false, interactive: true)
        reader.send(.text("聊天记录 13800138000 验证码 123456 \(link)"))
        app.sceneActive()
        XCTAssertEqual(app.parseCount, 0)
        app.windowAttached(app.tab.id, focused: true, interactive: true)
        reader.send(.text("https://m.tb.cn/h.another"))
        app.sceneActive()
        await waitUntil("没有结算") { app.automatic.task == nil }
        XCTAssertEqual(reader.callbacks.count, 1)
        XCTAssertEqual(fixture.api.bodies.count, 1)
        let body = try XCTUnwrap(fixture.api.bodies.first)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: String])
        XCTAssertEqual(object, ["scene": "clipboard", "text": "https://e.tb.cn/h.Demo01?tk=Sample\n降噪蓝牙耳机"])
        XCTAssertEqual(fixture.system.writes, 0)
        XCTAssertTrue(fixture.routing.router.path.isEmpty)
        guard case let .cardList(rows, _) = app.result?.kind else { return XCTFail("没有商品卡片") }
        XCTAssertEqual(rows.count, 1)
        app.autoSwitch.set(false)
        XCTAssertNil(app.result)
    }

    func testOldResponseCannotFinishNewRound() async {
        let (fixture, reader) = automaticFixture()
        let app = fixture.clipboard
        app.sceneActive()
        app.sceneBackground()
        XCTAssertTrue(reader.operations.first?.isCancelled == true)
        app.sceneActive()
        reader.send(.text(link), at: 0)
        XCTAssertNotNil(app.automatic.task)
        reader.send(.text("邀请码 K7M2QX"))
        await settle()
        guard case .inviteConfirm = app.result?.kind else { return XCTFail("邀请应等待确认") }
        XCTAssertNil(app.automatic.task)
        XCTAssertEqual(fixture.api.bodies.count, 0)
    }

    func testOldReceiptCannotUploadAfterChanges() async {
        let drop: [(Fixture) -> Void] = [
            { $0.clipboard.autoSwitch.set(false) },
            { $0.state.privacy = .basicMode },
            { $0.state.session += 1 },
            { $0.state.epoch += 1 },
            { $0.system.changeCount += 1 },
            { $0.state.overlay = "step_up" },
            { $0.clipboard.pathChanged([RouteDestination(route: "Login")]) },
            { $0.clipboard.windowDetached($0.clipboard.tab.id) },
            { $0.state.config = #"{"features":{"clipboard":{"auto_read":{"ios":false}}}}"# },
            { $0.state.config = #"{"features":{"flags":{"clipboard.enabled.taobao":false}}}"# },
        ]
        for (index, action) in drop.enumerated() {
            let (fixture, reader) = automaticFixture()
            let app = fixture.clipboard
            app.sceneActive()
            action(fixture)
            reader.send(.text(link))
            await settle()
            XCTAssertNil(app.automatic.task, "变更 \(index)")
            XCTAssertTrue(fixture.api.bodies.isEmpty, "变更 \(index)")
            XCTAssertNil(app.result, "变更 \(index)")
        }
    }
}

extension ClipboardWiringTests {
    func testAutoParseCancelledBeforeSendDoesNotConsumeProductWindow() async {
        let (rig, reader) = automaticFixture()
        let app = rig.clipboard
        app.sceneActive()
        reader.send(.text(link))
        rig.state.config = #"{"features":{"flags":{"clipboard.enabled.taobao":false}}}"#
        await waitUntil("按最新配置取消") { app.automatic.task == nil }
        XCTAssertTrue(app.history.stamps().isEmpty)
        XCTAssertEqual(rig.api.bodies.count, 0)
        rig.state.config = "{}"
        app.sceneBackground()
        app.sceneActive()
        reader.send(.text(link))
        await waitUntil("同一内容可以再次读取") { app.automatic.task == nil }
        XCTAssertEqual(app.history.stamps().count, 1)
        XCTAssertEqual(rig.api.bodies.count, 1)
    }

    func testAutoParseReplyDoesNotChangePageAfterInvalidation() async {
        let exits: [(Fixture) -> Void] = [
            { $0.clipboard.autoSwitch.set(false) },
            { $0.clipboard.clipboardConfigChanged(#"{"features":{"flags":{"clipboard.enabled.taobao":false}}}"#) },
            { $0.clipboard.clipboardConfigChanged(#"{"features":{"clipboard":{"auto_read":{"ios":false}}}}"#) },
            { $0.clipboard.windowDetached($0.clipboard.tab.id) },
            { $0.clipboard.sensitiveOverlayShown() },
            { $0.clipboard.sceneBackground() },
            { $0.state.privacy = .basicMode; $0.clipboard.privacyChanged(.basicMode) },
            { $0.state.session += 1; $0.clipboard.sessionChanged() },
            { $0.state.epoch += 1 },
            { $0.clipboard.modalChanged(true) },
            { $0.routing.router.path = [RouteDestination(route: "Help")] },
        ]
        for (index, exit) in exits.enumerated() {
            let (rig, reader) = automaticFixture()
            let app = rig.clipboard
            rig.api.hold = true
            rig.api.reply = .inline(code: 10405)
            app.sceneActive()
            reader.send(.text(link))
            await rig.api.waitForHeldRequest()
            let task = app.automatic.task?.request
            exit(rig)
            rig.api.release()
            await rig.api.waitForAnswer()
            await task?.value
            XCTAssertNil(app.automatic.task, "变更 \(index)")
            XCTAssertNil(app.result, "变更 \(index)")
            XCTAssertEqual(rig.api.bodies.count, 1, "变更 \(index)")
            XCTAssertEqual(rig.state.forced, 0, "变更 \(index)")
            XCTAssertTrue(rig.state.networkForced.isEmpty)
        }
    }

    func testUserPasteTakesPriorityAndSwitchOffPreservesManualResult() async throws {
        let (rig, reader) = automaticFixture()
        let app = rig.clipboard
        rig.api.reply = .failure(code: 30132)
        app.sceneActive()
        let deliver = try XCTUnwrap(app.beginPaste(entry: AppClipboard.agentLookup))
        XCTAssertTrue(reader.operations.last?.isCancelled == true)
        app.autoSwitch.set(false)
        reader.send(.text("邀请码 K7M2QX"))
        deliver(link)
        await app.waitForParse()
        XCTAssertEqual(rig.api.bodies.count, 1)
        XCTAssertNil(app.automatic.task)
        XCTAssertTrue(app.history.stamps().isEmpty)
        XCTAssertTrue(app.inviteHistory.stamps().isEmpty)
        guard case .unrecognized = app.result?.kind else { return XCTFail("手动结果丢失") }
    }

    func testAutoNoMatchAfterServerResponseDoesNotSilentlyDiscardLookup() async {
        let (rig, reader) = automaticFixture()
        let app = rig.clipboard
        rig.api.reply = .failure(code: 30132)
        app.sceneActive()
        reader.send(.text(link))
        await waitUntil("没有结算") { app.automatic.task == nil }
        guard case .unrecognized = app.result?.kind else { return XCTFail("未显示商品名搜索入口") }
        XCTAssertTrue(rig.routing.router.path.isEmpty)
        app.autoSwitch.set(false)
        XCTAssertNil(app.result)
    }
}

extension ClipboardWiringTests {
    private final class PromptClock {
        var now: Int64 = 1_800_000_000_000
    }

    func testOnlyExplicitDenialThrottlesNewRoundsUntilBoundary() {
        let time = PromptClock()
        let (rig, reader) = automaticFixture(clock: { time.now })
        let app = rig.clipboard
        app.sceneActive()
        reader.send(.unavailable)
        app.sceneActive()
        XCTAssertEqual(reader.callbacks.count, 1)
        XCTAssertNil(app.automatic.deniedAt)
        app.sceneBackground()
        app.sceneActive()
        reader.send(.denied)
        XCTAssertEqual(rig.store.read(AppClipboard.deniedKey), String(time.now))
        app.sceneBackground()
        app.automatic.deniedAt = nil
        time.now += PermissionRequester.throttleMillis - 1
        app.sceneActive()
        XCTAssertEqual(reader.callbacks.count, 2)
        app.sceneBackground()
        time.now += 1
        app.sceneActive()
        XCTAssertEqual(reader.callbacks.count, 3)
        reader.send(.denied)
        app.sceneBackground()
        app.autoSwitch.set(false)
        app.autoSwitch.set(true)
        XCTAssertNil(rig.store.read(AppClipboard.deniedKey))
        app.sceneActive()
        XCTAssertEqual(reader.callbacks.count, 4)
        reader.send(.empty)
        XCTAssertTrue(rig.api.bodies.isEmpty)
        XCTAssertNil(app.automatic.task)
    }

    func testAutoDenialDoesNotBlockExplicitGestureAndWithdrawalErasesTimestamp() async {
        let (rig, reader) = automaticFixture()
        let app = rig.clipboard
        app.sceneActive()
        reader.send(.denied)
        app.pasted(entry: AppClipboard.agentLookup, text: link)
        await app.waitForParse()
        XCTAssertEqual(rig.api.bodies.count, 1)
        rig.state.privacy = .notDecided
        app.privacyChanged(.notDecided)
        XCTAssertNil(app.automatic.deniedAt)
        XCTAssertNil(rig.store.read(AppClipboard.deniedKey))
    }

    func testHomeCampaignWaitsThroughReadAndResultPresentation() async throws {
        let (rig, reader) = automaticFixture()
        let app = rig.clipboard
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        let homeRig = HomeAppFixture.make(
            suiteName: suiteName,
            defaults: defaults,
            storageRoot: directory,
            account: nil
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        homeRig.home.clipboard = app
        app.windowAttached(app.tab.id, focused: false, interactive: true)
        app.sceneActive()
        XCTAssertTrue(homeRig.home.clipboardPrompt)
        XCTAssertTrue(reader.callbacks.isEmpty)
        app.windowAttached(app.tab.id, focused: true, interactive: true)
        reader.send(.text(link))
        XCTAssertTrue(homeRig.home.clipboardPrompt)
        await waitUntil("没有结算") { app.automatic.task == nil }
        XCTAssertFalse(app.automaticPending)
        let result = try XCTUnwrap(app.result)
        XCTAssertTrue(homeRig.home.clipboardPrompt)
        app.dismissResult(result.id)
        XCTAssertFalse(homeRig.home.clipboardPrompt)
        app.sceneBackground()
        app.sceneActive()
        reader.send(.unavailable)
        XCTAssertFalse(homeRig.home.clipboardPrompt)
    }

    func testManualLookupsRemainAvailableAfterSystemUnavailable() async {
        let (rig, reader) = automaticFixture()
        let app = rig.clipboard
        rig.routing.router.path = [RouteDestination(route: "InviteBackfill")]
        app.sceneActive()
        rig.routing.router.path = []
        app.windowAttached(app.tab.id, focused: true, interactive: true)
        XCTAssertTrue(reader.callbacks.isEmpty)
        XCTAssertFalse(app.automaticPending)
        app.sceneBackground()
        app.sceneActive()
        XCTAssertEqual(reader.callbacks.count, 1)
        reader.send(.unavailable)
        XCTAssertFalse(app.automaticPending)
        app.pasted(entry: AppClipboard.agentLookup, text: link)
        await app.waitForParse()
        XCTAssertEqual(rig.api.bodies.count, 1)
    }
}
