import UIKit
import XCTest

/// BR-TEXT-14，搜索无结果。覆盖 SE 375 × 667，也在其他模拟器按真实窗口尺寸验收，不覆盖设备宽高。
extension SearchSmokeTests {
    private enum FilteredEmptyFailure: Error {
        case requiresSimulator
        case conflictingArguments
        case unsafeClipboardState
        case unexpectedSearchField
        case noVisibleResults
        case unreachableClear
    }

    func testFilteredEmptyCouponClearByTouch() throws {
        try runEmptyCouponFlow(category: .large)
    }

    func testFilteredEmptyCouponClearByTouchAX5() throws {
        try runEmptyCouponFlow(category: .accessibilityExtraExtraExtraLarge)
    }

    func testFilteredEmptyCouponAndPriceClearByTouchAX5() throws {
        try runEmptyCouponFlow(category: .accessibilityExtraExtraExtraLarge, includePrice: true)
    }

    private func runEmptyCouponFlow(category: UIContentSizeCategory, includePrice: Bool = false) throws {
        let app = try launchEmptySearch(category)
        defer { app.terminate() }
        let ax5 = category == .accessibilityExtraExtraExtraLarge
        let prefix = includePrice ? "empty-price" : "empty"
        let tag = "\(prefix)-\(Int(app.frame.width))x\(Int(app.frame.height))-" + (ax5 ? "AX5" : "standard")
        try checkEmptyClipboard(app)
        try typeEmptySearch(app)
        let coupon = element(app, "search.filter.coupon")
        let clear = app.buttons.matching(NSPredicate(format: "label == %@", "清除筛选条件"))
        let sort = element(app, "search.sort.menu")
        let price = element(app, "search.filter.price")
        try verifyEmpty(app, coupon: coupon, filtered: false, tag: tag + "-plain")
        XCTAssertEqual(clear.count, 0)
        let sortTitle = sort.label
        let priceTitle = price.label
        XCTAssertFalse(sortTitle.isEmpty)
        XCTAssertFalse(priceTitle.isEmpty)
        XCTAssertFalse(price.isSelected)
        XCTAssertEqual(coupon.label, "只看有券")
        XCTAssertTrue(coupon.isEnabled && coupon.isHittable)
        coupon.tap()
        try verifyEmpty(app, coupon: coupon, filtered: true, tag: tag + "-filtered")
        XCTAssertEqual(sort.label, sortTitle)
        XCTAssertEqual(price.label, priceTitle)
        XCTAssertFalse(price.isSelected)
        if includePrice {
            try selectEmptyPrice(app, price: price, coupon: coupon, tag: tag)
            XCTAssertEqual(sort.label, sortTitle)
        }
        try exposeClear(app, clear: clear, allowDrag: ax5, tag: tag)
        XCTAssertEqual(clear.count, 1)
        let action = clear.firstMatch
        XCTAssertTrue(action.isEnabled && action.isHittable)
        XCTAssertEqual(action.label, "清除筛选条件")
        action.tap()
        try verifyEmpty(app, coupon: coupon, filtered: false, tag: tag + "-cleared")
        XCTAssertEqual(clear.count, 0)
        XCTAssertEqual(sort.label, sortTitle)
        XCTAssertEqual(price.label, priceTitle)
        XCTAssertFalse(price.isSelected)
        XCTAssertTrue(coupon.isHittable)
        let summaries = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "当前筛选："))
        XCTAssertEqual(summaries.count, 0)
    }

    private func selectEmptyPrice(_ app: XCUIApplication, price: XCUIElement, coupon: XCUIElement, tag: String) throws {
        XCTAssertTrue(price.isHittable && price.isEnabled)
        price.tap()
        let range = element(app, "search.price.preset.20_50")
        let apply = element(app, "search.price.confirm")
        UIWait.until("价格半屏的 20–50 预设可点", ceiling: 8) {
            range.exists && range.isHittable && range.isEnabled
        }
        XCTAssertEqual(range.label, "20–50")
        range.tap()
        UIWait.until("档位选中后可确认", ceiling: 8) {
            range.isSelected && apply.exists && apply.isEnabled && apply.isHittable
        }
        apply.tap()
        let detail = "当前筛选：只看有券、券后 ¥20–¥50"
        let summary = app.staticTexts.matching(NSPredicate(format: "label == %@", detail)).firstMatch
        UIWait.until("保留有券和完整价格区间", ceiling: 15) {
            !apply.exists && price.exists && price.isSelected && summary.exists
        }
        keepEmptyScreen(app, tag: tag + "-combined")
        XCTAssertEqual(coupon.value as? String, "1")
        XCTAssertEqual(price.label, "券后 ¥20–¥50")
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "none")
        XCTAssertTrue(SegmentedTab.searchPlatformSelected(app, "taobao"))
        let title = NSPredicate(format: "label == %@", "没有找到符合条件的商品")
        XCTAssertTrue(app.staticTexts.matching(title).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["淘宝推荐商品，不受当前关键词和筛选条件限制"].firstMatch.exists)
        XCTAssertFalse(element(app, "search.card.0").exists)
        try checkEmptyClipboard(app)
    }

    private func launchEmptySearch(_ category: UIContentSizeCategory) throws -> XCUIApplication {
        #if targetEnvironment(simulator)
        let extra = [
            "-CouliClipboardImportFixture", "unavailable", "-CouliClipboardDiagnostics",
            "-CouliFakeTradeNoExternal", "-UIPreferredContentSizeCategoryName", category.rawValue,
        ]
        let inherited = XCUIApplication().launchArguments
        let flags = [
            "-CouliClipboardImportFixture",
            "-CouliClipboardDiagnostics",
            "-UIPreferredContentSizeCategoryName",
        ]
        guard !flags.contains(where: { inherited.contains($0) }) else {
            throw FilteredEmptyFailure.conflictingArguments
        }
        // 共用 launch 传入 -CouliFakeLoginServer。仅使用 DebugFakeSearch 已有的 none 空态与两张推荐卡。
        return launch(extra)
        #else
        throw FilteredEmptyFailure.requiresSimulator
        #endif
    }

    private func checkEmptyClipboard(_ app: XCUIApplication) throws {
        let counters = element(app, "clipboard.debug")
        guard app.state == .runningForeground, counters.waitForExistence(timeout: 6),
              counters.label.components(separatedBy: " last=").first == "detect=0 parse=0 writes=0" else {
            throw FilteredEmptyFailure.unsafeClipboardState
        }
    }

    /// 不使用搜索框里按索引找的按钮。输入前只接受空框，输入后只点带提交标识的搜索按钮。
    private func typeEmptySearch(_ app: XCUIApplication) throws {
        let home = element(app, "home.search")
        XCTAssertTrue(home.waitForExistence(timeout: 10) && home.isHittable)
        home.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10) && field.isHittable)
        let value = field.value as? String ?? ""
        guard value.isEmpty || value == field.placeholderValue || value == "搜商品名，或粘贴商品链接" else {
            throw FilteredEmptyFailure.unexpectedSearchField
        }
        field.tap()
        field.typeText("none")
        let submit = app.buttons["search.submit"].firstMatch
        UIWait.until("输入 none 后出现提交按钮", ceiling: 10) {
            field.value as? String == "none" && submit.exists && submit.isHittable
        }
        submit.tap()
    }

    private func verifyEmpty(_ app: XCUIApplication, coupon: XCUIElement, filtered: Bool, tag: String) throws {
        let title = filtered ? "没有找到符合条件的商品" : "没有找到相关商品"
        let detail = filtered ? "当前筛选：只看有券" : "换个关键词，或换个平台试试"
        let opposite = filtered ? "换个关键词，或换个平台试试" : "当前筛选：只看有券"
        let heading = app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch
        let explanation = app.staticTexts.matching(NSPredicate(format: "label == %@", detail)).firstMatch
        UIWait.until("只看有券状态与空态文案一致 \(tag)", ceiling: 15) {
            coupon.exists && coupon.value as? String == (filtered ? "1" : "0") && heading.exists && explanation.exists
        }
        keepEmptyScreen(app, tag: tag)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label == %@", opposite)).firstMatch.exists)
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "none")
        XCTAssertTrue(SegmentedTab.searchPlatformSelected(app, "taobao"))
        XCTAssertTrue(app.staticTexts["看看淘宝的其他商品"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["淘宝推荐商品，不受当前关键词和筛选条件限制"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "search.card.0").exists)
        try checkEmptyClipboard(app)
    }

    /// 只在结果区左右留白内拖动，避开固定的口径说明、推荐卡、输入框和操作按钮。不用坐标点按按钮。
    private func exposeClear(_ app: XCUIApplication, clear: XCUIElementQuery, allowDrag: Bool, tag: String) throws {
        let list = app.scrollViews["search.results"].firstMatch
        let footer = app.scrollViews["search.disclaimerFooter"].firstMatch
        guard list.waitForExistence(timeout: 5), footer.waitForExistence(timeout: 5) else {
            keepEmptyScreen(app, tag: tag + "-missing-results")
            throw FilteredEmptyFailure.noVisibleResults
        }
        let steps = allowDrag ? 8 : 0
        let button = clear.firstMatch
        for step in 0...steps {
            let visible = list.frame.intersection(app.frame)
            let bottom = min(visible.maxY, footer.frame.minY)
            let height = bottom - visible.minY
            guard !visible.isNull, height >= 44, visible.width >= 44, app.state == .runningForeground else {
                keepEmptyScreen(app, tag: tag + "-blocked")
                throw FilteredEmptyFailure.noVisibleResults
            }
            let region = CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: height)
            let frame = button.exists ? button.frame : .null
            if !frame.isNull, frame.width >= 44, frame.height >= 44, button.isEnabled, button.isHittable {
                let target = CGRect(x: frame.midX - 22, y: frame.midY - 22, width: 44, height: 44)
                if region.contains(target) {
                    // AX5 下即使中心 44 × 44 可点，仍需让整个按钮同时避开筛选栏和常驻说明。
                    let fits = region.width >= frame.width && region.height >= frame.height
                    if !allowDrag || region.contains(frame) {
                        keepEmptyScreen(app, tag: tag + "-clear-ready-\(step)", target: frame, viewport: region)
                        return
                    }
                    if !fits || step == steps {
                        keepEmptyScreen(app, tag: tag + "-clear-clipped-\(step)", target: frame, viewport: region)
                        XCTFail("AX5 清除按钮的完整命中框 \(frame) 未落在结果区 \(region) 内")
                        throw FilteredEmptyFailure.unreachableClear
                    }
                }
            }
            guard step < steps else {
                keepEmptyScreen(app, tag: tag + "-unreachable", target: frame, viewport: region)
                throw FilteredEmptyFailure.unreachableClear
            }
            dragEmptyResults(app, in: region, towards: frame)
        }
    }

    private func dragEmptyResults(_ app: XCUIApplication, in region: CGRect, towards frame: CGRect) {
        let distance = frame.isNull ? region.height : frame.midY - region.midY
        let travel = min(region.height * 0.65, max(28, abs(distance)))
        let offset = distance >= 0 ? travel / 2 : -travel / 2
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let margin = region.maxX - app.frame.minX - 8
        let center = region.midY - app.frame.minY
        let start = origin.withOffset(CGVector(dx: margin, dy: center + offset))
        let end = origin.withOffset(CGVector(dx: margin, dy: center - offset))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
    }

    private func keepEmptyScreen(_ app: XCUIApplication, tag: String, target: CGRect? = nil, viewport: CGRect? = nil) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = tag
        shot.lifetime = .keepAlways
        add(shot)
        if let target, let viewport {
            let evidence = XCTAttachment(string: "应用 \(app.frame) 实际结果区 \(viewport) 清除按钮 \(target)")
            evidence.name = tag + "-geometry"
            evidence.lifetime = .keepAlways
            add(evidence)
        }
    }
}
