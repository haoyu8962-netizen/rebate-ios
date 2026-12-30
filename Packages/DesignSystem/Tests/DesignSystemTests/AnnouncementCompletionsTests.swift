@testable import DesignSystem
import UIKit
import XCTest

@MainActor
final class AnnouncementCompletionsTests: XCTestCase {
    func testIndependentMessagesOnlyMatchTheirOwnGroup() {
        let groups = AnnouncementCompletions()
        groups.begin("A")
        groups.begin("B")
        groups.begin("A")
        XCTAssertNil(groups.receive(note("A")))
        XCTAssertNil(groups.receive(note("other")))
        XCTAssertEqual(groups.receive(note("B"))?.completed, true)
        XCTAssertEqual(groups.receive(note("A"))?.completed, true)
        XCTAssertNil(groups.receive(note("A")))
    }

    func testAnInterruptedGroupCancelsWaitingImmediatelyAndRetiresOnlyWhenDrained() {
        let groups = AnnouncementCompletions()
        groups.begin("A")
        groups.begin("A")
        XCTAssertEqual(groups.receive(note("A", success: false))?.completed, false)
        XCTAssertEqual(groups.receive(note("A"))?.completed, false)
        groups.begin("A")
        XCTAssertEqual(groups.receive(note("A"))?.completed, true)
    }

    func testNewWaitRetainsOutstandingCountButClearsPriorInterruption() {
        let groups = AnnouncementCompletions()
        groups.begin("A")
        groups.begin("A")
        XCTAssertEqual(groups.receive(note("A", success: false))?.completed, false)
        groups.begin("A")
        XCTAssertNil(groups.receive(note("A")))
        XCTAssertEqual(groups.receive(note("A"))?.completed, true)
        XCTAssertNil(groups.receive(note("A")))
    }

    func testMissingCompletionFlagCannotMoveFocus() {
        let groups = AnnouncementCompletions()
        groups.begin("A")
        let incomplete = Notification(name: UIAccessibility.announcementDidFinishNotification,
                                      userInfo: [UIAccessibility.announcementStringValueUserInfoKey: "A"])
        XCTAssertEqual(groups.receive(incomplete)?.completed, false)
        var coordinator = ErrorStateFocusCoordinator()
        XCTAssertEqual(coordinator.appear(announcement: "A", voiceOverRunning: true), [.announce("A")])
        XCTAssertEqual(coordinator.announcementFinished("A", completed: false), [])
        XCTAssertFalse(coordinator.isWaitingForAnnouncement)
        XCTAssertEqual(coordinator.fallbackElapsed(), [])
        XCTAssertEqual(coordinator.announcementFinished("A"), [])
        XCTAssertEqual(coordinator.appear(announcement: "A", voiceOverRunning: true), [])
        XCTAssertEqual(coordinator.appear(announcement: "B", voiceOverRunning: true), [.announce("B")])
        XCTAssertEqual(coordinator.announcementFinished("B"), [.focusRetry])
    }

    private func note(_ text: String, success: Bool = true) -> Notification {
        Notification(name: UIAccessibility.announcementDidFinishNotification, userInfo: [
            UIAccessibility.announcementStringValueUserInfoKey: text,
            UIAccessibility.announcementWasSuccessfulUserInfoKey: success,
        ])
    }
}
