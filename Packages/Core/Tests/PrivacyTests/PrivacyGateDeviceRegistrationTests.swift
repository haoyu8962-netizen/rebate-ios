import Foundation
import XCTest
@testable import Privacy

/// APP-03b：PrivacyGate.onConsented 的设备注册步骤是异步的（DeviceRegistry），失败沿用闸门已有的 1s、2s、4s…退避。
final class PrivacyGateDeviceRegistrationTests: XCTestCase {
    private final class Scheduler: RetryScheduler {
        var jobs: [(Int64, () -> Void)] = []

        func schedule(delayMillis: Int64, action: @escaping () -> Void) {
            jobs.append((delayMillis, action))
        }

        func runNext() {
            guard !jobs.isEmpty else {
                return
            }
            jobs.removeFirst().1()
        }
    }

    private func consentedGate() -> (PrivacyGate, Scheduler) {
        let store = MemoryPrivacyStore()
        store.decisionRaw = "consented"
        store.consentedVersion = "1"
        let gate = PrivacyGate(store: store, clock: { 0 }, bundledPolicyVersion: "1")
        let scheduler = Scheduler()
        gate.retryScheduler = scheduler
        gate.withdrawalCleanup = { store.clearWithdrawalPending() }
        return (gate, scheduler)
    }

    func testAsyncDeviceStepRetriesWithBackoffUntilSuccessFirstInOrder() {
        let (gate, scheduler) = consentedGate()
        var order: [String] = []
        var completions: [(Bool) -> Void] = []
        gate.registerDeviceRegistration { done in
            order.append("device")
            completions.append(done)
        }
        gate.registerInitStep(name: PrivacyInitStep.push) { order.append("push") }

        gate.onConsented(now: 0)
        XCTAssertEqual(order, ["device", "push"], "设备注册是第一步，异步进行中不阻塞其余步骤")

        completions.removeFirst()(false)
        XCTAssertEqual(scheduler.jobs.map(\.0), [1000])
        scheduler.runNext()
        completions.removeFirst()(false)
        XCTAssertEqual(scheduler.jobs.map(\.0), [2000])
        scheduler.runNext()
        completions.removeFirst()(true)
        XCTAssertTrue(scheduler.jobs.isEmpty, "成功即停")
        XCTAssertEqual(order.filter { $0 == "device" }.count, 3)
    }

    func testWithdrawalDropsLateFailureAndRestartBeginsNewChain() {
        let (gate, scheduler) = consentedGate()
        var completions: [(Bool) -> Void] = []
        gate.registerDeviceRegistration { completions.append($0) }
        gate.onConsented(now: 0)

        gate.withdraw(now: 1)
        completions.removeFirst()(false)
        XCTAssertTrue(scheduler.jobs.isEmpty, "撤回后旧周期的失败不再排重试")
        gate.restartDeviceRegistration()
        XCTAssertTrue(completions.isEmpty, "基本模式下不重新注册")
    }

    func testRestartAfterEnvironmentSwitchCancelsOldBackoffChain() {
        let (gate, scheduler) = consentedGate()
        var completions: [(Bool) -> Void] = []
        gate.registerDeviceRegistration { completions.append($0) }
        gate.onConsented(now: 0)
        completions.removeFirst()(false)
        XCTAssertEqual(scheduler.jobs.count, 1)

        gate.restartDeviceRegistration()
        XCTAssertEqual(completions.count, 1, "立即从第 1 次重新开始")
        scheduler.runNext()
        XCTAssertEqual(completions.count, 1, "旧退避链作废")
        completions.removeFirst()(false)
        XCTAssertEqual(scheduler.jobs.map(\.0), [1000])
    }
}

/// BR-ID-11（负责人 2026-12-23 确认）：退避等待期间，网络恢复、点登录 / 获取验证码各可提前补一次；同一时刻只有一次在进行，
/// 失败后仍按原来的时刻与间隔继续。
final class PrivacyGateEarlyRetryTests: XCTestCase {
    private final class Scheduler: RetryScheduler {
        var delays: [Int64] = []
        var timers: [() -> Void] = []

        func schedule(delayMillis: Int64, action: @escaping () -> Void) {
            delays.append(delayMillis)
            timers.append(action)
        }

        /// 最早排的那个定时器到点。
        func fireNext() {
            timers.removeFirst()()
        }
    }

    private final class Recovery: NetworkRecoveryMonitoring {
        var starts = 0
        var stops = 0
        var onRecovered: (() -> Void)?

