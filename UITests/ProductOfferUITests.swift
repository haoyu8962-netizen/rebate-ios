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
