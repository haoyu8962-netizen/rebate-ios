@testable import BridgeHost
import Foundation
import XCTest

/// 桥 cs.open 的宿主侧行为（契约 bridge.schema.json `cs.open`：entry 必填 1–64、result 只有 opened、timeout_ms 10000）。
/// 客服入口用替身；页面、路由与真实入口的绑定在 AppTests/CustomerServiceBridgeTests。
@MainActor
final class BridgeCustomerServiceTests: XCTestCase {
    private let origin = "https://h5.example.test"
    private var state = BridgeCustomerServiceTests.caller()
    private var disabled: Set<String> = []
    private let service = CsServices()
    private let ui = CsUI()
    /// 宿主在回包前要活着（它的任务只弱引用自己）。
    private var hosts: [BridgeHost] = []

    private static func caller(
        privacy: String = BridgePrivacy.consented, account: String? = "u1#1",
        update: String = BridgeUpdateState.supported
    ) -> BridgeCallerState {
        BridgeCallerState(privacy: privacy, accountKey: account, update: update)
    }

    private func makeHost(
        services: (any BridgeServices)? = nil,
        awaitUpdate: @escaping @MainActor () async -> String = { BridgeUpdateState.supported }
    ) -> BridgeHost {
        let host = BridgeHost(
            protocol: { [origin] in BridgeProtocol(trustedOrigins: [origin], linkPatterns: [:], shareDomains: []) },
            caller: { [unowned self] in state },
            services: services ?? service, ui: ui, awaitUpdate: awaitUpdate,
            disabledMethods: { [unowned self] in disabled }
        )
        hosts.append(host)
        return host
    }

    private func call(
        _ host: BridgeHost, id: String, params: [String: Any] = ["entry": "Help"], mainFrame: Bool = true
    ) throws -> CsReply {
        let reply = CsReply()
        let data = try JSONSerialization.data(
            withJSONObject: ["v": 1, "id": id, "method": "cs.open", "params": params]
        )
        let raw = try XCTUnwrap(String(bytes: data, encoding: .utf8))
        host.handle(raw: raw, origin: origin, isMainFrame: mainFrame, userGesture: false) { reply.values.append($0) }
        return reply
    }

    private func settle() async {
        for _ in 0..<20 {
            await Task.yield()
        }
    }

    private func settled(_ reply: CsReply) async {
        await waitFor("cs.open 没有结算") { !reply.values.isEmpty }
        await settle()
        XCTAssertEqual(reply.values.count, 1, "只回一次")
    }

    // MARK: - 结果

    func testResultIsExactlyOpened() async throws {
        let host = makeHost()
        for opened in [true, false] {
            service.result = opened
            let reply = try call(host, id: "r-\(opened)")
            await settled(reply)
            XCTAssertEqual(reply.code, 0, "打不开也是正常结果，不是错误码")
            XCTAssertEqual(reply.data?.count, 1, "result 不带别的字段")
            XCTAssertEqual(reply.data?["opened"] as? Bool, opened)
        }
        XCTAssertEqual(service.opens, 2)
        XCTAssertEqual(host.inFlightCount, 0)
    }

    func testParamsFollowContract() async throws {
        let host = makeHost()
        let invalid: [[String: Any]] = [
            [:], ["entry": ""], ["entry": String(repeating: "a", count: 65)],
            ["entry": "Help", "url": "https://other.example.test"], ["entry": "Help", "context": "text"],
        ]
        for (index, params) in invalid.enumerated() {
            XCTAssertEqual(try call(host, id: "bad-\(index)", params: params).code, 90002, "\(params)")
        }
        XCTAssertEqual(service.opens, 0)
        let longest = try call(host, id: "ok", params: [
            "entry": String(repeating: "a", count: 64), "context": ["order": "o-1"],
        ])
        await settled(longest)
        XCTAssertEqual(longest.code, 0)
    }

    func testSubframeAndHostWithoutServiceDoNotOpen() async throws {
        XCTAssertEqual(try call(makeHost(), id: "frame", mainFrame: false).code, 90403)
        let plain = try call(makeHost(services: CsPlainServices()), id: "plain")
        await settled(plain)
        XCTAssertEqual(plain.code, 90001, "没接客服入口的宿主如实回不支持")
        XCTAssertEqual(service.opens, 0)
    }

