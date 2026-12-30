import XCTest

/// APP-06v-a 读屏顺序、读屏名、命中区与 200% 可达（brief §4.2–4.4）。真实 App + 注入的 visualCards 卡（见 ProductVisualUITestSupport）。
/// 无障碍树顺序是读屏遍历的近似；交回另附实机 VoiceOver 记录（实现方补）。
@MainActor
final class ProductVisualAccessibilityUITests: XCTestCase, ProductVisualUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// #24 test-change：F-PROD-05、B4-02。优惠明细与价格说明分别用两个入口，读屏按主卡顺序。
    func testReadingOrderFollowsArtboard() throws {
        let app = try launchProduct(visualCard("tb_coupon_range"))
        let items = try readingOrder(app)
        keep(items, "product-reading-order")
        // #24 test-change：系统返回键可能朗读来源页标题。用导航栏中唯一的真实按钮核对次序及读屏名。
        let back = app.productBack
        XCTAssertTrue(back.isHittable)
        let backName = back.label
        XCTAssertTrue(["搜索", "返回"].contains(backName))
        let backID = back.identifier
        let steps: [(String, (ProductVisualA11yItem) -> Bool)] = [
            ("返回", { $0.type == .button && $0.id == backID && $0.label == backName }),
            ("导航标题", { $0.label == "商品详情" }),
            ("头图", { $0.type == .image && $0.label.hasPrefix("商品图片，") }),
            ("价格", { $0.label.contains("46.78") }),
            ("券明细", { $0.id == "product.coupon" && $0.label.contains("10 元") }),
            ("预估返", { $0.id == "product.info" && $0.label.contains("预估返") && $0.label.contains("1.23") }),
            ("来源 + 标题", { $0.label.contains("全脂纯牛奶") && !$0.label.hasPrefix("商品图片") }),
            ("店铺", { $0.label.contains("乳品生活旗舰店") }),
            ("问问 AI", { $0.type == .button && $0.label.contains("问问 AI") }),
            ("主按钮", { $0.id == "product.buy" }),
        ]
        for hidden in ["56.78", "45.55", "取价", "确认收货后随联盟月度结算入账"] {
            XCTAssertFalse(items.contains { $0.label.contains(hidden) }, "额外说明只在点开时出现")
        }
        var previous = -1
        var previousName = ""
        for (name, match) in steps {
            let index = try XCTUnwrap(items.firstIndex(where: match), "读屏树里找不到「\(name)」")
            XCTAssertGreaterThan(index, previous, "「\(name)」应在「\(previousName)」之后")
            previous = index
            previousName = name
        }
        let rebate = try XCTUnwrap(items.first { $0.label.contains("预估返") && $0.label.contains("1.23") })
        XCTAssertTrue(rebate.label.contains("以结算为准"), "区间返利读完整句（含「以结算为准」）：\(rebate.label)")
        let title = try XCTUnwrap(items.first { $0.label.contains("全脂纯牛奶") && !$0.label.hasPrefix("商品图片") })
        XCTAssertTrue(title.label.hasPrefix("淘宝"), "来源在前、与标题合为一项：\(title.label)")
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

    /// #24 test-change：BR-PRICE-08/14 D-31。进页下架只留提示与搜索，旧报价、标题、底栏都不读。
    func testOffShelfCardReadsStatusAndNoAmounts() throws {
        let app = try launchProduct(visualCard("tb_coupon_range"), extra: ["-CouliFakeDetailStop", "off_shelf"])
        let items = try readingOrder(app)
        keep(items, "product-off-shelf-order")
        let status = try XCTUnwrap(items.firstIndex { $0.label == "商品已下架" })
        let action = try XCTUnwrap(items.firstIndex { $0.id == "product.stopped.similar" })
        XCTAssertLessThan(status, action)
        XCTAssertEqual(items[action].label, "搜相似商品")
        for hidden in ["46.78", "56.78", "1.23", "2.34", "45.55", "有券", "全脂纯牛奶", "问问 AI"] {
            XCTAssertFalse(items.contains { $0.label.contains(hidden) }, hidden)
        }
        XCTAssertFalse(node(app, "product.buy").exists)
        XCTAssertFalse(node(app, "product.title").exists)
        XCTAssertFalse(node(app, "product.gallery").exists)
    }

    /// §4.3：用真实购买前后两种页面验证返回、问 AI、购买、搜相似的 44pt 命中区。
    func testHitTargetsAre44AndSimilarExtendedEdgesWork() throws {
        for edge in [CGFloat(0.06), 0.94] {
            let app = try launchProduct(visualCard("pdd_coupon", overrides: ["link_id": "t-unpromoted"]),
                                        extra: ["-CouliFakePlatformStatus", "pdd=on"])
            let buy = node(app, "product.buy")
            XCTAssertGreaterThanOrEqual(buy.frame.height, 44 - 0.01)
            XCTAssertGreaterThanOrEqual(buy.frame.width, 44 - 0.01)
            XCTAssertFalse(buy.frame.intersects(node(app, "product.askAI").frame))
            buy.tap()
            XCTAssertTrue(node(app, "product.stopped.similar").waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(node(app, "product.stopped.reason").label, "这件商品暂无返利")
            let targets = ["返回": app.productBack, "问问 AI": node(app, "product.askAI"),
                           "搜相似商品": node(app, "product.stopped.similar")]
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
            let similar = node(app, "product.stopped.similar")
            similar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: edge)).tap()
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10), "点【搜相似商品】边缘（\(edge)）没有去搜索")
            XCTAssertEqual(field.value as? String, "云朵柔 抽纸 3 层 × 120 抽 24 包 家用整箱", "原样标题去搜索")
            app.terminate()
        }
    }

    /// §4.4：≥200%（AX3）× 320 宽：页面能滚到底（说明区可见）、主按钮始终在屏内且可点（点了进入购买流程）。
    func testLargeTextNarrowScreenScrollsToBottomAndBuyStaysTappable() throws {
        let app = try launchProduct(visualCard("jd_no_coupon_single"), extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            "-CouliDebugLayoutWidth", "320",
        ])
        let info = node(app, "product.info")
        // #24 test-change：SE 大字号时原先起点（全屏 59%）落在固定购买栏里。按实际滚动区域拖动。
        let visible = try productViewport(app)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let upper = origin.withOffset(CGVector(dx: visible.midX, dy: visible.minY + visible.height * 0.23))
        let lower = origin.withOffset(CGVector(dx: visible.midX, dy: visible.minY + visible.height * 0.77))
        for _ in 0..<8 where !info.isHittable {
            let goBack = info.frame.midY < visible.midY
            let (start, end) = goBack ? (upper, lower) : (lower, upper)
            start.press(forDuration: 0.06, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.16)
        }
        XCTAssertTrue(info.isHittable, app.debugDescription)
        info.tap()
        XCTAssertTrue(node(app, "product.disclaimer").waitForExistence(timeout: 6))
        node(app, "product.info.done").tap()
        let last = node(app, "product.feedback")
        for _ in 0..<12 where !last.isHittable || last.frame.maxY > visible.maxY + 0.5 {
            lower.press(forDuration: 0.06, thenDragTo: upper, withVelocity: .fast, thenHoldForDuration: 0)
        }
        XCTAssertTrue(last.isHittable, "200% 下可滚到末尾反馈入口")
        XCTAssertLessThanOrEqual(last.frame.maxY, visible.maxY + 0.5, "完整反馈入口应在固定栏上方")
        let buy = node(app, "product.buy")
        XCTAssertTrue(buy.isHittable, "主按钮被遮住")
        XCTAssertTrue(app.frame.contains(buy.frame), "主按钮在屏幕内")
        XCTAssertTrue(buy.label.contains("2.34"), "按钮读名保留完整金额：\(buy.label)")
        buy.tap()
        XCTAssertTrue(node(app, "purchase.opening").waitForExistence(timeout: 5), "200% 下主按钮点不动")
    }

    private func productViewport(_ app: XCUIApplication) throws -> CGRect {
        let bar = app.navigationBars["商品详情"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 6))
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 6))
        let visible = scroll.frame.intersection(app.frame)
        let top = max(visible.minY, bar.frame.maxY)
        let bottom = min(visible.maxY, node(app, "product.askAI").frame.minY)
        XCTAssertGreaterThan(bottom - top, 44, "底栏未遮住整个商品区")
        return CGRect(x: visible.minX, y: top, width: visible.width, height: bottom - top)
    }
}
