import CouliNetwork
import Foundation
@testable import Login
import Router
import Session
import XCTest

/// 登录没成功时放回待绑定码（BR-INV-04 细则「游客的待绑定码」，负责人 2026-12-23；AC-S1-182 ⑪）：只有请求从没发出、验证码错误
/// 或过期两种放回；结果未知、其他错误码，以及在途期间换码、移除、清除、退出登录的都不放回。
extension PendingInviteApp17cTests {
    // MARK: - 放回

    /// AC-S1-182 ⑪：验证码错误（20002）/ 过期（20003）→ 码还在、小字行还在；下一次登录带同一个码，成功后清除。
    func testRejectedCodePutsInviteBackAndNextLoginCarriesIt() async {
        for (rejected, state) in [(20002, "code_error"), (20003, "code_expired")] {
            install([failReply(rejected), okReply(loginData(scope: "full", isNew: true, invite: bind("bound")))])
            let (env, pending) = harness()
            pending.set(codeK)
            let wrong = await submit(env)
            XCTAssertEqual(wrong.stateRaw, state)
            XCTAssertEqual(body(0)["invite_code"] as? String, codeK, "\(rejected)：已随请求带上")
            XCTAssertEqual(pending.peek(), codeK, "\(rejected)：放回")
            XCTAssertEqual(model(env).pendingInviteRow?.code, codeK, "\(rejected)：小字行还在")
            let right = await submit(env)
            XCTAssertEqual(right.inviteResult, "bound")
            XCTAssertEqual(body(1)["invite_code"] as? String, codeK, "\(rejected)：下一次带同一个码")
            XCTAssertNil(pending.peek(), "\(rejected)：成功后清除")
            _ = await submit(env)
            XCTAssertNil(body(2)["invite_code"], "\(rejected)：之后不再带")
        }
    }

    /// 设备还没注册，请求在本机被拦下、从没发出 → 放回；设备就绪后的登录照常带上。
    func testLoginBlockedLocallyPutsInviteBack() async {
        install([])
        let device = SwitchableDevice()
        let env = LoginHarness(device: device)
        let pending = attachPending(to: env)
        let blocked = await submit(env)
        XCTAssertEqual(blocked.stateRaw, "service_error")
        XCTAssertTrue(loginRequests.isEmpty, "没有发出")
        XCTAssertEqual(pending.peek(), codeK, "放回")
        device.ready.value = true
        _ = await submit(env)
        XCTAssertEqual(loginRequests.count, 1)
        XCTAssertEqual(body(0)["invite_code"] as? String, codeK)
        XCTAssertNil(pending.peek())
    }

    /// 首次请求收到 10402、重新注册后重放，最后回验证码错误：两次带同一个码，结束后放回。
    func testRejectedCodeAfterDeviceReplayPutsInviteBack() async {
        install([failReply(10402), failReply(20002)])
        let env = LoginHarness(reRegister: { true })
        let pending = attachPending(to: env)
        let outcome = await submit(env)
        XCTAssertEqual(outcome.stateRaw, "code_error")
        XCTAssertEqual(loginRequests.count, 2)
        XCTAssertEqual(body(0)["invite_code"] as? String, codeK)
        XCTAssertEqual(body(1)["invite_code"] as? String, codeK, "重放沿用同一请求体")
        XCTAssertEqual(pending.peek(), codeK)
    }

    // MARK: - 不放回

    /// 其他错误码：不放回，重试不再带。
    func testOtherErrorCodesDoNotPutInviteBack() async {
        for other in [20001, 10007, 42901, 44001, 50000] {
            install([failReply(other)])
            let (env, pending) = harness()
            pending.set(codeK)
            let outcome = await submit(env)
            XCTAssertNotEqual(outcome.stateRaw, LoginOutcome.loggedIn, "\(other)")
            XCTAssertEqual(loginRequests.count, 1, "\(other)")
            XCTAssertEqual(body(0)["invite_code"] as? String, codeK, "\(other)")
            XCTAssertNil(pending.peek(), "\(other)：不放回")
        }
    }