    // MARK: - 重入

    func testSecondCallWhileOpeningIsNotOpenedAgain() async throws {
        let gate = Gate()
        service.gate = gate
        let host = makeHost()
        let first = try call(host, id: "one")
        await waitFor("第一次没有进入客服入口") { service.opens == 1 }
        let second = try call(host, id: "two")
        await settled(second)
        XCTAssertNotEqual(second.code, 0, "没有真的打开，不能报成功")
        XCTAssertEqual(service.opens, 1)
        XCTAssertTrue(first.values.isEmpty, "后来的点击不影响第一次")
        gate.open()
        await settled(first)
        XCTAssertEqual(first.data?["opened"] as? Bool, true)
        let third = try call(host, id: "three")
        await settled(third)
        XCTAssertEqual(third.code, 0, "结束后可以再点")
        XCTAssertEqual(service.opens, 2)
    }

    // MARK: - 只读模式（强更未知、低于最低版本）与等待

    func testUnknownOrBelowMinimumDoesNotOpenOrReplay() async throws {
        for update in [BridgeUpdateState.unknown, BridgeUpdateState.below] {
            state = Self.caller(update: update)
            let host = makeHost(awaitUpdate: { update })
            let reply = try call(host, id: update)
            await settled(reply)
            XCTAssertEqual(reply.code, 90500, update)
            state = Self.caller()
            await settle()
            XCTAssertEqual(service.opens, 0, "\(update)：恢复后不补开")
        }
    }

    func testOpensOnlyAfterUpdateCheckPasses() async throws {
        let gate = Gate()
        state = Self.caller(update: BridgeUpdateState.checking)
        let host = makeHost(awaitUpdate: {
            await gate.wait()
            return BridgeUpdateState.supported
        })
        let reply = try call(host, id: "wait")
        await settle()
        XCTAssertEqual(service.opens, 0, "检查中不先跳走")
        state = Self.caller()
        gate.open()
        await settled(reply)
        XCTAssertEqual(reply.code, 0)
        XCTAssertEqual(service.opens, 1)
    }

    func testPageLeftOrMethodDisabledDuringUpdateCheckNeverOpens() async throws {
        for disables in [false, true] {
            let gate = Gate()
            state = Self.caller(update: BridgeUpdateState.checking)
            disabled = []
            let host = makeHost(awaitUpdate: {
                await gate.wait()
                return BridgeUpdateState.supported
            })
            let reply = try call(host, id: "wait")
            await settle()
            if disables {
                disabled = ["cs.open"]
            } else {
                host.invalidate()
            }
            state = Self.caller()
            gate.open()
            await settled(reply)
            XCTAssertEqual(reply.code, disables ? 90403 : 90500)
            if disables {
                XCTAssertEqual(reply.data?["reason"] as? String, "method_disabled")
            }
            XCTAssertEqual(service.opens, 0, "disables=\(disables)")
        }
    }

    // MARK: - 失效：客服入口拿到的 isCurrent 要跟着变，否则迟到的失败会弹在别的页面上

    func testOwnershipChangeInvalidatesTheOpenAttempt() async throws {
        let changes: [(String, BridgeCallerState)] = [
            ("换账号", Self.caller(account: "u2#2")),
            ("退出登录", Self.caller(account: nil)),
            ("撤回同意", Self.caller(privacy: BridgePrivacy.basicMode, account: nil)),
        ]
        for (label, next) in changes {
            let gate = Gate()
            service.gate = gate
            service.check = nil
            state = Self.caller()
            let reply = try call(makeHost(), id: "own")
            await waitFor("\(label)：没有进入客服入口") { service.check != nil }
            XCTAssertEqual(service.check?(), true, label)
            state = next
            XCTAssertEqual(service.check?(), false, label)
            gate.open()
            await settled(reply)
            XCTAssertEqual(reply.code, 90500, label)
        }
    }

