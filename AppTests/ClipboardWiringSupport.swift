import ClientCore
import Clipboard
import Config
@testable import Couli
import CouliNetwork
import Foundation
import Router
import XCTest

extension AppClipboard {
    /// 粘贴会同步置忙，解析返回后在同一次主线程回调里清除 busy 并处理结果。
    func waitForParse(file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil("粘贴解析未完成", file: file, line: line) { !self.busy }
    }
}

/// APP-07 接线测试（续）：行内 10405、多卡、旧回调、撤回清理。
extension ClipboardWiringTests {
    // MARK: - 行内 10405、多卡

    func testInline10405EntersServerForcedUpdate() async {
        let fixture = make()
        fixture.clipboard.sceneActive()
        fixture.api.reply = .inline(code: 10405)
        fixture.clipboard.pasted(entry: ManualPasteAction.entryHome, text: link)
        await fixture.clipboard.waitForParse()
        XCTAssertEqual(fixture.state.forced, 1, "行内 10405 主动进强更（共性第 20 条）")
    }

    func testMultipleResultsListAndInlineRateLimit() async throws {
        let fixture = make()
        fixture.clipboard.sceneActive()
        fixture.api.reply = .multi(errorCode: 42901)
        fixture.clipboard.pasted(entry: ManualPasteAction.entryHome, text: link)
        await fixture.clipboard.waitForParse()
        guard case let .cardList(rows, _) = try XCTUnwrap(fixture.clipboard.result).kind else {
            return XCTFail("多卡弹层")
        }
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(fixture.clipboard.blocked, "行内 42901 启动共享禁用期")
    }

    func testStaleResultCallbackDoesNotActOnNewResult() throws {
        let fixture = make()
        fixture.clipboard.sceneActive()
        fixture.clipboard.pasted(entry: ManualPasteAction.entryHome, text: "邀请码 K7M2QX")
        let old = try XCTUnwrap(fixture.clipboard.result)
        fixture.clipboard.pasted(entry: ManualPasteAction.entryHome, text: "普通文字，没有链接")
        let current = try XCTUnwrap(fixture.clipboard.result)
        fixture.clipboard.confirmInvite(old.id)
        fixture.clipboard.dismissResult(old.id)
        XCTAssertEqual(fixture.clipboard.result?.id, current.id, "旧回调不执行、不清新结果（共性第 18、26 条）")
        XCTAssertTrue(fixture.routing.router.path.isEmpty)
    }

    // MARK: - 撤回同意清记录

    func testWithdrawalCleanerDeletesRecords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        let store = ClipboardFileStore(file: ClientFile(name: "records.json", baseDirectory: directory))
        let ledger = ClipboardWriteLedger(store: store)
        XCTAssertTrue(ledger.record("written"))
        XCTAssertTrue(ledger.contains("written"))
        let cleaner = ClipboardRecordsCleaner(store: store)
        try cleaner.cleanForEnvironmentSwitch()
        XCTAssertFalse(ledger.contains("written"), "撤回后 hash 记录清空")
        let registry = EnvironmentSwitchCleanerRegistry(cleaners: [])
        ClipboardRecordsCleaner.register(cleaner, withdrawal: registry)
        ClipboardRecordsCleaner.register(cleaner, withdrawal: registry)
        XCTAssertEqual(registry.registeredNames, [ClipboardRecordsCleaner.name])
        let file = directory.appendingPathComponent("com.couli.app/records.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "记录文件已删除（只存 hash，从不存原文）")
    }
}

/// 假系统剪贴板：changeCount、detectPatterns 命中与否、读写计数（不读正文）。
@MainActor
final class FakeSystemClipboard: SystemClipboard {
    var changeCount = 0
    var detectHit = false
    private(set) var detectCalls = 0
    private(set) var writes = 0

    func detectLink(_ completion: @escaping @MainActor (Bool) -> Void) {
        detectCalls += 1
        completion(detectHit)
    }

