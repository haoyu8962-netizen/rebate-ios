import UIKit
import XCTest

@MainActor
final class HomeVisualBehaviorTests: HomeVisualUITestCase {
    func testSearchPinnedAndNativeHeaderSharesSduiScroll() throws {
        try launch()
        let search = element("home.search")
        let paste = element("clipboard.homeCard.paste")
        let icons = element("home.section.icons")
        assertHit(search)
        XCTAssertEqual(search.elementType, .button)
        // 第 4 批新稿首页吸顶栏占位（home.search.placeholder）
        XCTAssertEqual(search.label, "搜商品名或粘贴链接")
        XCTAssertFalse(app.textFields["home.search"].exists)
        XCTAssertTrue(element("home.list").descendants(matching: .any)["home.guest.value"].exists)
        XCTAssertTrue(element("home.list").descendants(matching: .any)["clipboard.homeCard.paste"].exists)
        let before = (search.frame, paste.frame, icons.frame)
        // 从原生区内开始真实手势；旧的两个独立滚动容器会使 icons 不动或 delta 不一致。
        paste.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).press(
            forDuration: 0.05, thenDragTo: search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.1))
        )
        XCTAssertEqual(search.frame.minY, before.0.minY, accuracy: 1)
        XCTAssertLessThan(paste.frame.minY, before.1.minY - 20)
        XCTAssertEqual(paste.frame.minY - before.1.minY, icons.frame.minY - before.2.minY, accuracy: 3)
        XCTAssertTrue(try reveal("home.footer").exists, "同一列表能到口径页脚")
        XCTAssertEqual(search.frame.minY, before.0.minY, accuracy: 1)
    }

    /// R4：游客也有固定消息铃；滚动时不动，点按经 Messages 的登录守卫到登录页。问 AI 只在底栏。
    func testGuestInboxStaysPinnedAndGoesThroughLoginGuard() throws {
        try launch()
        let bell = element("home.messages")
        assertHit(bell)
        assertHit(element("home.lookup"))
        XCTAssertFalse(element("home.askAI").exists, "首页吸顶栏不再放问 AI")
        XCTAssertTrue(ShellTabBar.button(app, "AI 助手").exists, "问 AI 的入口在底栏")
        let before = bell.frame
        element("home.list").swipeUp(velocity: .slow)
        XCTAssertEqual(bell.frame.minY, before.minY, accuracy: 1, "消息铃随搜索行固定")
        assertHit(bell)
        bell.tap()
        XCTAssertTrue(element("login.page").waitForExistence(timeout: 10), "游客点消息铃先登录")
    }

    /// 登录前后是同一个入口，不在消息与问 AI 之间切换。会员不点进消息页（H5，会加载真实网页）。
    func testInboxEntryIsTheSameForGuestAndMember() throws {
        try launch(.standard(level: "member"))
        assertHit(element("home.messages"))
        XCTAssertFalse(element("home.askAI").exists)
        try launch()
        let guestLabel = element("home.messages").label
        HomeUITestSignalNames.post("com.couli.app.debug.uitest.home-visual.login-hold")
        UIWait.until("身份切到会员", ceiling: 10) { (try? self.diagnostics().level) == "member" }
        assertHit(element("home.messages"))
        XCTAssertTrue(element("home.messages").label.hasPrefix(guestLabel), "登录后仍是消息入口")
        XCTAssertFalse(element("home.askAI").exists)
    }

    func testPullFromNativeHeaderOnlyRefreshesSdui() throws {
        try launch(.standard(scene: "invite"))
        let before = try diagnostics()
        XCTAssertNotNil(before.promptIdentity, "刷新前必须有真实提示条，不能以 nil == nil 代过")
        let text = element("clipboard.invitePrompt").label
        let list = element("home.list")
        list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).press(
            forDuration: 0.1, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        )
        UIWait.until("整列表下拉发出且完成一次 SDUI 刷新", ceiling: 10) {
            guard let state = try? self.diagnostics() else { return false }
            return state.pageRequests == before.pageRequests + 1 && state.settled
        }
        let after = try diagnostics()
        XCTAssertEqual(after.pageRequests, before.pageRequests + 1)
        XCTAssertGreaterThan(after.sectionRequests, before.sectionRequests)
        XCTAssertEqual(after.parseRequests, before.parseRequests)
        XCTAssertEqual(after.clipboardReads, before.clipboardReads)
        XCTAssertEqual(after.promptIdentity, before.promptIdentity)
        XCTAssertEqual(after.nativeRevision, before.nativeRevision)
        XCTAssertEqual(element("clipboard.invitePrompt").label, text)
    }

    func testGuestValueFollowsRealSessionImmediatelyWhileNewPageIsHeld() throws {
        try launch()
        assertHit(element("home.guest.login"))
        XCTAssertTrue(element("home.guest.value").exists)
        // Debug 命令必须经真实 session 出口，且挂住会员 getPage；不能直接改视图布尔值。
        HomeUITestSignalNames.post("com.couli.app.debug.uitest.home-visual.login-hold")
        UIWait.until("身份切到会员", ceiling: 10) { (try? self.diagnostics().level) == "member" }
        XCTAssertFalse(element("home.guest.value").exists, "不能等会员 SDUI 返回才隐藏")
        HomeUITestSignalNames.post("com.couli.app.debug.uitest.home-visual.logout")
        XCTAssertTrue(element("home.guest.login").waitForExistence(timeout: 10))
        element("home.guest.login").tap()
        XCTAssertTrue(element("login.page").waitForExistence(timeout: 10), "游客价值卡真实经 Router 到 Login")
    }

    func testPasteIsOneSystemControlAndAccessibleDecorationsAreHidden() throws {
        try launch()
        XCTAssertEqual(try diagnostics().pasteControlClass, "UIPasteControl")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "clipboard.homeCard.paste").count, 1)
        assertHit(element("clipboard.homeCard.paste"))
        // 第 4 批新稿：粘贴控件在互动卡第一张（查返利卡）里，卡上插图是装饰，读屏跳过
        // 第 4 批新稿：卡内还有系统粘贴控件（UIPasteControl 自带图标）与「查返利」按钮，只看不落在这两个控件里的图片（即装饰插图）
        // XCUI 树会列出已隐藏的装饰图，这里验的是它「不带可读内容」（label / identifier / value 都空）；读屏是否跳过要真机旁白确认
        let controls = ["clipboard.homeCard.paste", "lookup.open"].map { element($0).frame.insetBy(dx: -1, dy: -1) }
        let readable = element("clipboard.homeCard").images.allElementsBoundByIndex.filter { image in
            let value = image.value.map { "\($0)" } ?? ""
            return !controls.contains { $0.contains(image.frame) } &&
                !(image.label.isEmpty && image.identifier.isEmpty && value.isEmpty)
        }
        let report = readable.map {
            "[id=\($0.identifier) label=\($0.label) value=\($0.value.map { "\($0)" } ?? "") frame=\($0.frame)]"
        }
        XCTAssertTrue(readable.isEmpty, "互动卡装饰插图不应带可读内容，违规图片：\(report)")
        XCTAssertFalse(app.staticTexts["支持淘宝、京东、拼多多"].exists)
        // 第 4 批新稿：平台入口从金刚区提到原生平台栏（home.platform.<平台>，整格一个读屏元素）；只列购买已开的平台
        let names = ["taobao": "淘宝", "jd": "京东", "pdd": "拼多多"]
        let rail = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.platform.")).allElementsBoundByIndex
        XCTAssertFalse(rail.isEmpty, "平台栏至少有一个平台入口")
        let title = element("home.rail.title")
        XCTAssertEqual(title.label, "平台返利")
        let guide = element("home.beginner")
        assertHit(guide)
        XCTAssertFalse(title.frame.intersects(guide.frame), "新手指南不能挡住平台栏标题")
        for cell in rail {
            let code = String(cell.identifier.dropFirst("home.platform.".count))
            let name = try XCTUnwrap(names[code], "未知平台入口：\(cell.identifier)")
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: cell.identifier).count, 1,
                           "平台栏每个平台只有一个入口")
            XCTAssertTrue(cell.label.hasPrefix(name), "平台入口整格读平台名：\(cell.label)")
            // 第 4 批新稿：平台名挂在哪看不出来，失败时带上整格的元素树（只在失败时取，判据不变）
            let separateName = cell.staticTexts[name].exists
            XCTAssertFalse(separateName, "平台名不再单独停留，整格读一次：\(separateName ? cell.debugDescription : "")")
            assertHit(cell)
        }
        for name in names.values {
            let grid = NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH %@)", name, "home.platform.")
            XCTAssertEqual(app.buttons.matching(grid).count, 0,
                           "平台已移出金刚区，不再有只读平台名的格子：\(name)")
        }
        let scroll = try reveal("home.product.scroll.0")
        XCTAssertEqual(scroll.elementType, .button)
        var rest = scroll.label[...]
        // BR-TEXT-10：moneySpoken 去尾零，保留口径、单位和四部分的顺序。
        for part in ["淘宝", "林间果 每日坚果 30袋", "券后 19.9 元", "预估返 1.1 元"] {
            let range = try XCTUnwrap(rest.range(of: part), "横滑读屏名缺少或顺序不对：\(part)")
            rest = rest[range.upperBound...]
        }
        XCTAssertFalse(scroll.staticTexts["林间果 每日坚果 30袋"].exists, "只从可见层去掉标题")
        XCTAssertFalse(scroll.staticTexts["淘宝"].exists)
        keepTree("main-native-and-scroll")
    }

    func testNoRebateInfoActuallyOpensOnAllThreeCardKinds() throws {
        for kind in ["scroll", "grid", "feed"] {
            try launch(.standard(scene: "no_rebate_" + kind))
            let info = try reveal("home.info.\(kind).0")
            assertHit(info)
            // 诊断（整套跑 feed 偶发点进详情页）：点按前留整屏截图与 i / 父卡 / 窗口 / 底栏的位置，判断是点偏还是被父卡抢点
            let frames = infoTapFrames(kind, info)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "info-before-tap-\(kind)"
            shot.lifetime = .keepAlways
            add(shot)
            XCTContext.runActivity(named: "info-before-tap-\(kind)：\(frames)") { _ in }
            info.tap()
            let content = element("home.info.content.\(kind).0")
            XCTAssertTrue(content.waitForExistence(timeout: 5),
                          "i 点按后没有展开说明；点按前 \(frames)；product.header=\(element("product.header").exists)")
            XCTAssertTrue(content.label.contains("价格按单件计算"))
            XCTAssertFalse(element("product.header").exists, "i 的触摸不得被父卡抢走")
        }
    }

    /// 诊断用：点按前 i、父卡、窗口、底栏的 frame 与点按落点（tap() 点元素中心）。
    private func infoTapFrames(_ kind: String, _ info: XCUIElement) -> String {
        let card = element("home.product.\(kind).0")
        let tabBar = app.tabBars.firstMatch
        return "info=\(info.frame) tapAt=(\(info.frame.midX), \(info.frame.midY)) " +
            "card=\(card.exists ? "\(card.frame)" : "无") window=\(app.windows.firstMatch.frame) " +
            "tabBar=\(tabBar.exists ? "\(tabBar.frame)" : "无")"
    }

    func testMoreAndPromptCloseHitTargets() throws {
        try launch(.standard(scene: "invite"))
        assertHit(element("clipboard.invite.close"))
        let bind = element("clipboard.invite.confirm")
        assertHit(bind)
        XCTAssertFalse(bind.frame.intersects(element("clipboard.invite.close").frame))
        element("clipboard.invite.close").tap()
        XCTAssertFalse(element("clipboard.invitePrompt").exists)
        let more = try reveal("home.more.scroll")
        assertHit(more)
        more.tap()
        XCTAssertTrue(element("search.field").waitForExistence(timeout: 10))
    }

    func testWidthChangePreservesTheVisibleProductAnchor() throws {
        try launch()
        // 第 4 批新稿：该用例要 feed.0 作锚点行（顶边在视口内），不点按，用原判据不多滑
        let anchor = try reveal("home.product.feed.0", forTap: false)
        let offset = anchor.frame.minY - element("home.list").frame.minY
        HomeUITestSignalNames.post("com.couli.app.debug.uitest.home-visual.width-840")
        UIWait.until("同一实例完成宽度变化", ceiling: 5) {
            self.element("home.visual.width").value as? String == "840"
        }
        XCTAssertTrue(anchor.exists)
        XCTAssertEqual(anchor.frame.minY - element("home.list").frame.minY, offset, accuracy: 3)
        HomeUITestSignalNames.post("com.couli.app.debug.uitest.home-visual.width-390")
        UIWait.until("回到窄屏", ceiling: 5) { self.element("home.visual.width").value as? String == "390" }
        XCTAssertEqual(anchor.frame.minY - element("home.list").frame.minY, offset, accuracy: 3)
    }
}