    /// 请求已发出、还没有结果就离开登录页：结果未知，不放回。
    func testLeavingAfterSendingDoesNotPutInviteBack() async {
        install([.hold("first")])
        let (env, pending) = harness()
        pending.set(codeK)
        let task = Task { await self.submit(env) }
        await waitUntil { LoginStubProtocol.isHeld("first") }
        env.service.invalidateAttempt()
        let outcome = await task.value
        XCTAssertEqual(outcome.stateRaw, LoginOutcome.stale)
        XCTAssertNil(pending.peek())
    }

    /// 发出过一次、收到 10402，重新注册期间离开登录页：网络层按「本地拒绝」结束，但请求确实发出过，不放回。
    func testLocalRejectAfterSendingDoesNotPutInviteBack() async {
        install([failReply(10402)])
        let gate = PauseGate()
        let env = LoginHarness(reRegister: {
            await gate.pause()
            return true
        })
        let pending = attachPending(to: env)
        let task = Task { await self.submit(env) }
        await waitUntil { gate.arrived }
        env.service.invalidateAttempt()
        gate.open()
        let outcome = await task.value
        XCTAssertEqual(outcome.stateRaw, LoginOutcome.stale)
        XCTAssertEqual(loginRequests.count, 1, "发出过一次，没有重放")
        XCTAssertEqual(body(0)["invite_code"] as? String, codeK)
        XCTAssertNil(pending.peek())
    }

    /// 请求还没发出就离开登录页 → 放回；但在这期间又确认了新码、点了移除、清除（撤回同意 / 切换环境）或退出登录的，旧码不回来。
    func testUserActionsWhileInFlightCancelPutBack() async {
        let cases = [
            InFlightCase("只是离开", expected: codeK) { _, _ in },
            InFlightCase("确认了新码", expected: codeP) { [self] _, pending in _ = guestLink(codeP, into: pending) },
            InFlightCase("点了移除", expected: nil) { [self] env, _ in model(env).removePendingInvite() },
            InFlightCase("清除", expected: nil) { _, pending in pending.clear() },
            InFlightCase("退出登录", expected: nil) { env, _ in _ = await env.service.logout() },
        ]
        for item in cases {
            let label = item.label
            install([])
            let gate = PauseGate()
            let env = LoginHarness(beforeSend: { await gate.pause() })
            let pending = attachPending(to: env)
            let task = Task { await self.submit(env) }
            await waitUntil { gate.arrived }
            XCTAssertNil(pending.peek(), "\(label)：已被在途请求带走")
            await item.act(env, pending)
            env.service.invalidateAttempt()
            gate.open()
            let outcome = await task.value
            XCTAssertEqual(outcome.stateRaw, LoginOutcome.stale, label)
            XCTAssertTrue(loginRequests.isEmpty, "\(label)：没有发出")
            XCTAssertEqual(pending.peek(), item.expected, label)
        }
    }

    private func attachPending(to env: LoginHarness) -> PendingInviteCode {
        let pending = PendingInviteCode()
        pending.set(codeK)
        env.service.pendingInvite = pending
        return pending
    }
}

/// 请求在途时用户做的一件事，以及请求结束后应当留下的码。
@MainActor
private struct InFlightCase {
    let label: String
    let expected: String?
    let act: (LoginHarness, PendingInviteCode) async -> Void

    init(_ label: String, expected: String?, act: @escaping (LoginHarness, PendingInviteCode) async -> Void) {
        self.label = label
        self.expected = expected
        self.act = act
    }
}

/// 一开始还没注册、之后就绪的设备凭据。
private struct SwitchableDevice: DeviceCredentials {
    let ready = MutableBox(false)

    var deviceId: String? {
        ready.value ? "dev-1" : nil
    }

    var installSecret: String? {
        ready.value ? "placeholder" : nil
    }
}

/// 请求路上的可控停顿：走到这里先报到（`arrived`），测试 `open()` 之后才继续；打开后不再停。不受任务取消影响。
private final class PauseGate: @unchecked Sendable {
    private let waiting = MutableBox(false)
    private let opened = MutableBox(false)
    private let proceed = DispatchSemaphore(value: 0)

    var arrived: Bool {
        waiting.value
    }

    func pause() async {
        guard !opened.value else { return }
        waiting.value = true
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { [proceed] in
                proceed.wait()
                continuation.resume()
            }
        }
    }

    func open() {
        opened.value = true
        proceed.signal()
    }
}