        func start(onRecovered: @escaping () -> Void) {
            starts += 1
            self.onRecovered = onRecovered
        }

        func stop() {
            stops += 1
            onRecovered = nil
        }
    }

    private let scheduler = Scheduler()
    private let recovery = Recovery()
    /// 每次注册的回调，由测试决定何时、以什么结果回来。
    private var attempts: [(Bool) -> Void] = []

    private func makeGate() -> PrivacyGate {
        let store = MemoryPrivacyStore()
        let gate = PrivacyGate(store: store, clock: { 0 }, bundledPolicyVersion: "1")
        gate.retryScheduler = scheduler
        gate.networkRecovery = recovery
        gate.withdrawalCleanup = { store.clearWithdrawalPending() }
        gate.registerDeviceRegistration { [unowned self] in attempts.append($0) }
        return gate
    }

    private func consent(_ gate: PrivacyGate) {
        gate.coldStart(now: 0)
        gate.requestFullFunction(now: 0)
        gate.agree(now: 0)
        gate.onConsented(now: 0)
    }

    /// 断网首次打开并同意：第一次注册失败，正在等第一段退避（1 秒）。
    private func offlineFirstLaunch() -> PrivacyGate {
        let gate = makeGate()
        consent(gate)
        attempts[0](false)
        XCTAssertEqual(attempts.count, 1)
        XCTAssertEqual(scheduler.delays, [1000])
        return gate
    }

    func testNetworkRecoveryAfterOfflineFirstLaunchRegistersAtOnce() {
        let gate = offlineFirstLaunch()

        recovery.onRecovered?()
        XCTAssertEqual(attempts.count, 2, "不等退避到点，立即补一次")
        attempts[1](true)

        scheduler.fireNext()
        recovery.onRecovered?()
        gate.retryDeviceRegistrationEarly(.loginTap)
        XCTAssertEqual(attempts.count, 2, "已注册：原定时间到、再恢复网络、再点登录都不再发")
        XCTAssertEqual(scheduler.delays, [1000])
    }

    func testRepeatedLoginTapsSendOneRequestAndEachTriggerCountsOncePerWait() {
        let gate = offlineFirstLaunch()

        for _ in 0..<5 {
            gate.retryDeviceRegistrationEarly(.loginTap)
        }
        recovery.onRecovered?()
        XCTAssertEqual(attempts.count, 2, "同一时刻只有一个注册请求")

        attempts[1](false)
        XCTAssertEqual(attempts.count, 2, "进行中来的时机忽略，不排队")
        for _ in 0..<5 {
            gate.retryDeviceRegistrationEarly(.loginTap)
        }
        XCTAssertEqual(attempts.count, 2, "这段等待里点登录已经用过")
        recovery.onRecovered?()
        XCTAssertEqual(attempts.count, 3, "网络恢复还没用过，进行中被忽略的那次不算")
        attempts[2](false)
        recovery.onRecovered?()
        XCTAssertEqual(attempts.count, 3)
    }

    func testFailedEarlyRetryKeepsTheOriginalSchedule() {
        let gate = offlineFirstLaunch()
        gate.retryDeviceRegistrationEarly(.loginTap)
        attempts[1](false)
        XCTAssertEqual(scheduler.delays, [1000], "原定时器不动：不重新排、不从头算")

        scheduler.fireNext()
        XCTAssertEqual(attempts.count, 3, "仍在原定时刻再试")
        attempts[2](false)
        XCTAssertEqual(scheduler.delays, [1000, 2000], "间隔照原来的档位")

        gate.retryDeviceRegistrationEarly(.loginTap)
        XCTAssertEqual(attempts.count, 4, "下一段等待重新算次数")
    }

    func testTimerDueDuringEarlyRetryWaitsForItsResult() {
        let gate = offlineFirstLaunch()
        gate.retryDeviceRegistrationEarly(.networkRecovered)
        scheduler.fireNext()
        XCTAssertEqual(attempts.count, 2, "补的那次还没结果：原定时间到了也不另发")

        attempts[1](false)
        XCTAssertEqual(scheduler.delays, [1000, 2000], "失败就进入下一档等待")
        XCTAssertEqual(attempts.count, 2)
        gate.retryDeviceRegistrationEarly(.networkRecovered)
        XCTAssertEqual(attempts.count, 3, "下一档是新的一段等待")
    }

    func testTimerDueDuringEarlyRetryThatSucceedsEndsTheWait() {
        let gate = offlineFirstLaunch()
        recovery.onRecovered?()
        scheduler.fireNext()
        attempts[1](true)
        gate.retryDeviceRegistrationEarly(.loginTap)
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(scheduler.delays, [1000])
    }

