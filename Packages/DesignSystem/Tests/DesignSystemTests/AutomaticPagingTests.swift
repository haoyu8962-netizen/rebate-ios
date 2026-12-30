@testable import DesignSystem
import SwiftUI
import XCTest

@MainActor
final class AutomaticPagingTests: XCTestCase {
    private let normal = PagingPolicy(enabled: true, active: true, reduced: false, voiceOver: false)
    private var page = "a"
    private var selection: Binding<String> {
        Binding(get: { self.page }, set: { self.page = $0 })
    }

    private func cycle(_ ids: [String] = ["a", "b", "c"], milliseconds: Int64 = 4000,
                       policy: PagingPolicy? = nil) -> CouliPageCycle<String> {
        CouliPageCycle(ids: ids, selection: page, intervalMillis: milliseconds, policy: policy ?? normal)
    }

    func testDisabledReaderAndReducedMotionExposeEveryNoticeAndDoNotSchedule() async {
        for policy in [
            PagingPolicy(enabled: false, active: true, reduced: false, voiceOver: false),
            PagingPolicy(enabled: true, active: true, reduced: true, voiceOver: false),
            PagingPolicy(enabled: true, active: true, reduced: false, voiceOver: true),
        ] {
            let plan = cycle(policy: policy)
            XCTAssertTrue(plan.showsAll)
            XCTAssertNil(plan.next)
            await plan.advance(selection) { _ in XCTFail("不应启动计时器") }
        }
        XCTAssertEqual(page, "a")
    }

    func testInactivePausesWithoutRelayoutAndResumesForFullPeriod() async {
        let inactive = cycle(policy: PagingPolicy(enabled: true, active: false, reduced: false, voiceOver: false))
        XCTAssertNotEqual(inactive, cycle())
        XCTAssertFalse(inactive.showsAll)
        await inactive.advance(selection) { _ in XCTFail("进入后台后继续计时") }
        XCTAssertEqual(page, "a")
        await cycle().advance(selection) { XCTAssertEqual($0, .seconds(4)) }
        XCTAssertEqual(page, "b")
    }

    func testEmptySingleAndDisabledNeverAdvanceAndVeryShortIntervalIsBounded() async {
        for plan in [cycle([]), cycle(["a"]), cycle(milliseconds: 0), cycle(milliseconds: -1)] {
            XCTAssertTrue(plan.showsAll)
            await plan.advance(selection) { _ in XCTFail("内容不足或间隔关闭后继续计时") }
        }
        XCTAssertEqual(page, "a")
        await cycle(milliseconds: 1).advance(selection) { XCTAssertEqual($0, .seconds(1)) }
        XCTAssertEqual(page, "b")
        await cycle(milliseconds: 2500).advance(selection) { XCTAssertEqual($0, .milliseconds(2500)) }
        XCTAssertEqual(page, "c")
        await cycle().advance(selection) { _ in }
        XCTAssertEqual(page, "a")
    }

    func testNewListOrIntervalInvalidatesTaskAndRemovedPageFallsBackBeforeNextDelay() async {
        XCTAssertNotEqual(cycle(), cycle(milliseconds: 5000))
        XCTAssertNotEqual(cycle(), cycle(["a", "c", "b"]))
        let remaining = ["c", "b"]
        let removed = cycle(remaining)
        XCTAssertEqual(removed.current, "c")
        await removed.advance(selection) { _ in XCTFail("撤项切到首项时不能跳过首项停留时间") }
        XCTAssertEqual(page, "c")
        XCTAssertNotEqual(removed, cycle(remaining))
        await cycle(remaining).advance(selection) { XCTAssertEqual($0, .seconds(4)) }
        XCTAssertEqual(page, "b")
    }

    func testStaleTimerCannotOverrideManualSwipeOrRestartAfterCancellation() async {
        let original = cycle()
        await original.advance(selection) { _ in self.page = "c" }
        XCTAssertEqual(page, "c")
        XCTAssertNotEqual(original, cycle())
        await original.advance(selection) { _ in XCTFail("已失效的翻页任务仍在等待") }
        await cycle().advance(selection) { _ in throw CancellationError() }
        XCTAssertEqual(page, "c")
        let task = Task { @MainActor in
            await cycle().advance(selection) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await task.value
        XCTAssertTrue(task.isCancelled)
        XCTAssertEqual(page, "c")
    }
}
