import DesignSystem
@testable import Home
import HomeCore
import SnapshotTesting
import SwiftUI
import XCTest

/// BR-TEXT-26，弹窗原生图层首帧与同一载荷开启减弱动态效果时的静态图。
@MainActor
final class HomePopupMotionSnapshotTests: XCTestCase {
    override func setUp() {
        HomeColorBlockImages.install()
    }

    override func tearDown() {
        HomeColorBlockImages.uninstall()
    }

    private struct Once: HomeImageLoader {
        let bitmap: UIImage

        func load(_: String) async -> Bool {
            XCTFail("不应再请求已就绪的图片")
            return false
        }

        func loadPopup(_ url: String) async -> (any HomePopupImage)? {
            HomePopupBitmap(url: url, image: bitmap)
        }
    }

    func testReadyWideImageSurvivesNoStoreAndNeedsNoSecondRequest() async throws {
        let sample = try HomeMotionFixture()
        let tile = try XCTUnwrap(UIImage(data: HomeColorBlockImages.png(for: HomeMotionFixture.image)))
        let bitmap = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 160)).image { _ in
            tile.draw(in: CGRect(x: 0, y: 0, width: 320, height: 160))
        }
        let popup = try await sample.popup(images: Once(bitmap: bitmap))
        let owner = HomePopupArtwork(popup: popup, reducedMotion: true)
        XCTAssertEqual(owner.aspect, 0.5)
        XCTAssertEqual(HomePopupView.frameSize(in: CGSize(width: 390, height: 844), aspect: owner.aspect),
                       CGSize(width: 326, height: 163))
        let view = HomePopupView(popup: popup, onClose: {}, onTap: {}, artwork: owner)
        _ = await HomeShot.capture(view, height: 844, expect: [HomeImageExpectation(url: popup.image)])
        XCTAssertTrue(HomeColorBlockImages.served.isEmpty)
        XCTAssertTrue(HomeColorBlockImages.unexpected.isEmpty)
    }

    func testFirstFrame() async throws {
        try await check(reduced: false)
    }

    func testStaticFallback() async throws {
        try await check(reduced: true)
    }

    private func check(reduced: Bool, testName: String = #function) async throws {
        let sample = try HomeMotionFixture().freezePositionAtStart()
        let popup = try await sample.popup()
        let cache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 0)
        let store = HomePopupAnimations(cache: cache)
        await store.prepare(sample.source) { _ in sample.response() }?.value
        // layer.render 只截模型层。用逐帧引擎绘制首帧，App 窗口测试另查默认引擎的实际显示。
        let owner = HomePopupArtwork(popup: popup, store: store, reducedMotion: reduced, engine: .mainThread)
        XCTAssertEqual(owner.file == nil, reduced)
        let view = HomePopupView(popup: popup, onClose: {}, onTap: {}, artwork: owner)
            .background(CouliColor.backgroundCanvas)
            // 整页实测覆盖系统安全区。局部截图不随模拟机刘海高度上下偏移。
            .ignoresSafeArea()
        let picture = HomeImageExpectation(url: popup.image)
        let image = await HomeShot.capture(view, width: 390, height: 844,
                                           expect: reduced ? [picture] : [], stable: true)
        if !reduced {
            XCTAssertEqual(HomePixelScan.counts([picture], in: image), [0])
            let bitmap = try XCTUnwrap(image.cgImage)
            let bytes = HomePixelScan.rgba(bitmap)
            let offset = 4 * (bitmap.height / 2 * bitmap.width + bitmap.width / 2)
            // 丝带穿过画布中心。播放器没画首帧时不能录下空白基准。
            XCTAssertEqual(Int(bytes[offset]), 255, accuracy: 4)
            XCTAssertEqual(Int(bytes[offset + 1]), 214, accuracy: 4)
            XCTAssertEqual(Int(bytes[offset + 2]), 113, accuracy: 4)
        }
        guard (testRun?.failureCount ?? 0) == 0 else { return }
        let recording = ProcessInfo.processInfo.environment["COULI_RECORD_SNAPSHOTS"] == "1"
        withSnapshotTesting(record: recording ? .missing : .never) {
            assertSnapshot(of: image, as: .image(precision: 0.99, perceptualPrecision: 0.98),
                           named: reduced ? "fallback" : "first", testName: testName)
        }
        XCTAssertEqual(HomeColorBlockImages.unexpected, [])
    }
}