    func testNoEarlyRetryBeforeConsentWhileRegisteringOrWhenRateLimited() {
        let gate = makeGate()
        gate.coldStart(now: 0)
        gate.retryDeviceRegistrationEarly(.loginTap)
        XCTAssertTrue(attempts.isEmpty, "还没同意")

        consent(gate)
        gate.retryDeviceRegistrationEarly(.networkRecovered)
        XCTAssertEqual(attempts.count, 1, "第一次还在进行")

        var held = true
        gate.deviceRetryHeld = { held }
        attempts[0](false)
        for trigger in DeviceRetryTrigger.allCases {
            gate.retryDeviceRegistrationEarly(trigger)
        }
        XCTAssertEqual(attempts.count, 1, "上一次是 42901：照原退避等")
        XCTAssertEqual(scheduler.delays, [1000])

        held = false
        gate.retryDeviceRegistrationEarly(.loginTap)
        XCTAssertEqual(attempts.count, 2, "被限流挡下的那次不占名额")
    }

    func testMonitoringStartsAtTheFirstWaitAndStopsOnWithdrawal() {
        let gate = makeGate()
        gate.coldStart(now: 0)
        XCTAssertEqual(recovery.starts, 0, "同意前不监听")
        consent(gate)
        XCTAssertEqual(recovery.starts, 0, "第一次注册还没失败")
        attempts[0](false)
        XCTAssertEqual(recovery.starts, 1)
        XCTAssertEqual(recovery.stops, 0)

        recovery.onRecovered?()
        gate.withdraw(now: 1)
        XCTAssertEqual(recovery.stops, 1)
        XCTAssertNil(recovery.onRecovered)

        // 撤回后：晚到的失败、旧定时器、两种时机都不再注册，也不再开始监听
        attempts[1](false)
        scheduler.fireNext()
        for trigger in DeviceRetryTrigger.allCases {
            gate.retryDeviceRegistrationEarly(trigger)
        }
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(recovery.starts, 1)
        XCTAssertEqual(scheduler.delays, [1000])

        consent(gate)
        XCTAssertEqual(attempts.count, 3, "再次同意是新的一轮")
        attempts[2](false)
        XCTAssertEqual(recovery.starts, 2)
        XCTAssertEqual(scheduler.delays, [1000, 1000])
    }

    func testSuccessfulFirstRegistrationNeverStartsMonitoring() {
        let gate = makeGate()
        consent(gate)
        attempts[0](true)
        XCTAssertEqual(recovery.starts, 0)
    }

    func testRestartDropsTheWaitAndTheLateEarlyResult() {
        let gate = offlineFirstLaunch()
        gate.retryDeviceRegistrationEarly(.loginTap)
        gate.restartDeviceRegistration()
        XCTAssertEqual(attempts.count, 3, "切换环境：从第 1 次重新开始")
        attempts[1](false)
        scheduler.fireNext()
        XCTAssertEqual(attempts.count, 3, "旧等待的结果与定时器作废")
        XCTAssertEqual(scheduler.delays, [1000])
        attempts[2](false)
        XCTAssertEqual(scheduler.delays, [1000, 1000])
    }

    // MARK: - 网络恢复的判断

    func testOnlyUnavailableToAvailableCountsAsRecovery() {
        var recovered = 0
        let online = NetworkRecoveryTransition { recovered += 1 }
        online.update(available: true)
        online.update(available: true)
        XCTAssertEqual(recovered, 0, "已联网时的首次回调、换了一个可用网络都不算恢复")
        online.update(available: false)
        online.update(available: false)
        XCTAssertEqual(recovered, 0)
        online.update(available: true)
        XCTAssertEqual(recovered, 1)

        let offline = NetworkRecoveryTransition { recovered += 1 }
        offline.update(available: false)
        offline.update(available: true)
        XCTAssertEqual(recovered, 2, "断网时开始监听，之后恢复")
        offline.update(available: false)
        offline.cancel()
        offline.update(available: true)
        XCTAssertEqual(recovered, 2, "停止后，已经排着的回调不再通知")
    }

    func testSystemMonitorCanStopAndStartAgain() {
        let monitor = NetworkRecoveryMonitor()
        monitor.stop()
        monitor.start {}
        monitor.start {}
        monitor.stop()
        monitor.stop()
        monitor.start {}
        monitor.stop()
    }
}
