@testable import Couli
import Foundation
import Privacy
import Push
import XCTest

/// 不链接、不启动厂商 SDK，不触达设备或真实推送服务。
@MainActor
private final class PushDouble: PushRegistrationDriver {
    var preparation: (@MainActor (Bool) -> Void)?
    var changed: (@MainActor () -> Void)?
    var registrations: [Data] = []
    var callbacks: [@MainActor (String?) -> Void] = []
    var stopped = 0
    var starts = 0

    func prepare(_ completion: @escaping @MainActor (Bool) -> Void) {
        preparation = completion
    }

    func listen(_ changed: @escaping @MainActor () -> Void) {
        starts += 1
        self.changed = changed
    }

    func register(_ token: Data) {
        registrations.append(token)
    }

    func registrationID(_ completion: @escaping @MainActor (String?) -> Void) {
        callbacks.append(completion)
    }

    func disconnect() {
        stopped += 1
    }
}

@MainActor
private final class PushHarness {
    let store = MemoryPrivacyStore()
    let gate: PrivacyGate
    var drivers: [PushDouble] = []
    var permission = true
    var configured = true
    var checks = 0
    var attempts = 0
    var check: (@MainActor () async -> Bool)?
    private let timeout: Duration

    lazy var source = build()

    private func build() -> StagedPushSource {
        StagedPushSource(timeout: timeout, authorized: { [weak self] in
            guard let self else { return false }
            checks += 1
            if let check {
                return await check()
            }
            return permission
        }, makeDriver: { [weak self] _ in
            guard let self else { return nil }
            attempts += 1
            guard configured else { return nil }
            let driver = PushDouble()
            drivers.append(driver)
            return driver
        })
    }

    init(timeout: Duration = .seconds(20)) {
        gate = PrivacyGate(store: store, clock: { 1 }, bundledPolicyVersion: "1")
        self.timeout = timeout
        source.bind(to: gate)
        gate.registerInitStep(name: PrivacyInitStep.push) { [weak source] in
            MainActor.assumeIsolated { source?.start() }
        }
        gate.withdrawalCleanup = { [weak source] in
            MainActor.assumeIsolated { source?.stop() }
        }
        gate.coldStart(now: 1)
    }

    func agree() {
        gate.requestFullFunction(now: 1)
        gate.agree(now: 1)
        gate.onConsented(now: 1)
    }
}

@MainActor
final class MobPushSourceTests: MeTestCase {
    private func driver(_ harness: PushHarness, index: Int = 0) async throws -> PushDouble {
        await waitUntil("没有进入准备阶段") { harness.drivers.count > index }
        return try XCTUnwrap(harness.drivers.dropFirst(index).first)
    }

    func testNoImplicitActivationFromBasicModeOrCallbacks() async throws {
        let harness = PushHarness()
        harness.gate.disagree(now: 1)
        harness.gate.stillDisagree(now: 1)
        harness.source.start()
        harness.gate.onConsented(now: 1)
        harness.source.refresh()
        harness.source.registered(Data([1]))
        await settle()
        XCTAssertEqual(harness.checks, 0)
        XCTAssertEqual(harness.attempts, 0)
        XCTAssertNil(harness.source.current())
        harness.agree()
        harness.source.start()
        let fake = try await driver(harness)
        XCTAssertEqual(harness.drivers.count, 1)
        XCTAssertEqual(fake.starts, 0)
    }

    func testWaitForNotificationPermissionAndConfiguration() async throws {
        let harness = PushHarness()
        harness.permission = false
        harness.agree()
        await waitUntil("没有查授权") { harness.checks == 1 }
        XCTAssertEqual(harness.attempts, 0)
        harness.configured = false
        harness.permission = true
        harness.source.refresh()
        await waitUntil("缺少配置") { harness.attempts == 1 }
        XCTAssertTrue(harness.drivers.isEmpty)
        harness.configured = true
        harness.source.refresh()
        let fake = try await driver(harness)
        harness.source.registered(Data([1]))
        XCTAssertTrue(fake.registrations.isEmpty)
        fake.preparation?(false)
        fake.preparation?(true)
        XCTAssertEqual(fake.stopped, 1)
        XCTAssertEqual(fake.starts, 0)
    }

    func testWithdrawalWhileCheckingNeverCreatesSDK() async {
        let harness = PushHarness()
        var result: CheckedContinuation<Bool, Never>?
        harness.check = { await withCheckedContinuation { result = $0 } }
        harness.agree()
        await waitUntil("权限状态未请求") { result != nil }
        harness.gate.withdraw(now: 1)
        result?.resume(returning: true)
        await settle()
        XCTAssertEqual(harness.attempts, 0)
        XCTAssertNil(harness.source.current())
    }

