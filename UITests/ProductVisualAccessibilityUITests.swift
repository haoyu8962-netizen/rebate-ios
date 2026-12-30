import XCTest

/// APP-06v-a 读屏顺序、读屏名、命中区与 200% 可达（brief §4.2–4.4）。真实 App + 注入的 visualCards 卡（见 ProductVisualUITestSupport）。
/// 无障碍树顺序是读屏遍历的近似；交回另附实机 VoiceOver 记录（实现方补）。
@MainActor
final class ProductVisualAccessibilityUITests: XCTestCase, ProductVisualUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// §4.2，R4 首屏：返回 → 标题 → 头图 → 价格 → 券入口 → 预估返（含「以结算为准」整句）→ 说明入口 → 来源 + 标题（一项）
    /// → 问问 AI（商品信息卡内）→ 店铺 → 主按钮；固定底栏排在内容之后。券前在优惠说明；预估返后、取价与入账句都不显示。
    func testReadingOrderFollowsArtboard() throws {
        let app = try launchProduct(visualCard("tb_coupon_range"))
        let items = try readingOrder(app)
        keep(items, "product-reading-order")
        let steps: [(String, (ProductVisualA11yItem) -> Bool)] = [
            ("返回", { $0.type == .button && $0.label == "返回" }),
            ("导航标题", { $0.label == "商品详情" }),
            ("头图", { $0.type == .image && $0.label.hasPrefix("商品图片，") }),
            ("价格", { $0.label.contains("46.78") }),
            ("券入口", { $0.type == .button && $0.id == "product.coupon" }),
            ("预估返", { $0.label.contains("预估返") && $0.label.contains("1.23") }),
            ("说明入口", { $0.type == .button && $0.id == "product.rebateInfo" }),
            ("来源 + 标题", { $0.label.contains("全脂纯牛奶") && !$0.label.hasPrefix("商品图片") }),
            ("问问 AI", { $0.type == .button && $0.label.contains("问问 AI") }),
            ("店铺", { $0.label.contains("乳品生活旗舰店") }),
            ("主按钮", { $0.id == "product.buy" }),
        ]
        var previous = -1
        var previousName = ""
        for (name, match) in steps {
            let index = try XCTUnwrap(items.firstIndex(where: match), "读屏树里找不到「\(name)」")
            // 预估返与说明入口允许做成同一个按钮；其余必须严格在后
            let mergeable = previousName == "预估返" && name == "说明入口"
            if mergeable {
                XCTAssertGreaterThanOrEqual(index, previous, "「\(name)」不能读在「\(previousName)」之前")
            } else {
                XCTAssertGreaterThan(index, previous, "「\(name)」应在「\(previousName)」之后")
            }
            previous = index
            previousName = name
        }
        let rebate = try XCTUnwrap(items.first { $0.label.contains("预估返") && $0.label.contains("1.23") })
        XCTAssertTrue(rebate.label.contains("以结算为准"), "区间返利读完整句（含「以结算为准」）：\(rebate.label)")
        let title = try XCTUnwrap(items.first { $0.label.contains("全脂纯牛奶") && !$0.label.hasPrefix("商品图片") })
        XCTAssertTrue(title.label.hasPrefix("淘宝"), "来源在前、与标题合为一项：\(title.label)")
        for term in ["56.78", "45.55", "返后", "取价", "单件计算", "确认收货后随联盟月度结算入账"] {
            XCTAssertFalse(items.contains { $0.label.contains(term) }, "首屏不读「\(term)」")
        }
        XCTAssertFalse(items.contains { $0.label == "有券" }, "券入口代替「有券」标签")
    }

    /// 真实点按两个入口：「优惠明细」依次读标题、券前价、优惠券、券后价、本平台领券说明，不再承诺购买时自动带券；
    /// 两处都不读预估返后、取价与入账；【知道了】关闭后购买仍可点。
    func testCouponAndRebateInfoOpenByTouchAndReturnToDetail() throws {
        let app = try launchProduct(visualCard("tb_coupon_range"))
        try tapEntry(app, "product.coupon")
        XCTAssertTrue(node(app, "product.couponSheet").exists)
        let labels = try readingOrder(app).map(\.label)
        // 只在弹层的标题与【知道了】之间找：详情页的主价和券入口也含「券后」「优惠明细」，不能拿来顶替
        let title = try XCTUnwrap(labels.firstIndex(of: "优惠明细"), "弹层标题应为「优惠明细」：\(labels)")
        let close = try XCTUnwrap(labels[title...].firstIndex(of: "知道了"), "标题之后缺【知道了】：\(labels)")
        let sheet = labels[title..<close]
        let rows = try [("券前价", "56.78"), ("优惠券", "10"), ("券后价", "46.78")].map { name, amount in
            // 行名与金额可以是一项，也可以是相邻两项
            let first = sheet.indices.first { sheet[$0].hasPrefix(name) && (sheet[$0].contains(amount)
                    || (sheet.indices.contains($0 + 1) && sheet[$0 + 1].contains(amount))) }
            return try XCTUnwrap(first, "优惠明细缺「\(name) \(amount)」：\(labels)")
        }
        XCTAssertLessThan(rows[0], rows[1], "券前价应读在优惠券之前：\(labels)")
        XCTAssertLessThan(rows[1], rows[2], "优惠券应读在券后价之前：\(labels)")
        let terms = try XCTUnwrap(sheet.firstIndex(of: "在淘宝领券后，结算时核对抵扣金额。"),
                                  "缺淘宝的领券说明：\(labels)")
        XCTAssertLessThan(rows[2], terms, "领券说明应读在三项价格之后：\(labels)")
        XCTAssertFalse(sheet.contains { $0.contains("拼单") }, "淘宝商品不读拼多多的说明：\(labels)")
        XCTAssertFalse(labels.contains { $0.contains("自动带上") }, "不再承诺购买时自动带券：\(labels)")
        assertNoRetiredText(labels)
        try closeSheet(app)
        XCTAssertFalse(node(app, "product.couponSheet").exists)

        try tapEntry(app, "product.rebateInfo")
        try assertNoRetiredText(readingOrder(app).map(\.label))
        try closeSheet(app)
        XCTAssertTrue(node(app, "product.askAI").isHittable)
        XCTAssertTrue(try PurchaseVisualLog.read(app).opens.isEmpty, "看说明不触发购买")
    }

    /// BR-PRICE-09、11 与 BR-PRICE-03 细则：正常报价的详情和它的二级页都不出现。
    private func assertNoRetiredText(_ labels: [String]) {
        for term in ["45.55", "返后", "取价", "确认收货后随联盟月度结算入账"] {
            XCTAssertFalse(labels.contains { $0.contains(term) }, "不能读出「\(term)」：\(labels)")
        }
    }

    private func tapEntry(_ app: XCUIApplication, _ id: String) throws {
        let entry = app.buttons[id].firstMatch
        for _ in 0..<12 where !(entry.exists && entry.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(entry.exists && entry.isHittable, "\(id) 可点")
        XCTAssertGreaterThanOrEqual(entry.frame.width, 44 - 0.01)
        XCTAssertGreaterThanOrEqual(entry.frame.height, 44 - 0.01)
        XCTAssertFalse(app.buttons["知道了"].exists)
        entry.tap()
        XCTAssertTrue(app.buttons["知道了"].firstMatch.waitForExistence(timeout: 5), "点 \(id) 没有打开说明")
    }

    private func closeSheet(_ app: XCUIApplication) throws {
        let close = app.buttons["知道了"].firstMatch
        for _ in 0..<6 where !(close.exists && close.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(close.exists && close.isHittable, "【知道了】可点")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "说明没有关闭")
        XCTAssertTrue(node(app, "product.buy").isHittable, "关闭后购买仍可点")
    }

    /// §2.2：头图一项「商品图片，{商品名}」、图片角色；推广角标原文读在图名之前（G-D04）。
    func testHeroIsOneImageAndAdLabelIsReadBeforeIt() throws {
        var app = try launchProduct(visualCard("tb_coupon_range"))
        var items = try readingOrder(app)
        let heroes = items.filter { $0.label.hasPrefix("商品图片，") || $0.label.contains("商品图片，") }
        XCTAssertEqual(heroes.count, 1, "头图只读一次")
        XCTAssertEqual(heroes.first?.type, .image, "头图是图片角色")
        XCTAssertEqual(heroes.first?.label, "商品图片，全脂纯牛奶 250ml × 24 盒 整箱装 早餐奶 学生奶")
        app.terminate()

        app = try launchProduct(visualCard("ad_label"))
        items = try readingOrder(app)
        keep(items, "product-ad-label-order")
        let hero = try XCTUnwrap(items.firstIndex { $0.label.contains("商品图片，") })
        let adIndex = try XCTUnwrap(items.firstIndex { $0.label.contains("广告 · 平台原文") }, "角标原文要可读")
        XCTAssertLessThanOrEqual(adIndex, hero, "角标读在头图名之前")
        if adIndex == hero, let ad = items[hero].label.range(of: "广告 · 平台原文"),
           let name = items[hero].label.range(of: "商品图片，") {
            XCTAssertLessThan(ad.lowerBound, name.lowerBound, "合并为一项时角标在前")
        }
        XCTAssertEqual(items.filter { $0.label.contains("广告 · 平台原文") }.count, 1, "角标只读一次")
    }

    /// D-31：进页即下架时只读原因和纠错动作，旧标题仅用于主动搜索。
    func testOffShelfCardReadsStatusAndNoAmounts() throws {
        let card = try visualCard("tb_off_shelf")
        let title = try XCTUnwrap(card["title"] as? String)
        let app = try launchProduct(card, recovery: true)
        let items = try readingOrder(app)
        keep(items, "product-off-shelf-order")
        let reason = try XCTUnwrap(items.firstIndex { $0.label == "商品已下架" })
        let action = try XCTUnwrap(items.firstIndex { $0.type == .button && $0.label == "搜相似商品" })
        XCTAssertLessThan(reason, action, "先读原因，再读纠错入口")
        for term in ["46.78", "56.78", "1.23", "2.34", "45.55", "有券", "全脂纯牛奶", "商品图片", "购买", "价格走势"] {
            XCTAssertFalse(items.contains { $0.label.contains(term) }, "进页下架不读「\(term)」")
        }
        for id in ["product.image.loaded", "product.title", "product.buy", "product.share", "product.askAI"] {
            XCTAssertFalse(node(app, id).exists, "进页下架不保留 \(id)")
        }
        let search = node(app, "product.similar")
        XCTAssertTrue(search.isHittable && search.isEnabled)
        XCTAssertGreaterThanOrEqual(search.frame.width, 44 - 0.01)
        XCTAssertGreaterThanOrEqual(search.frame.height, 44 - 0.01)
        search.tap()
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, title, "以注入卡片原名搜索，不得以商品编号代替")
        XCTAssertTrue(try PurchaseVisualLog.read(app).opens.isEmpty, "进页和纠错不触发购买")
    }

    /// §4.3：返回、问问 AI、主按钮、【看看相似商品】命中区 ≥ 44pt、互不重叠；相似商品的上下扩展边真能点到（原卡平台 + 原样标题去搜索）。
    func testHitTargetsAre44AndSimilarExtendedEdgesWork() throws {
        for edge in [CGFloat(0.06), 0.94] {
            let card = try visualCard("pdd_coupon", overrides: ["link_id": "t-compare"])
            let app = try launchProduct(card, extra: ["-CouliFakePlatformStatus", "pdd=on"])
            XCTAssertFalse(node(app, "product.compareReason").exists)
            node(app, "product.buy").tap()
            let dialog = node(app, "purchase.compare")
            XCTAssertTrue(dialog.waitForExistence(timeout: 10))
            dialog.buttons["关闭"].tap()
            XCTAssertTrue(node(app, "product.compareReason").waitForExistence(timeout: 5))
            XCTAssertEqual(try PurchaseVisualLog.read(app).opens.count, 1)
            let targets = ["返回": app.buttons["返回"].firstMatch, "问问 AI": node(app, "product.askAI"),
                           "主按钮": node(app, "product.buy"), "看看相似商品": node(app, "product.similar")]
            for (name, element) in targets {
                XCTAssertTrue(element.exists, "缺「\(name)」")
                XCTAssertGreaterThanOrEqual(element.frame.width, 44 - 0.01, "「\(name)」命中宽 ≥ 44")
                XCTAssertGreaterThanOrEqual(element.frame.height, 44 - 0.01, "「\(name)」命中高 ≥ 44")
            }
            let frames = targets.map { ($0.key, $0.value.frame) }
            for (lhs, lhsFrame) in frames {
                for (rhs, rhsFrame) in frames where lhs < rhs {
                    XCTAssertFalse(lhsFrame.insetBy(dx: 0.5, dy: 0.5).intersects(rhsFrame.insetBy(dx: 0.5, dy: 0.5)),
                                   "「\(lhs)」与「\(rhs)」命中区重叠")
                }
            }
            let similar = node(app, "product.similar")
            similar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: edge)).tap()
            let field = app.textFields["search.field"]
            XCTAssertTrue(field.waitForExistence(timeout: 10), "点【看看相似商品】边缘（\(edge)）没有去搜索")
            XCTAssertEqual(field.value as? String, "云朵柔 抽纸 3 层 × 120 抽 24 包 家用整箱", "原样标题去搜索")
            app.terminate()
        }
    }

    /// §4.4：≥200%（AX3）× 320 宽：说明能打开、滚到【知道了】并关闭，页面能滚到底（价格走势可见）、主按钮始终在屏内且可点（点了进入购买流程）。
    func testLargeTextNarrowScreenScrollsToBottomAndBuyStaysTappable() throws {
        let app = try launchProduct(visualCard("jd_no_coupon_single"), extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            "-CouliDebugLayoutWidth", "320",
        ])
        try tapEntry(app, "product.rebateInfo")
        try closeSheet(app)
        let bottom = node(app, "product.priceTrend.toggle")
        for _ in 0..<12 where !(bottom.exists && bottom.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(bottom.exists && bottom.isHittable, "200% 下滚不到页面底部")
        let buy = node(app, "product.buy")
        XCTAssertTrue(buy.isHittable, "主按钮被遮住")
        XCTAssertTrue(app.frame.contains(buy.frame), "主按钮在屏幕内")
        XCTAssertTrue(buy.label.contains("2.34"), "按钮读名保留完整金额：\(buy.label)")
        buy.tap()
        XCTAssertTrue(node(app, "purchase.opening").waitForExistence(timeout: 5), "200% 下主按钮点不动")
    }
}
