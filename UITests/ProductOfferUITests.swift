import XCTest

@MainActor
final class ProductOfferUITests: XCTestCase, ProductVisualUITest, TradeUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    private func photos(_ files: [String]) -> [[String: String]] {
        files.map { ["url": "https://img.example.test/product-v/\($0).png"] }
    }

    private func nextPhoto(_ element: XCUIElement) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: 0.46))
        let end = element.coordinate(withNormalizedOffset: CGVector(dx: 0.11, dy: 0.46))
        start.press(forDuration: 0.06, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.08)
    }

    func testGalleryKeepsSelectedPhotoAfterPreviewAndDoesNotOfferSaving() throws {
        let images = photos(["main", "next", "next", "third"])
        let app = try launchProduct(visualCard("tb_coupon_range", overrides: [
            "image": try XCTUnwrap(images[0]["url"]), "images": images,
        ]))
        let photo = node(app, "product.image.loaded")
        XCTAssertTrue(photo.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(photo.label.contains("第 1 张，共 3 张"), photo.label)
        nextPhoto(photo)
        XCTAssertTrue(UIWait.until("翻到商品图 2", ceiling: 6) {
            photo.exists && photo.label.contains("第 2 张，共 3 张")
        })
        save(app, "gallery-second")
        photo.tap()
        let caption = node(app, "product.gallery.caption")
        XCTAssertTrue(caption.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(caption.label, "商品图 2")
        XCTAssertTrue(node(app, "share.preview.page.1").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["保存这张"].exists)
        save(app, "gallery-full")
        nextPhoto(app)
        XCTAssertTrue(UIWait.until("大图翻到第 3 张", ceiling: 6) { caption.label == "商品图 3" })
        node(app, "web.images.close").tap()
        XCTAssertTrue(UIWait.until("退出大图后头图保持在第 3 张", ceiling: 6) {
            photo.exists && photo.label.contains("第 3 张，共 3 张")
        })
        XCTAssertTrue(node(app, "product.buy").isEnabled)
        save(app, "gallery-return")
    }

    func testRetryIsLimitedToFailedPhoto() throws {
        let images = photos(["main", "second-try"])
        let app = try launchProduct(visualCard("tb_coupon_range", overrides: [
            "image": try XCTUnwrap(images[0]["url"]), "images": images,
        ]))
        let photo = node(app, "product.image.loaded")
        nextPhoto(photo)
        let failed = node(app, "product.image.failed")
        XCTAssertTrue(failed.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(node(app, "product.buy").isEnabled)
        save(app, "gallery-retry")
        failed.tap()
        XCTAssertTrue(UIWait.until("只重试第二张图", ceiling: 7) {
            photo.exists && photo.label.contains("第 2 张，共 2 张")
        })
        XCTAssertFalse(node(app, "product.loading").exists)
        XCTAssertTrue(node(app, "product.buy").isEnabled)
        save(app, "gallery-restored")
    }
}

extension ProductOfferUITests {
    func testCouponAndRebateInfoAreIndependent() throws {
        let app = try launchProduct(visualCard("tb_coupon_range", overrides: [
            "coupon_end_at": "2032-12-31T23:59:59+08:00", "price_spec_hint": "spec_uncertain",
        ]))
        let coupon = node(app, "product.coupon")
        XCTAssertTrue(coupon.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(coupon.label.contains("10 元") && coupon.label.contains("2032-12-31 23:59 前有效"), coupon.label)
        XCTAssertTrue(app.staticTexts["规格以下单页为准"].exists)
        XCTAssertFalse(node(app, "product.disclaimer").exists)
        XCTAssertFalse(node(app, "product.fetchedAt").exists)
        XCTAssertFalse(node(app, "coupon.final").exists)
        save(app, "offer-coupon")
        coupon.tap()
        XCTAssertTrue(node(app, "coupon.final").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(node(app, "coupon.pre_coupon").label, "券前价，56.78 元")
        XCTAssertEqual(node(app, "coupon.coupon").label, "优惠券，负 10 元")
        XCTAssertEqual(node(app, "coupon.final").label, "券后价，46.78 元")
        XCTAssertTrue(node(app, "coupon.expiry").label.contains("2032-12-31 23:59"))
        XCTAssertFalse(node(app, "product.disclaimer").exists)
        save(app, "offer-breakdown")
        node(app, "coupon.done").tap()
        let info = node(app, "product.info")
        XCTAssertTrue(info.waitForExistence(timeout: 6), app.debugDescription)
        info.tap()
        XCTAssertTrue(node(app, "product.disclaimer").waitForExistence(timeout: 5))
        XCTAssertFalse(node(app, "coupon.final").exists)
        save(app, "offer-rebate")
        node(app, "product.info.done").tap()
        XCTAssertTrue(node(app, "product.buy").waitForExistence(timeout: 6))
        XCTAssertTrue(node(app, "product.buy").isEnabled)
    }

    func testPDDTermsAtLargeTextAndNarrowWidth() throws {
        let app = try launchProduct(visualCard("pdd_coupon", overrides: ["price_spec_hint": "price_from"]),
                                    extra: ["-CouliFakePlatformStatus", "pdd=on", "-CouliDebugLayoutWidth", "320",
                                            "-UIPreferredContentSizeCategoryName",
                                            "UICTContentSizeCategoryAccessibilityL"])
        let coupon = node(app, "product.coupon")
        XCTAssertTrue(coupon.waitForExistence(timeout: 7))
        XCTAssertFalse(coupon.label.contains("前有效"))
        XCTAssertFalse(app.staticTexts["规格以下单页为准"].exists)
        let names = try readingOrder(app).map(\.label)
        XCTAssertTrue(names.contains { $0.contains("12.34 元 起") }, "\(names)")
        save(app, "offer-pdd")
        coupon.tap()
        let final = node(app, "coupon.final")
        XCTAssertTrue(final.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(node(app, "coupon.pre_coupon").label, "拼单券前价，15.34 元")
        XCTAssertEqual(final.label, "拼单券后价，12.34 元")
        XCTAssertFalse(node(app, "coupon.expiry").exists)
        save(app, "offer-pdd-breakdown")
        node(app, "coupon.close").tap()
        XCTAssertTrue(coupon.waitForExistence(timeout: 6))
    }

    func testNoCouponJDShowsPLUSTermButNoFakeDeadline() throws {
        let app = try launchProduct(visualCard("jd_no_coupon_single", overrides: [
            "coupon_end_at": "2032-01-01T00:00:00+08:00",
        ]))
        XCTAssertFalse(node(app, "product.coupon").exists)
        XCTAssertTrue(app.staticTexts["PLUS 会员购买部分商品可能无返利"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(node(app, "coupon.expiry").exists)
        save(app, "offer-jd")
    }
}

extension ProductOfferUITests {
    private func visibleShop(_ app: XCUIApplication, interactive: Bool = true) -> XCUIElement {
        let item = node(app, interactive ? "product.shop.enter" : "product.shop")
        for _ in 0..<4 {
            if item.exists, item.isHittable {
                break
            }
            app.swipeUp()
        }
        XCTAssertTrue(item.exists && item.isHittable, app.debugDescription)
        return item
    }

    func testTMallStoreRequiresAuthorizationAndDisallowsPlainJump() throws {
        let app = try launchProduct(visualCard("tb_coupon_range", overrides: [
            "shop_type": "tmall", "shop_entry": true, "sales_text": "test-sales",
        ]), extra: ["-CouliFakeShopOutcome", "auth"])
        let item = visibleShop(app)
        XCTAssertFalse(node(app, "product.sales").exists)
        XCTAssertEqual(item.label, "天猫店铺，乳品生活旗舰店，进店")
        XCTAssertTrue(item.frame.height >= 44)
        XCTAssertTrue(node(app, "product.title").label.contains("天猫"))
        save(app, "shop-tmall")
        item.tap()
        XCTAssertTrue(node(app, "purchase.auth.go").waitForExistence(timeout: 7), app.debugDescription)
        app.buttons["关闭"].firstMatch.tap()
        XCTAssertTrue(node(app, "purchase.auth.retry").waitForExistence(timeout: 7))
        XCTAssertTrue(app.buttons["关闭"].firstMatch.isHittable)
        XCTAssertFalse(node(app, "purchase.auth.cancel").exists)
        XCTAssertFalse(node(app, "purchase.auth.noRebate").exists)
        save(app, "shop-declined")
        node(app, "purchase.auth.retry").tap()
        XCTAssertTrue(node(app, "purchase.auth.go").waitForExistence(timeout: 7))
        XCTAssertFalse(node(app, "purchase.jumpTip").exists)
    }

    func testPddStoreScoresSalesAndNoEntryAtLargeType() throws {
        let app = try launchProduct(visualCard("pdd_coupon", overrides: [
            "sales_text": "2.7万+", "shop_name": "云朵柔旗舰店", "shop_entry": false,
            "shop_scores": [["key": "desc", "value": "高"], ["key": "serv", "value": "中"],
                            ["key": "lgst", "value": "高"], ["key": "level", "value": "5.0"]],
        ]), extra: ["-CouliFakePlatformStatus", "pdd=on", "-CouliDebugLayoutWidth", "320",
                    "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        let item = visibleShop(app, interactive: false)
        XCTAssertEqual(item.label, "拼多多店铺，云朵柔旗舰店，描述 高，服务 中，物流 高")
        XCTAssertEqual(node(app, "product.sales").label, "销量（以平台返回为准）2.7万+")
        XCTAssertFalse(node(app, "product.shop.enter").exists)
        XCTAssertLessThanOrEqual(item.frame.width, 320)
        save(app, "shop-pdd")
    }

    func testJDShopOpeningFailureStaysOnDetailAndCanRetry() throws {
        let app = try launchProduct(visualCard("jd_no_coupon_single", overrides: [
            "shop_name": "家居生活自营店", "shop_entry": true, "shop_scores": [["key": "level", "value": "4.90"]],
        ]), extra: ["-CouliFakePlatformStatus", "jd=on", "-CouliFakeShopOutcome", "unavailable"])
        let item = visibleShop(app)
        XCTAssertEqual(item.label, "京东店铺，家居生活自营店，进店，店铺等级 4.90")
        for _ in 0..<2 {
            item.tap()
            let toast = app.staticTexts["暂时不能进入这家店铺"].firstMatch
            XCTAssertTrue(toast.waitForExistence(timeout: 8), app.debugDescription)
            save(app, "shop-error")
            XCTAssertTrue(UIWait.until("进店提示消失", ceiling: 10) { !toast.exists })
            XCTAssertTrue(item.isHittable)
            XCTAssertFalse(node(app, "purchase.jumpTip").exists)
        }
    }

    func testBlockedStoreOffersSupportOnly() throws {
        let app = try launchProduct(visualCard("tb_coupon_range", overrides: ["shop_entry": true]),
                                    extra: ["-CouliFakeShopOutcome", "blocked"])
        visibleShop(app).tap()
        XCTAssertTrue(node(app, "purchase.notice.contact").waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(node(app, "purchase.notice.later").exists)
        XCTAssertFalse(node(app, "purchase.notice.noRebate").exists)
        save(app, "shop-blocked")
    }
}

extension ProductOfferUITests {
    func testUnknownTitleOffersBlankSearchAndNoPurchase() throws {
        let app = try launchProduct(visualCard("tb_coupon_range"),
                                    extra: ["-CouliFakeDetailStop", "untitled", "-CouliDebugLayoutWidth", "320",
                                            "-UIPreferredContentSizeCategoryName",
                                            "UICTContentSizeCategoryAccessibilityL"])
        XCTAssertEqual(node(app, "product.stopped.reason").label, "这件商品暂无返利")
        let search = node(app, "product.stopped.similar")
        XCTAssertEqual(search.label, "用商品名搜索")
        XCTAssertFalse(node(app, "product.buy").exists)
        XCTAssertFalse(node(app, "product.askAI").exists)
        XCTAssertFalse(node(app, "product.header").exists)
        save(app, "no-title-search")
        XCTAssertTrue(try PurchaseVisualLog.read(app).opens.isEmpty)
        search.tap()
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 7))
        XCTAssertFalse((field.value as? String)?.contains("visual") == true)
        XCTAssertFalse(node(app, "purchase.opening").exists)
    }

    func testJDDeniedKeepsTitleAndSearchButNeverOpensExternalLink() throws {
        let app = try launchProduct(visualCard("jd_no_coupon_single", overrides: ["link_id": "t-jd-denied"]),
                                    extra: ["-CouliFakePlatformStatus", "jd=on"])
        node(app, "product.buy").tap()
        let search = node(app, "product.stopped.similar")
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(node(app, "product.stopped.title").label.contains("保温杯"))
        XCTAssertEqual(node(app, "product.stopped.reason").label, "京东这个商品暂不支持返利")
        XCTAssertFalse(node(app, "purchase.notice.noRebate").exists)
        XCTAssertFalse(node(app, "purchase.notice").exists)
        XCTAssertFalse(node(app, "product.buy").exists)
        XCTAssertFalse(node(app, "product.shop").exists)
        XCTAssertTrue(search.isHittable)
        save(app, "jd-unsupported")
        let log = try PurchaseVisualLog.read(app)
        XCTAssertEqual(log.opens.count, 1)
        XCTAssertTrue(log.jumps.isEmpty)
        search.tap()
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertTrue((field.value as? String)?.contains("保温杯") == true)
        XCTAssertFalse(node(app, "purchase.opening").exists)
        XCTAssertFalse(node(app, "purchase.notice").exists)
    }

    func testInitialUnpromotedWithoutItemDoesNotGuessTitle() throws {
        let app = try launchProduct(visualCard("tb_coupon_range"), extra: ["-CouliFakeDetailStop", "30148"])
        XCTAssertEqual(node(app, "product.stopped.reason").label, "这件商品暂无返利")
        XCTAssertEqual(node(app, "product.stopped.similar").label, "用商品名搜索")
        XCTAssertFalse(node(app, "product.stopped.title").exists)
        XCTAssertFalse(node(app, "product.buy").exists)
        XCTAssertTrue(try PurchaseVisualLog.read(app).opens.isEmpty)
        save(app, "initial-unsupported")
    }
}