    func testOldAcknowledgementNeverStartsAnotherGeneration() async throws {
        let harness = PushHarness()
        harness.agree()
        let old = try await driver(harness)
        harness.gate.withdraw(now: 1)
        XCTAssertTrue(harness.store.withdrawalCleanupPending)
        harness.agree()
        await settle()
        XCTAssertNil(harness.source.current())
        XCTAssertEqual(harness.drivers.count, 1, "清理没完成时不允许新一轮初始化")
        XCTAssertFalse(harness.gate.allowsPush)
        harness.store.clearWithdrawalPending()
        harness.agree()
        let current = try await driver(harness, index: 1)
        old.preparation?(true)
        current.preparation?(true)
        current.preparation?(true)
        await waitUntil("没有监听") { current.starts == 1 }
        XCTAssertEqual(old.starts, 0)
        XCTAssertEqual(old.stopped, 1)
        XCTAssertEqual(current.starts, 1)
        harness.source.registered(Data())
        XCTAssertTrue(current.registrations.isEmpty)
        harness.source.registrationFailed()
        harness.source.registered(Data([4]))
        XCTAssertTrue(current.registrations.isEmpty)
        XCTAssertEqual(current.stopped, 1)
    }

    func testTimeoutAllowsCleanRecheckAndRejectsOldCompletion() async throws {
        let harness = PushHarness(timeout: .milliseconds(100))
        harness.agree()
        let old = try await driver(harness)
        await waitUntil("隐私回传无应答时应超时") { old.stopped == 1 }
        old.preparation?(true)
        XCTAssertEqual(old.starts, 0)
        harness.source.refresh()
        let next = try await driver(harness, index: 1)
        XCTAssertFalse(old === next)
    }

    func testLatestDeviceAndSingleConsumptionWithNotificationChanges() async throws {
        let harness = PushHarness()
        harness.agree()
        let fake = try await driver(harness)
        var values: [String?] = []
        let unsubscribe = harness.source
            .subscribe { [weak source = harness.source] in values.append(source?.current()) }
        fake.preparation?(true)
        await waitUntil("没有监听") { fake.starts == 1 }
        fake.changed?()
        XCTAssertTrue(fake.callbacks.isEmpty)
        harness.source.registered(Data([1]))
        let old = try XCTUnwrap(fake.callbacks.first)
        harness.source.registered(Data([2]))
        old("stale")
        XCTAssertNil(harness.source.current())
        let callback = try XCTUnwrap(fake.callbacks.last)
        callback("current")
        callback("second")
        XCTAssertEqual(values, ["current"])
        for invalid in [nil, "", " ", String(repeating: "x", count: 4097), "two words", "one\n", "\u{0}"] {
            fake.changed?()
            fake.callbacks.last?(invalid)
        }
        fake.changed?()
        fake.callbacks.last?("current")
        XCTAssertEqual(values, ["current"])
        harness.source.registered(Data([2]))
        fake.callbacks.last?("current")
        XCTAssertEqual(values, ["current"], "重复收到同一个 APNs 回调不能重复上报")
        fake.changed?()
        fake.callbacks.last?("rotated")
        XCTAssertEqual(values, ["current", "rotated"])
        unsubscribe()
        fake.changed?()
        let late = try XCTUnwrap(fake.callbacks.last)
        harness.permission = false
        harness.source.refresh()
        await waitUntil("系统撤回未停止") { fake.stopped == 1 }
        late("ignored")
        fake.changed?()
        XCTAssertNil(harness.source.current())
        XCTAssertEqual(values, ["current", "rotated"])
    }

    func testSystemPermissionChangedDuringAcknowledgementBlocksRegistration() async throws {
        let harness = PushHarness()
        harness.agree()
        let fake = try await driver(harness)
        harness.permission = false
        fake.preparation?(true)
        await waitUntil("没有二次核对通知授权") { fake.stopped == 1 }
        XCTAssertEqual(harness.checks, 2)
        XCTAssertEqual(fake.starts, 0)
        XCTAssertNil(harness.source.current())
    }

    func testOnlyRegistrationIDReachesRealReportPipeline() async throws {
        let harness = PushHarness()
        let fixture = make(pushToken: nil)
        await waitUntil("版本检查未完成") { fixture.me.updateRaw() == "supported" }
        fixture.me.syncIdentity()
        let reporter = PushTokenReporter(source: harness.source, state: fixture.me, api: fixture.client)
        reporter.coldStart()
        harness.agree()
        let fake = try await driver(harness)
        fake.preparation?(true)
        await waitUntil("没有监听") { fake.starts == 1 }
        harness.source.registered(Data([1, 2, 3]))
        XCTAssertTrue(requests("POST", "/v1/devices/push-token").isEmpty)
        fake.callbacks.last?("example-registration")
        await waitUntil("没有收到上报") { reporter.reportedThisRun }
        let reports = requests("POST", "/v1/devices/push-token")
        XCTAssertEqual(reports.count, 1)
        let request = try XCTUnwrap(reports.first)
        XCTAssertEqual(request.json["provider"] as? String, "mobpush")
        XCTAssertEqual(request.json["token"] as? String, "example-registration")
        XCTAssertEqual(fake.registrations, [Data([1, 2, 3])])
        fake.changed?()
        let callback = try XCTUnwrap(fake.callbacks.last)
        harness.gate.withdraw(now: 5)
        reporter.consentWithdrawn()
        callback("late-registration")
        await settle()
        XCTAssertNil(harness.source.current())
        XCTAssertFalse(reporter.reportedThisRun)
        XCTAssertEqual(requests("POST", "/v1/devices/push-token").count, 1)
        XCTAssertEqual(fake.stopped, 1)
    }
}

