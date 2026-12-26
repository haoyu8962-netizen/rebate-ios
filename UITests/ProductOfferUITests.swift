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
