import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// 购买页会话变化通知按请求归属判（D10-4007 F2）：`context.request` 有值且接了 `requestCurrent` 就用它判，来源（会读令牌存储）读成
/// 别的值不算；否则退回比 `jumpOrigin`。
@MainActor
final class AuthRequestCurrentTests: XCTestCase {
    private let ownerA = RequestOwnership(account: "user-a", generation: 1, epoch: 0)

    /// 来源与 `requestCurrent` 的结论可各自拨动；`request` 是尝试固定的请求归属。
    @MainActor
    private final class Rig {
        let page = LaunchPermitPurchaseRig()
        let origin = Locked("A")
        let current = Locked(true)
        let asked = Locked<[RequestOwnership]>([])

        init(request: RequestOwnership?) {
            let origin = origin
            let current = current
            let asked = asked
            page.controller.jumpOrigin = { origin.get() }
            page.controller.jumpSource = { JumpSource(origin: origin.get(), request: request) }
            page.controller.requestCurrent = { request in
                asked.set(asked.get() + [request])
                return current.get()
            }
        }
    }

    private func assertKept(_ rig: Rig, _ why: String) {
        XCTAssertEqual(rig.page.web.cancelled, [], "\(why)：不收会话")
        XCTAssertEqual(rig.page.controller.state.dialog, .authSheet(platform: "taobao", busy: true), "\(why)：弹层不动")
        XCTAssertEqual(rig.page.pendingKind, PurchasePendingKeys.kindAuth, "\(why)：待办保留")
        XCTAssertNil(rig.page.controller.state.toast, "\(why)：不提示")
    }

    private func assertDropped(_ rig: Rig, _ why: String) {
        XCTAssertEqual(rig.page.web.cancelled, [0], "\(why)：会话 cancel 恰 1 次")
        XCTAssertNil(rig.page.controller.state.dialog, "\(why)：弹层收起")
        XCTAssertNil(rig.page.pending.peek(), "\(why)：待办删除")
        XCTAssertEqual(rig.page.binds.count, 0, "\(why)：bindings 0 次")
    }

    /// 来源瞬时读成别的值、归属仍是当前的：不收；读回来之后凭证照常提交。
    func testTransientOriginReadKeepsTheSession() async {
        let rig = Rig(request: ownerA)
        await rig.page.tapUntilSessionHanging()
        rig.origin.set("unreadable")
        rig.page.controller.sessionChanged()
        await launchPermitDrain()
        assertKept(rig, "来源读错")
        XCTAssertEqual(rig.asked.get().last, ownerA, "按授权上下文固定的请求归属问")
        rig.origin.set("A")
        XCTAssertTrue(rig.page.web.finish(0, LaunchPermitFixtures.credential))
        await eventually { rig.page.binds.count == 1 }
    }

    /// 归属已不是当前的：收（来源恰好读成一样也收，不被来源盖过）。
    func testStaleRequestCancelsTheSession() async {
        for origin in ["A", "B"] {
            let rig = Rig(request: ownerA)
            await rig.page.tapUntilSessionHanging()
            rig.current.set(false)
            rig.origin.set(origin)
            rig.page.controller.sessionChanged()
            await launchPermitDrain()
            assertDropped(rig, "归属失效、来源 \(origin)")
            rig.page.web.release()
        }
    }

    /// 尝试没有请求归属：退回比来源，`requestCurrent` 的结论不作数。
    func testWithoutRequestFallsBackToOrigin() async {
        let changed = Rig(request: nil)
        await changed.page.tapUntilSessionHanging()
        changed.origin.set("B")
        changed.page.controller.sessionChanged()
        await launchPermitDrain()
        assertDropped(changed, "没有归属、来源变了")
        changed.page.web.release()

        let same = Rig(request: nil)
        await same.page.tapUntilSessionHanging()
        same.current.set(false)
        same.page.controller.sessionChanged()
        await launchPermitDrain()
        assertKept(same, "没有归属、来源没变")
        same.page.web.release()
    }

    /// 归属失效也只在会话挂着时动作：bindings 在途、AuthSheet 空闲不动。
    func testStaleRequestLeavesBindingsAndIdleSheetAlone() async {
        let binding = Rig(request: ownerA)
        await binding.page.tapUntilBindInFlight()
        binding.current.set(false)
        binding.page.controller.sessionChanged()
        await launchPermitDrain()
        XCTAssertEqual(binding.page.api.pendingCount(), 1, "在途 bindings 不被取消")
        assertKept(binding, "bindings 在途")

        let idle = Rig(request: ownerA)
        await idle.page.openAuthSheet()
        idle.current.set(false)
        idle.page.controller.sessionChanged()
        await launchPermitDrain()
        XCTAssertEqual(idle.page.controller.state.dialog, LaunchPermitPurchaseRig.idleSheet, "空闲弹层不动")
        XCTAssertEqual(idle.page.pendingKind, PurchasePendingKeys.kindAuth)
        XCTAssertNil(idle.page.controller.state.toast)
    }
}