extension MobPushSourceTests {
    private func replay(_ old: PushDouble) {
        old.preparation?(true)
        old.changed?()
        for callback in old.callbacks {
            callback("late-registration")
        }
    }

    private func declineRenewal(_ harness: PushHarness, _ old: PushDouble) async {
        let checks = harness.checks
        let starts = old.starts
        let queries = old.callbacks.count
        let devices = old.registrations
        harness.gate.declinedRenewal()
        XCTAssertEqual(harness.gate.state(now: 1).decision, .basicMode)
        XCTAssertFalse(harness.store.withdrawalCleanupPending, "拒绝新版不是撤回同意")
        XCTAssertEqual(old.stopped, 1, "进入基本模式必须立即断开")
        XCTAssertNil(harness.source.current())
        replay(old)
        harness.source.registered(Data([9]))
        harness.source.refresh()
        harness.source.start()
        harness.gate.onConsented(now: 1)
        await settle()
        XCTAssertNil(harness.source.current())
        XCTAssertEqual(harness.checks, checks)
        XCTAssertEqual(harness.drivers.count, 1)
        XCTAssertEqual(old.starts, starts)
        XCTAssertEqual(old.callbacks.count, queries)
        XCTAssertEqual(old.registrations, devices)
        XCTAssertEqual(old.stopped, 1)
    }

    private func assertOnlyNewCycleWorks(_ harness: PushHarness, _ old: PushDouble) async throws {
        let oldStarts = old.starts
        harness.agree()
        XCTAssertNil(harness.source.current(), "再次同意不能恢复旧注册号")
        let next = try await driver(harness, index: 1)
        replay(old)
        await settle()
        XCTAssertEqual(next.starts, 0, "旧周期的准备结果不能启动新周期")
        next.preparation?(true)
        await waitUntil("新周期没有监听") { next.starts == 1 }
        harness.source.registered(Data([2]))
        replay(old)
        XCTAssertNil(harness.source.current())
        let callback = try XCTUnwrap(next.callbacks.last)
        callback("registration-new")
        replay(old)
        XCTAssertEqual(harness.source.current(), "registration-new")
        XCTAssertEqual(next.registrations, [Data([2])])
        XCTAssertEqual(next.stopped, 0)
        XCTAssertEqual(old.starts, oldStarts)
        XCTAssertEqual(old.stopped, 1)
        XCTAssertEqual(harness.drivers.count, 2)
    }

    func testDeclinedRenewalStopsPendingPreparation() async throws {
        let harness = PushHarness()
        harness.agree()
        let old = try await driver(harness)
        await declineRenewal(harness, old)
        try await assertOnlyNewCycleWorks(harness, old)
    }

    func testDeclinedRenewalStopsAfterPreparationSucceeded() async throws {
        let harness = PushHarness()
        harness.agree()
        let old = try await driver(harness)
        var result: CheckedContinuation<Bool, Never>?
        harness.check = { await withCheckedContinuation { result = $0 } }
        old.preparation?(true)
        await waitUntil("没有二次核对通知授权") { result != nil }
        harness.check = nil
        await declineRenewal(harness, old)
        result?.resume(returning: true)
        await settle()
        XCTAssertEqual(old.starts, 0)
        try await assertOnlyNewCycleWorks(harness, old)
    }

    func testDeclinedRenewalClearsObtainedRegistration() async throws {
        let harness = PushHarness()
        harness.agree()
        let old = try await driver(harness)
        var values: [String?] = []
        let unsubscribe = harness.source
            .subscribe { [weak source = harness.source] in values.append(source?.current()) }
        defer { unsubscribe() }
        old.preparation?(true)
        await waitUntil("没有监听") { old.starts == 1 }
        harness.source.registered(Data([1]))
        old.callbacks.last?("registration-old")
        XCTAssertEqual(harness.source.current(), "registration-old")
        old.changed?()
        await declineRenewal(harness, old)
        XCTAssertEqual(values, ["registration-old", nil], "清空注册号要通知订阅者")
        try await assertOnlyNewCycleWorks(harness, old)
        XCTAssertEqual(values, ["registration-old", nil, "registration-new"])
    }
}
