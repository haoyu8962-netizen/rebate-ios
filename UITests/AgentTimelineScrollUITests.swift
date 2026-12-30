import XCTest

/// 03 §7.5。existing 假服务每轮都回同一句话。只给旧回复点「有帮助」，
/// 留下唯一未选中的末条回复，区分回看与回底，不依赖 LazyVStack 保留屏外行。
@MainActor
final class AgentTimelineScrollUITests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        app.terminate()
    }

    func testShortPullOnFullyVisibleWelcomeDoesNotLeaveReturnButton() {
        start()
        let viewport = welcomeViewport()
        let initial = hero.frame
        keep("chat-empty-before")
        drag(in: viewport, from: 0.35, to: 0.46)
        UIWait.until("松手后欢迎内容回到原位", ceiling: 5) {
            self.hero.exists && abs(self.hero.frame.minY - initial.minY) <= 1
        }
        keep("chat-empty-released")
        XCTAssertFalse(back.exists, "短内容未离开底部，不应留下回到底部按钮")
        XCTAssertEqual(welcomeViewport(), viewport)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }

    func testShortPullOnFullyVisibleSingleReplyDoesNotLeaveReturnButton() {
        start()
        _ = welcomeViewport()
        orders.tap()
        UIWait.until("唯一一轮本机回复完成，末行已显示", ceiling: 12) {
            self.orders.isEnabled && self.latest.exists && self.latestVisible(in: self.messageViewport)
        }
        let viewport = messageViewport
        let question = element("agent.message.user")
        let guide = element("agent.card.action")
        let first = question.frame
        let last = latest.frame
        keep("chat-short-before")
        XCTAssertFalse(back.exists)
        XCTAssertTrue(viewport.contains(first) && !first.isEmpty)
        XCTAssertTrue(guide.exists && guide.isHittable && viewport.contains(guide.frame))
        checkLatestText(in: viewport)
        let gap = viewport.maxY - last.maxY
        XCTAssertGreaterThan(gap, viewport.height * 0.2, "完整回复下方应有足够空白，短拉不会触碰引导卡")
        drag(in: viewport, from: 0.83, to: 0.94)
        let settled = UIWait.untilQuietly(seconds: 5) {
            question.exists && self.latestVisible(in: self.messageViewport)
                && abs(question.frame.minY - first.minY) <= 1
                && abs(self.latest.frame.maxY - last.maxY) <= 1
        }
        keep("chat-short-released")
        XCTAssertTrue(settled, "松手后问题和末行应同时回到原位")
        XCTAssertEqual(messageViewport, viewport)
        XCTAssertTrue(guide.exists && guide.isHittable && viewport.contains(guide.frame))
        checkLatestText(in: viewport)
        XCTAssertFalse(element("login.phone").exists)
        XCTAssertFalse(back.exists, "单轮短回复仍然完整可见，不应留下回到底部按钮")
    }

    func testReturnButtonRestoresLatestReplyAfterLookingBack() {
        let end = lookBack("button")
        back.tap()
        verifyReturn(end, name: "button")
    }

    func testManualScrollToEndRestoresLatestReplyAndHidesReturnButton() {
        let end = lookBack("manual")
        // 反向拖动超过上一次的距离，松手后以末条实际位置判断是否已经回底。
        drag(in: end.viewport, from: 0.84, to: 0.10)
        verifyReturn(end, name: "manual")
    }

    func testNewConversationWhileReadingEarlierReplyClearsReturnButton() {
        _ = lookBack("new")
        let newChat = element("agent.new")
        XCTAssertEqual(newChat.label, "新对话")
        XCTAssertTrue(newChat.isHittable && newChat.isEnabled)
        newChat.tap()
        UIWait.until("新对话重新展示欢迎内容和可用快捷词", ceiling: 8) {
            self.hero.exists && self.orders.isEnabled && self.orders.isHittable
        }
        keep("chat-new-empty")
        XCTAssertFalse(back.exists)
        _ = welcomeViewport()
        XCTAssertFalse(app.buttons["有帮助"].firstMatch.exists)
        XCTAssertTrue(element("agent.input").isEnabled)
    }

    var orders: XCUIElement {
        element("agent.chip.orders")
    }

    var back: XCUIElement {
        app.buttons["回到底部"].firstMatch
    }

    private var hero: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "今天想买什么？")).firstMatch
    }

    var latest: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ AND isSelected == false", "有帮助")).firstMatch
    }

    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    func start() {
        app.launchArguments = ["-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliFakeTradeNoExternal",
                               "-CouliClipboardImportFixture", "unavailable",
                               "-CouliHideDebugInfo", "1", "-CouliUpdateReset", "1", "-CouliHomeTestReset", "1"]
        app.launchEnvironment["COULI_TEST_AGENT_ENTRY"] = "enabled"
        app.launchEnvironment["COULI_TEST_AGENT_CONVERSATION"] = "existing"
        app.launch()
        XCTAssertTrue(ShellTabBar.button(app, "AI 助手").waitForExistence(timeout: 20))
        ShellTabBar.tap(app, "AI 助手")
        UIWait.until("本地空会话恢复完成", ceiling: 15) {
            self.hero.exists && self.orders.exists && self.orders.isEnabled && self.orders.isHittable
        }
        XCTAssertTrue(orders.label.contains("查订单"))
        XCTAssertFalse(back.exists)
    }

    private func welcomeViewport() -> CGRect {
        let timeline = app.scrollViews.containing(.any, identifier: "agent.welcome").firstMatch
        XCTAssertTrue(timeline.exists)
        let viewport = timeline.frame
        XCTAssertTrue(viewport.contains(hero.frame) && !hero.frame.isEmpty)
        XCTAssertLessThanOrEqual(viewport.maxY, orders.frame.minY)
        // existing 使用包内配置，只有一条耳机示例。它是欢迎区最后一个可操作项目。
        let example = timeline.buttons.matching(NSPredicate(format: "label CONTAINS %@", "降噪耳机")).firstMatch
        XCTAssertTrue(example.exists && example.isHittable && viewport.contains(example.frame))
        XCTAssertGreaterThan(example.frame.minY, hero.frame.maxY)
        XCTAssertGreaterThan(viewport.maxY - example.frame.maxY, orders.frame.height, "欢迎内容下方应有余量")
        XCTAssertFalse(element("agent.message.user").exists)
        XCTAssertFalse(element("agent.message.assistant").exists)
        return viewport
    }

    struct EndPosition {
        let viewport: CGRect
        let lastAction: CGRect
    }

    var messageViewport: CGRect {
        app.scrollViews.containing(.any, identifier: "agent.message.user").firstMatch.frame
    }

    private func lookBack(_ name: String) -> EndPosition {
        start()
        _ = welcomeViewport()
        for round in 1...4 {
            XCTAssertFalse(latest.exists)
            orders.tap()
            UIWait.until("第 \(round) 轮新回复已完成并自动跟随", ceiling: 12) {
                self.orders.isEnabled && self.latest.exists && self.latestVisible(in: self.messageViewport)
            }
            XCTAssertFalse(back.exists)
            XCTAssertFalse(element("login.phone").exists)
            if round < 4 {
                markEarlierReply(in: messageViewport)
            }
        }
        let end = EndPosition(viewport: messageViewport, lastAction: latest.frame)
        keep("chat-\(name)-latest")
        XCTAssertLessThan(end.viewport.maxY - end.lastAction.maxY, 2 * end.lastAction.height)
        checkLatestText(in: end.viewport)
        drag(in: end.viewport, from: 0.21, to: 0.77)
        let earlier = UIWait.untilQuietly(seconds: 6) {
            let visible = self.messageViewport
            return (!self.latest.exists || self.latest.frame.minY >= visible.maxY)
                && self.markedAction(in: visible) != nil
        }
        keep("chat-\(name)-earlier")
        XCTAssertTrue(earlier, "末条反馈应滚出可视区，并能看到已标记的旧回复")
        XCTAssertTrue(back.waitForExistence(timeout: 4))
        XCTAssertTrue(back.isHittable && back.isEnabled && messageViewport.contains(back.frame))
        return end
    }

    func latestVisible(in viewport: CGRect) -> Bool {
        latest.exists && latest.isHittable && viewport.contains(latest.frame)
    }

    private func markedAction(in viewport: CGRect) -> XCUIElement? {
        let marked = NSPredicate(format: "label == %@ AND isSelected == true", "有帮助")
        return app.buttons.matching(marked).allElementsBoundByIndex.reversed().first {
            viewport.contains($0.frame) && $0.isHittable
        }
    }

    func markEarlierReply(in viewport: CGRect) {
        let position = latest.frame
        latest.tap()
        UIWait.until("本机反馈已落在刚才那一行", ceiling: 6) {
            guard !self.latest.exists, let marked = self.markedAction(in: viewport) else { return false }
            return abs(marked.frame.midY - position.midY) <= 1
        }
    }

    func verifyReturn(_ end: EndPosition, name: String) {
        // iOS 26 标签栏会伸缩，比较相对当前消息视口下缘的距离。
        let gap = end.viewport.maxY - end.lastAction.maxY
        let returned = UIWait.untilQuietly(seconds: 6) {
            let visible = self.messageViewport
            return self.latestVisible(in: visible)
                && abs(visible.maxY - self.latest.frame.maxY - gap) <= end.lastAction.height / 2
        }
        keep("chat-\(name)-returned")
        XCTAssertTrue(returned, "最新回复的末行应重新完整可见并处在底部")
        XCTAssertFalse(back.exists)
        XCTAssertTrue(orders.isEnabled && orders.isHittable)
        XCTAssertFalse(element("login.phone").exists)
        checkLatestText(in: messageViewport)
    }

    private func checkLatestText(in viewport: CGRect) {
        var next = latest.frame.minY
        let previous = markedAction(in: viewport)?.frame.maxY ?? viewport.minY
        for label in ["内容由 AI 生成", "你可以在订单页查看订单进度。", "查订单"] {
            let lines = app.staticTexts.matching(NSPredicate(format: "label == %@", label))
            let frames = lines.allElementsBoundByIndex.map(\.frame).filter {
                !$0.isEmpty && viewport.contains($0) && $0.minY >= previous && $0.maxY <= next
            }
            guard let line = frames.max(by: { $0.maxY < $1.maxY }) else {
                return XCTFail("最后一轮缺少完整可见的「\(label)」")
            }
            next = line.minY
        }
    }

    func drag(in viewport: CGRect, from: CGFloat, to: CGFloat) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let frame = app.frame
        func point(_ fraction: CGFloat) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: viewport.midX - frame.minX,
                                       dy: viewport.minY + fraction * viewport.height - frame.minY))
        }
        point(from).press(forDuration: 0.05, thenDragTo: point(to), withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    func keep(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension AgentTimelineScrollUITests {
    func testPartialReturnKeepsButtonUntilManualScrollReachesNaturalEnd() throws {
        let end = lookBack("partial")
        let before = try earlierMarker("chat-partial-start")
        drag(in: messageViewport, from: 0.72, to: 0.55)
        let after = try earlierMarker("chat-partial-midway")
        XCTAssertGreaterThan(before.midY - after.midY, before.height / 2, "旧回复须实际向上移动，仍未读到末条")

        drag(in: messageViewport, from: 0.84, to: 0.10)
        verifyReturn(end, name: "partial")
        // 继续向末尾拖一次。松手后末行与实时视口底边的间隔应不再变化。
        let gap = messageViewport.maxY - latest.frame.maxY
        drag(in: messageViewport, from: 0.58, to: 0.32)
        let atEnd = UIWait.untilQuietly(seconds: 5) {
            let viewport = self.messageViewport
            return self.latestVisible(in: viewport) && abs(viewport.maxY - self.latest.frame.maxY - gap) <= 1
        }
        keep("chat-partial-natural-end")
        XCTAssertTrue(atEnd, "真正回到底部后继续上推，末条应回到相同的自然停靠点")
        XCTAssertFalse(back.exists)
        checkLatestText(in: messageViewport)
    }

    func testTabRoundTripKeepsEarlierReplyAndReturnButtonUntilTapped() throws {
        let end = lookBack("tabs")
        // 03 §7.2。先确认标签栏展开。切换过程中仅点两次系统按钮，不用拖动页面的兜底。
        XCTAssertTrue(ShellTabBar.expand(app, allowScroll: false))
        let before = try earlierMarker("chat-tabs-before")
        let home = ShellTabBar.button(app, "首页")
        let agent = ShellTabBar.button(app, "AI 助手")
        XCTAssertTrue(home.isHittable && agent.isSelected)
        home.tap()
        UIWait.until("首页已选中，助手不再可操作", ceiling: 8) {
            home.isSelected && !agent.isSelected && (!self.orders.exists || !self.orders.isHittable)
        }
        keep("chat-tabs-home")
        XCTAssertTrue(agent.isHittable)
        agent.tap()
        UIWait.until("切回先前有消息的助手会话", ceiling: 8) {
            agent.isSelected && self.orders.exists && self.orders.isHittable && self.element("agent.message.user")
                .exists
        }
        XCTAssertFalse(hero.exists)
        let after = try earlierMarker("chat-tabs-resumed")
        XCTAssertEqual(after.midY, before.midY, accuracy: before.height / 2, "切回后仍应读到原位置的旧回复")
        back.tap()
        verifyReturn(end, name: "tabs")
    }

    /// 以视口顶部为原点。先核实最新反馈确实已滚出，旧反馈完整可见，再核对按钮。
    func earlierMarker(_ name: String) throws -> CGRect {
        let viewport = messageViewport
        keep(name)
        XCTAssertFalse(latest.exists && latest.frame.minY < viewport.maxY, "最新回复末行必须在可视区下方")
        let marker = try XCTUnwrap(markedAction(in: viewport))
        XCTAssertTrue(marker.isSelected && marker.isHittable)
        XCTAssertTrue(back.exists && back.isHittable && back.isEnabled && viewport.contains(back.frame))
        return marker.frame.offsetBy(dx: -viewport.minX, dy: -viewport.minY)
    }

    func testCompactWelcomePullReturnsToMeasuredEndWithoutReturnButton() {
        start()
        let timeline = app.scrollViews.containing(.any, identifier: "agent.welcome").firstMatch
        let example = timeline.buttons.matching(NSPredicate(format: "label CONTAINS %@", "降噪耳机")).firstMatch
        let viewport = timeline.frame
        let top = hero.frame.minY
        let bottom = example.frame.maxY
        XCTAssertTrue(viewport.contains(hero.frame) && example.isHittable && viewport.contains(example.frame))
        // 小屏不假定欢迎区下方预留了多少空白。先上推，实测首尾都不能继续滚动。
        drag(in: viewport, from: 0.55, to: 0.30)
        XCTAssertEqual(hero.frame.minY, top, accuracy: 1)
        XCTAssertEqual(example.frame.maxY, bottom, accuracy: 1)
        XCTAssertFalse(back.exists)
        keep("chat-compact-natural-end")
        drag(in: viewport, from: 0.24, to: 0.37)
        let settled = UIWait.untilQuietly(seconds: 5) {
            abs(self.hero.frame.minY - top) <= 1 && abs(example.frame.maxY - bottom) <= 1
        }
        keep("chat-compact-released")
        XCTAssertTrue(settled, "短拉后欢迎内容的首尾应回到同一位置")
        XCTAssertTrue(example.isHittable && viewport.contains(example.frame))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertFalse(element("agent.message.user").exists)
        XCTAssertFalse(back.exists)
    }
}

extension AgentTimelineScrollUITests {
    func testKeyboardWhileReadingEarlierReplyKeepsPositionUntilReturnButtonTapped() throws {
        let end = lookBack("keyboard")
        focusComposer("chat-keyboard-reading")
        XCTAssertLessThan(messageViewport.height, end.viewport.height)
        _ = try earlierMarker("chat-keyboard-before-return")
        back.tap()
        // 键盘占据的高度可能超过半屏。核对同一末行和底部间距，无需整轮同时入屏。
        let gap = end.viewport.maxY - end.lastAction.maxY
        let returned = UIWait.untilQuietly(seconds: 6) {
            let visible = self.messageViewport
            return self.latestVisible(in: visible)
                && abs(visible.maxY - self.latest.frame.maxY - gap) <= end.lastAction.height / 2
        }
        keep("chat-keyboard-returned")
        XCTAssertTrue(returned, "点回到底部后，原末条反馈应完整显示在当前视口底部")
        XCTAssertFalse(back.exists)
        XCTAssertFalse(element("login.phone").exists)
    }

    func testInteractiveKeyboardDismissalRestoresWelcomeWithoutReturnButton() {
        start()
        let initial = welcomeViewport()
        let timeline = app.scrollViews.containing(.any, identifier: "agent.welcome").firstMatch
        focusComposer("chat-welcome-editing")
        XCTAssertLessThan(timeline.frame.height, initial.height)
        // 同钱包页收键盘手势，从当前消息区内向下拖至屏幕底边。
        let window = app.frame
        drag(in: window, from: (timeline.frame.midY - window.minY) / window.height, to: 0.99)
        let restored = UIWait.untilQuietly(seconds: 6) {
            !self.app.keyboards.firstMatch.exists && timeline.exists && timeline.frame == initial
        }
        keep("chat-welcome-keyboard-closed")
        XCTAssertTrue(restored, "键盘应收起，欢迎区应恢复原高度")
        XCTAssertEqual(welcomeViewport(), initial)
        XCTAssertFalse(back.exists)
    }

    private func focusComposer(_ name: String) {
        let field = element("agent.input")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(field.isHittable && field.isEnabled && !keyboard.exists)
        let before = field.frame.minY
        field.tap()
        var previous: [CGRect] = []
        let raised = UIWait.untilQuietly(seconds: 8) {
            guard keyboard.exists, keyboard.keys.firstMatch.exists, field.exists else { return false }
            let frames = [keyboard.frame, field.frame]
            defer { previous = frames }
            return frames == previous && field.frame.minY < before && field.frame.maxY <= keyboard.frame.minY + 1
        }
        keep(name)
        XCTAssertTrue(raised, "需真实软键盘和可见按键，输入框应上移至键盘上方")
        XCTAssertTrue(field.isHittable && app.frame.contains(field.frame))
    }
}
