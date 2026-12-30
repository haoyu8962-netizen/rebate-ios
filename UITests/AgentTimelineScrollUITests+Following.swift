import XCTest

/// 03 §7.2、§7.5。先给末条留下独有的本地反馈，再切标签，全程不靠补发消息校正位置。
extension AgentTimelineScrollUITests {
    func testTabRoundTripWithoutLookingBackStillShowsLatestReplyAtBottom() throws {
        let end = try finishAtLatest("follow")
        checkFollowingAcrossTabs(end, name: "follow")
    }

    func testTabRoundTripAfterReturnButtonStillShowsLatestReplyAtBottom() throws {
        let end = try finishAtLatest("after-button")
        drag(in: end.viewport, from: 0.21, to: 0.77)
        let earlier = UIWait.untilQuietly(seconds: 6) {
            let visible = self.messageViewport
            return !self.latest.exists || self.latest.frame.minY >= visible.maxY
        }
        XCTAssertTrue(earlier, "点回底前须真正滚离最新回复")
        _ = try earlierMarker("chat-after-button-reading")
        back.tap()
        verifyReturn(end, name: "after-button")
        checkFollowingAcrossTabs(end, name: "after-button")
    }

    private var lastMark: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ AND isSelected == true", "没帮助")).firstMatch
    }

    private func finishAtLatest(_ name: String) throws -> EndPosition {
        start()
        for round in 1...4 {
            XCTAssertFalse(latest.exists)
            orders.tap()
            UIWait.until("第 \(round) 轮本机回复完成并跟随到末行", ceiling: 12) {
                self.orders.isEnabled && self.latest.exists && self.latestVisible(in: self.messageViewport)
            }
            XCTAssertFalse(back.exists)
            XCTAssertFalse(element("login.phone").exists)
            if round < 4 {
                markEarlierReply(in: messageViewport)
            }
        }
        let end = EndPosition(viewport: messageViewport, lastAction: latest.frame)
        XCTAssertLessThan(end.viewport.maxY - end.lastAction.maxY, 2 * end.lastAction.height)
        XCTAssertFalse(lastMark.exists)
        // 只有末条点「没帮助」，前三条均为「有帮助」。假服务两种反馈均原地生效。
        let actions = app.buttons.matching(NSPredicate(format: "label == %@", "没帮助"))
        let mark = try XCTUnwrap(actions.allElementsBoundByIndex.first {
            end.viewport.contains($0.frame) && abs($0.frame.midY - end.lastAction.midY) <= 1 && $0.isHittable
        })
        mark.tap()
        UIWait.until("末条独有反馈已记录", ceiling: 6) { self.lastMark.exists && self.lastMark.isHittable }
        verifyReturn(end, name: "\(name)-complete")
        assertMarkedLatest()
        return end
    }

    private func assertMarkedLatest() {
        let viewport = messageViewport
        XCTAssertTrue(latestVisible(in: viewport))
        XCTAssertTrue(lastMark.exists && lastMark.isHittable && viewport.contains(lastMark.frame))
        XCTAssertEqual(lastMark.frame.midY, latest.frame.midY, accuracy: 1, "反馈必须位于同一条回复")
        XCTAssertFalse(back.exists)
    }

    private func checkFollowingAcrossTabs(_ end: EndPosition, name: String) {
        XCTAssertTrue(ShellTabBar.expand(app, allowScroll: false))
        assertMarkedLatest()
        let before = EndPosition(viewport: messageViewport, lastAction: latest.frame)
        let distance = before.viewport.maxY - before.lastAction.maxY
        XCTAssertEqual(distance, end.viewport.maxY - end.lastAction.maxY, accuracy: end.lastAction.height / 2)
        keep("chat-\(name)-before-home")
        let home = ShellTabBar.button(app, "首页")
        let agent = ShellTabBar.button(app, "AI 助手")
        XCTAssertTrue(agent.isSelected && home.isHittable)
        home.tap()
        UIWait.until("首页已选中，助手不再可操作", ceiling: 8) {
            home.isSelected && !agent.isSelected && (!self.orders.exists || !self.orders.isHittable)
        }
        keep("chat-\(name)-home")
        XCTAssertTrue(agent.isHittable)
        agent.tap()
        UIWait.until("助手会话已重新可见", ceiling: 8) {
            agent.isSelected && self.orders.exists && self.orders.isHittable
                && self.element("agent.message.user").exists
        }
        verifyReturn(before, name: "\(name)-tabs")
        assertMarkedLatest()
        XCTAssertEqual(messageViewport.maxY - latest.frame.maxY, distance, accuracy: before.lastAction.height / 2)
    }
}
