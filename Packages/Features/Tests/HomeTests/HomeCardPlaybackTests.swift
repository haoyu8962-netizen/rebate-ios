@testable import Home
import XCTest

/// 活动轮播与公告重用相同的可见性、自动切换和选择恢复逻辑。
final class HomeCardPlaybackTests: XCTestCase {
    func testReducedMotionKeepsManualSelectionAndAllNoticesVisible() {
        let reduced = HomeCardPlayback(count: 3, millis: 4000, autoplay: true, reduceMotion: true)
        XCTAssertNil(reduced.delay)
        XCTAssertEqual(reduced.selection(2), 2)
        XCTAssertTrue((0..<3).allSatisfy { reduced.showsNotice($0, selection: 2) })
        let paused = HomeCardPlayback(count: 3, millis: 4000, autoplay: false, reduceMotion: false)
        XCTAssertNil(paused.delay, "首页不可见或使用读屏时，不应恢复自动轮播")
        XCTAssertTrue((0..<3).allSatisfy { paused.showsNotice($0, selection: 1) })
    }

    func testLiveChangesRestartOnlyWhenNeededAndKeepSelectionValid() {
        let initial = HomeCardPlayback(count: 3, millis: 4000, autoplay: true, reduceMotion: false)
        XCTAssertEqual(initial.delay, 4000)
        XCTAssertEqual((0..<3).filter { initial.showsNotice($0, selection: 1) }, [1])
        let fewer = HomeCardPlayback(count: 2, millis: 4000, autoplay: true, reduceMotion: false)
        XCTAssertNotEqual(initial, fewer, "减少一张也要让旧计时任务结束")
        XCTAssertEqual(fewer.selection(2), 0)
        XCTAssertEqual(fewer.selection(1), 1)
        let changed = HomeCardPlayback(count: 3, millis: 8000, autoplay: true, reduceMotion: false)
        XCTAssertNotEqual(initial, changed)
        for count in 0...1 {
            let single = HomeCardPlayback(count: count, millis: 4000, autoplay: true, reduceMotion: false)
            XCTAssertNil(single.delay)
            XCTAssertEqual(single.selection(2), 0)
        }
    }
}