    func testInvalidateSettlesOnceAndInvalidatesTheAttempt() async throws {
        let gate = Gate()
        service.gate = gate
        let host = makeHost()
        let reply = try call(host, id: "nav")
        await waitFor("没有进入客服入口") { service.check != nil }
        host.invalidate()
        XCTAssertEqual(reply.code, 90500)
        XCTAssertEqual(service.check?(), false)
        gate.open()
        await settled(reply)
    }

    func testTimeoutUsesContractDeadlineAndAllowsRetry() async throws {
        let gate = Gate()
        service.gate = gate
        let host = makeHost()
        let deadlines = ManualDeadlines()
        host.deadlineTimer = deadlines.timer
        let reply = try call(host, id: "slow")
        await waitFor("没有进入客服入口并登记截止时间") { service.check != nil && !deadlines.armed.isEmpty }
        XCTAssertEqual(contractTimeout("cs.open"), 10000)
        XCTAssertEqual(deadlines.armed, [contractTimeout("cs.open")])
        deadlines.fireAll()
        await waitFor("到期没有结算") { reply.code != nil }
        XCTAssertEqual(reply.code, 90003)
        XCTAssertEqual(service.check?(), false, "超时后迟到的失败不再弹提示")
        gate.open()
        await settled(reply)

        host.deadlineTimer = ManualDeadlines().timer
        let retry = try call(host, id: "retry")
        await settled(retry)
        XCTAssertEqual(retry.code, 0, "超时不锁死入口")
    }
}

@MainActor
private final class CsReply {
    var values: [String?] = []

    private var body: [String: Any]? {
        guard let last = values.last, let text = last else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    var code: Int? {
        body?["code"] as? Int
    }

    var data: [String: Any]? {
        body?["data"] as? [String: Any]
    }
}

@MainActor
private final class CsUI: BridgeUI {
    func toast(text _: String, long _: Bool) {}
    func showLoading(text _: String?) {}
    func hideLoading() {}
    func setNavBar(_: BridgeNavBar) -> Bool {
        true
    }

    func close() {}
}

/// 没接客服入口的宿主能力。
@MainActor
private class CsPlainServices: BridgeServices {
    func env() -> [String: Any] {
        [:]
    }

    func config(keys _: [String]) -> BridgeOutcome {
        .ok()
    }

    func user(validity _: BridgeCallValidity) async -> BridgeOutcome {
        .ok()
    }

    func h5Token(readOnly _: Bool, validity _: BridgeCallValidity) async -> BridgeOutcome {
        .ok()
    }

    func login() async -> BridgeOutcome {
        .ok()
    }

    func signedRequest(
        method _: String, path _: String, bodyJson _: String?, validity _: BridgeCallValidity
    ) async -> BridgeOutcome {
        .ok()
    }

    func navOpen(route _: String, paramsJson _: String, readOnlyPagesOnly _: Bool) async -> BridgeOutcome {
        .ok()
    }

    func clipboardWrite(text _: String) -> BridgeOutcome {
        .ok()
    }

    func clipboardRead() async -> BridgeOutcome {
        .ok()
    }

    func setClipboardAutoDetect(enabled _: Bool) -> BridgeOutcome {
        .ok()
    }

    func pushStatus() async -> BridgeOutcome {
        .ok()
    }

    func requestPermission(type _: String, isStillValid _: @escaping @MainActor () -> Bool) async -> BridgeOutcome {
        .ok()
    }

    func track(name _: String) -> BridgeOutcome {
        .ok()
    }

    func reportRejected(method _: String, code _: Int) {}
}

/// 接了客服入口：记次数与拿到的 isCurrent，结果可挂住。
@MainActor
private final class CsServices: CsPlainServices, CustomerServiceOpening {
    var result: Bool? = true
    var gate: Gate?
    private(set) var opens = 0
    var check: (@MainActor () -> Bool)?

    func prepareCustomerService(origin _: String, ui _: any BridgeUI) -> BridgeCustomerServiceCall? {
        { @MainActor [weak self] isCurrent in
            guard let self else { return nil }
            opens += 1
            check = isCurrent
            await gate?.wait()
            return result
        }
    }
}