    func write(_: String) {
        writes += 1
        changeCount += 1
    }
}

/// 假 parse 服务：记录请求体，可挂起再放行；回答由 `reply` 决定。
final class FakeParseApi: ParseApi, @unchecked Sendable {
    enum Reply {
        case success(card: Bool)
        case multi(errorCode: Int)
        case inline(code: Int)
        case failure(code: Int)
        case rateLimited(millis: Int64)
        /// 整体失败，Effect 种类给定（FU-IOS-0712 R1-03：整体 10405 的强更 / 非强更对照）。
        case whole(code: Int, kind: ErrorEffectKind)
    }

    private let lock = NSLock()
    private var recorded: [String] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var answered = 0
    var hold = false
    var reply: Reply = .success(card: true)

    var bodies: [String] {
        lock.withLock { recorded }
    }

    /// 请求体写入后还要等挂起点就绪，避免过早 release 错过要恢复的请求。
    @MainActor
    func waitForHeldRequest(file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil("解析请求未挂起", file: file, line: line) {
            self.lock.withLock { !self.waiters.isEmpty }
        }
    }

    /// 放行后等挂起的请求真正回包，否则「迟到回包不生效」在回包到达前就断言，等于没测。
    @MainActor
    func waitForAnswer(file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil("解析请求没有回包", file: file, line: line) {
            self.lock.withLock { self.answered == self.recorded.count }
        }
    }

    func release() {
        let pending = lock.withLock {
            hold = false
            defer { waiters = [] }
            return waiters
        }
        pending.forEach { $0.resume() }
    }

    func send(_ call: ApiCall, isValid: @escaping @Sendable () -> Bool) async -> ApiResult {
        defer { lock.withLock { answered += 1 } }
        let held = lock.withLock {
            recorded.append(call.body ?? "")
            return hold
        }
        if held {
            await withCheckedContinuation { continuation in
                lock.withLock { waiters.append(continuation) }
            }
        }
        guard isValid() else { return .localReject(reason: LocalRejectReason.callCancelled) }
        return result()
    }

    private func result() -> ApiResult {
        let trace = "trace-00001a2b3c"
        let card = #"{"product_key":"tb:milk","platform":"taobao","item_ref":"ref-1","#
            + #""link_id":"link-parse-1","title":"t"}"#
        let hit = #"{"platform":"taobao","kind":"url","raw":"https://e.tb.cn/h.Demo01"}"#
        switch reply {
        case .success:
            return .success(data: Data(#"{"results":[{"hit":\#(hit),"card":\#(card)}]}"#.utf8), traceId: trace,
                            idempotencyKey: nil)
        case let .multi(code):
            let rows = #"[{"hit":\#(hit),"card":\#(card)},{"hit":\#(hit),"error_code":\#(code)}]"#
            return .success(data: Data(#"{"results":\#(rows)}"#.utf8), traceId: trace, idempotencyKey: nil)
        case let .inline(code):
            return .success(data: Data(#"{"results":[{"hit":\#(hit),"error_code":\#(code)}]}"#.utf8), traceId: trace,
                            idempotencyKey: nil)
        case let .failure(code):
            return .failure(code: code, msg: "", data: nil, traceId: trace,
                            effect: ErrorEffect(code: code, kind: .toast), idempotencyKey: nil)
        case let .whole(code, kind):
            return .failure(code: code, msg: "", data: Data(#"{"min_supported_version":"9.9.9"}"#.utf8), traceId: trace,
                            effect: ErrorEffect(code: code, kind: kind), idempotencyKey: nil)
        case let .rateLimited(millis):
            var effect = ErrorEffect(code: 42901, kind: .disableButton)
            effect.disableMillis = millis
            return .failure(code: 42901, msg: "", data: nil, traceId: trace, effect: effect, idempotencyKey: nil)
        }
    }
}
