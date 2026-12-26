import Foundation

/// 退避等待期间可以提前补一次设备注册的时机（BR-ID-11，负责人 2026-12-23 确认）。
public enum DeviceRetryTrigger: Sendable, CaseIterable {
    /// 网络从不可用变为可用。
    case networkRecovered
    /// 用户点登录或获取验证码，请求因设备还没注册而发不出去。
    case loginTap
}

/// 设备注册失败后的一段退避等待。撤回同意、重新开始注册、进入下一次尝试时闸门换掉它，旧对象的定时器与晚到结果随之作废。
final class DeviceRetryWait {
    /// 第几次失败之后的等待。
    let attempt: Int
    /// 属于哪一个同意周期。
    let cycle: UInt64
    /// 这段等待里已经用过的时机（各最多一次）。
    var used: Set<DeviceRetryTrigger> = []
    /// 提前补的那次还没有结果。
    var earlyRunning = false
    /// 提前补的那次没有结果时，原定时间已到。
    var elapsed = false

    init(attempt: Int, cycle: UInt64) {
        self.attempt = attempt
        self.cycle = cycle
    }
}

public extension PrivacyGate {
    /// 退避等待期间提前补一次设备注册（BR-ID-11）：每段等待里每种时机最多一次，同一时刻只有一次在进行；失败后仍在原定时刻再试，间隔不
    /// 从头算。没有在等（还没同意、已撤回、已注册、正在注册）或被限流（`deviceRetryHeld`）时什么都不做，也不占这段等待的名额。
    /// 被 20001 拒收的标识由 DeviceRegistry 拦住，不会再发。在主线程调用。
    func retryDeviceRegistrationEarly(_ trigger: DeviceRetryTrigger) {
        guard effectiveDecision == .consented, let wait = deviceWait, !wait.earlyRunning, !deviceRetryHeld(),
              wait.used.insert(trigger).inserted
        else {
            return
        }
        wait.earlyRunning = true
        runDeviceStep { [weak self] succeeded in
            self?.earlyRetryFinished(wait, succeeded: succeeded)
        }
    }
}

extension PrivacyGate {
    /// 第 `attempt` 次失败：开始一段退避等待，并开始监听网络恢复（已在监听时不重复）。
    func waitForDeviceRetry(afterFailure attempt: Int, cycle: UInt64) {
        let wait = DeviceRetryWait(attempt: attempt, cycle: cycle)
        deviceWait = wait
        retryScheduler.schedule(delayMillis: Self.retryDelayMillis(afterFailure: attempt)) { [weak self] in
            self?.deviceWaitElapsed(wait)
        }
        networkRecovery?.start { [weak self] in
            self?.retryDeviceRegistrationEarly(.networkRecovered)
        }
    }

    /// 原定时间到。提前补的那次还没结果时不另发，等它的结果。
    private func deviceWaitElapsed(_ wait: DeviceRetryWait) {
        guard deviceWait === wait else { return }
        guard !wait.earlyRunning else {
            wait.elapsed = true
            return
        }
        deviceWait = nil
        attemptDeviceRegister(attempt: wait.attempt + 1, cycle: wait.cycle)
    }

    /// 提前补的那次有结果：成功就不再等；失败时原定时间没到就接着等，已到就当作原定那一次的失败，进入下一档等待。
    private func earlyRetryFinished(_ wait: DeviceRetryWait, succeeded: Bool) {
        guard deviceWait === wait else { return }
        wait.earlyRunning = false
        if succeeded {
            deviceWait = nil
        } else if wait.elapsed {
            waitForDeviceRetry(afterFailure: wait.attempt + 1, cycle: wait.cycle)
        }
    }
}
