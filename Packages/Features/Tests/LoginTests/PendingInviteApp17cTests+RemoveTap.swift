import CouliNetwork
import Foundation
@testable import Login
import Session
import XCTest

/// 小字行【移除】点的是哪个码，就只作用于哪个码（BR-INV-04 细则「游客的待绑定码」；AC-S1-182 ⑧⑪；G07、G20）。
/// 按生产写法调用：先读到行，再以 `row.code` 调 `removePendingInvite(matching:)`；行读到之后，码可能已被登录请求取走或被新码替换。
extension PendingInviteApp17cTests {
    // MARK: - 码已被登录请求取走

    /// 请求还没发出、码已取走时点了移除，随后离开：请求从没发出，本应放回，但用户已移除，不放回。
    func testRemoveTapAfterConsumeBeforeSendingCancelsPutBack() async throws {
        install([])
        let arrived = MutableBox(false)
        let opened = MutableBox(false)
        let env = LoginHarness(beforeSend: {
            arrived.value = true
            // 独立任务里等，离开页面的取消不会提前放行。
            await Task.detached {
                while !opened.value {
                    try? await Task.sleep(nanoseconds: 5_000_000)
                }
            }.value
        })
        let pending = PendingInviteCode()
        env.service.pendingInvite = pending
        pending.set(codeK)
        let page = model(env)
        let row = try XCTUnwrap(page.pendingInviteRow)

        let task = Task { await self.submit(env) }
        await waitUntil { arrived.value }
        XCTAssertNil(pending.peek(), "前提：已被在途请求取走")
        page.removePendingInvite(matching: row.code)
        env.service.invalidateAttempt()
        opened.value = true
        let outcome = await task.value

        XCTAssertEqual(outcome.stateRaw, LoginOutcome.stale)
        XCTAssertTrue(loginRequests.isEmpty, "前提：没有发出")
        XCTAssertNil(pending.peek(), "点过移除的码不放回")
        XCTAssertNil(page.pendingInviteRow)
    }

    /// 请求已发出、等结果时点了移除，结果是验证码错误：不放回，改对验证码再登录也不带。
    func testRemoveTapWhileWaitingThenRejectedCodeIsNotCarriedAgain() async throws {
        install([.hold("first")])
        let (env, pending) = harness()
        pending.set(codeK)
        let page = model(env)
        let row = try XCTUnwrap(page.pendingInviteRow)

        let task = Task { await self.submit(env) }
        await waitUntil { LoginStubProtocol.isHeld("first") }
        page.removePendingInvite(matching: row.code)
        LoginStubProtocol.release("first", with: failReply(20002))
        let rejected = await task.value

        XCTAssertEqual(rejected.stateRaw, "code_error")
        XCTAssertEqual(body(0)["invite_code"] as? String, codeK, "前提：第一次已带上")
        XCTAssertNil(pending.peek(), "点过移除的码不放回")
        let next = await submit(env)
        XCTAssertEqual(next.stateRaw, LoginOutcome.loggedIn)
        XCTAssertEqual(loginRequests.count, 2)
        XCTAssertNil(body(1)["invite_code"], "下一次登录不带")
    }

    // MARK: - 旧行不影响新码

    /// 旧行的移除落在新码上：新码正显示时不清掉；新码已被请求取走时，也不取消它的放回。
    func testStaleRowRemoveLeavesNewerCodeAlone() throws {
        let (env, pending) = harness()
        let page = model(env)
        pending.set(codeOld)
        let oldRow = try XCTUnwrap(page.pendingInviteRow)

        _ = guestLink(codeP, into: pending)
        page.removePendingInvite(matching: oldRow.code)
        XCTAssertEqual(pending.peek(), codeP, "新码正显示：不动")
        XCTAssertEqual(page.pendingInviteRow?.code, codeP)

        XCTAssertEqual(pending.consumeForRequest(), codeP)
        page.removePendingInvite(matching: oldRow.code)
        pending.settleRequest(putBack: true)
        XCTAssertEqual(pending.peek(), codeP, "新码在途：照常放回")
    }

    // MARK: - 无权移除的页面

    /// 已不是当前页的登录页、受限登录页都不能移除：码正显示时不清掉，被请求取走时也不取消放回。
    func testStaleOrRestrictedPageCannotRemove() {
        for (label, current, restricted) in [("旧页面", false, false), ("受限登录", true, true)] {
            let (env, pending) = harness()
            let config = LoginPageConfig(service: env.service, texts: KeyTexts())
            config.restricted = restricted
            config.isCurrent = { current }
            let page = LoginViewModel(config: config)
            pending.set(codeK)

            page.removePendingInvite(matching: codeK)
            XCTAssertEqual(pending.peek(), codeK, "\(label)：显示中的码不动")

            XCTAssertEqual(pending.consumeForRequest(), codeK, label)
            page.removePendingInvite(matching: codeK)
            pending.settleRequest(putBack: true)
            XCTAssertEqual(pending.peek(), codeK, "\(label)：在途的码照常放回")
        }
    }

    // MARK: - 普通移除

    /// 没有请求在途时，按显示的码移除：行消失，之后登录不带。
    func testMatchingRemoveOfVisibleCodeStillWorks() async throws {
        install([])
        let (env, pending) = harness()
        pending.set(codeK)
        let page = model(env)
        let row = try XCTUnwrap(page.pendingInviteRow)
        page.removePendingInvite(matching: row.code)
        XCTAssertNil(page.pendingInviteRow)
        XCTAssertNil(pending.peek())
        let outcome = await submit(env)
        XCTAssertEqual(outcome.stateRaw, LoginOutcome.loggedIn)
        XCTAssertEqual(loginRequests.count, 1)
        XCTAssertNil(body(0)["invite_code"], "移除后不带")
    }
}
