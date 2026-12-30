import UIKit
import XCTest

/// 整页使用标准播放器。读取系统实际合成的画面，避免只测到离屏模型层。
@MainActor
final class HomePopupMotionUITests: HomeVisualUITestCase {
    func testReadyAnimationDoesNotObscureCloseOrLoseFocus() throws {
        let url = HomeVisualFiles.root.appendingPathComponent("specs/home-popup-gift.json")
        try launch(.standard(scene: "popup"), overrides: .init(popupClip: Data(contentsOf: url)))
        let popup = element("home.popup")
        XCTAssertEqual(popup.label, "礼盒")
        let close = element("home.popup.close")
        assertHit(close)
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "home-popup-ready"
        attachment.lifetime = .keepAlways
        add(attachment)
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let hit = countColors(image)
        XCTAssertGreaterThan(hit.gold, 8_000)
        XCTAssertGreaterThan(hit.teal, 50_000)
        close.tap()
        XCTAssertFalse(popup.exists)
        XCTAssertEqual(element("home.visual.focus").value as? String, "home.search")
        XCTAssertEqual(try diagnostics().unexpectedRequests, 0)
    }

    private func countColors(_ image: CGImage) -> (gold: Int, teal: Int) {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var gold = 0, teal = 0
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            let red = Int(bytes[offset]), green = Int(bytes[offset + 1]), blue = Int(bytes[offset + 2])
            if abs(red - 255) < 12, abs(green - 214) < 12, abs(blue - 113) < 12 {
                gold += 1
            }
            if abs(red - 26) < 12, abs(green - 89) < 12, abs(blue - 86) < 12 {
                teal += 1
            }
        }
        return (gold, teal)
    }
}
