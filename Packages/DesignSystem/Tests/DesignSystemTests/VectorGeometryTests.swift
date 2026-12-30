@testable import DesignSystem
import SwiftUI
import XCTest

final class VectorGeometryTests: XCTestCase {
    func testRelativeAndScientificNotation() throws {
        let path = try VectorGeometry("m.5 .5 1e1,0 v-2H0Z").commands()
        XCTAssertEqual(path.boundingBoxOfPath, CGRect(x: 0, y: -1.5, width: 10.5, height: 2))
    }

    func testQuadraticReflectsAndArcUsesPackedFlags() throws {
        let wave = try VectorGeometry("M0 0 Q5 10 10 0 T20 0").commands()
        XCTAssertEqual(wave.boundingBoxOfPath, CGRect(x: 0, y: -5, width: 20, height: 10))
        let arc = try VectorGeometry("M10 0 A10 10 0 0110 20").commands()
        XCTAssertEqual(arc.boundingBoxOfPath.width, 10, accuracy: 0.01)
        XCTAssertEqual(arc.boundingBoxOfPath.height, 20, accuracy: 0.01)
    }

    func testMalformedNumbersAndIncompleteCommandsAreRejected() {
        for value in ["", "L10 20", "M0 0 Q2 3", "M0 0 J1 2", "M1e800 1", "M0 0 A.0000001 1 0 1 1 4 8", "M0 0 Z 1"] {
            XCTAssertThrowsError(try VectorGeometry(value).commands(), value)
        }
    }

    func testTransformListAndPercentRect() throws {
        let transform = try VectorGeometry("translate(10 12) scale(2)").transform()
        XCTAssertEqual(CGPoint(x: 3, y: 5).applying(transform), CGPoint(x: 16, y: 22))
        let rect = try VectorGeometry.shape("rect", ["width": "50%", "height": "100%"],
                                            viewport: CGRect(x: 0, y: 0, width: 32, height: 48))
        XCTAssertEqual(rect.boundingBoxOfPath.size, CGSize(width: 16, height: 48))
        XCTAssertThrowsError(try VectorGeometry("scale(1e4) scale(1e4)").transform())
    }
}

final class VectorIconRenderingTests: XCTestCase {
    private func icon(_ shape: String) -> UIImage? {
        let root = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">"#
        return CouliVectorIcon.image(Data((root + shape + "</svg>").utf8))
    }

    private func pixel(_ image: UIImage?, _ column: Int, _ row: Int) throws -> [UInt8] {
        let cg = try XCTUnwrap(image?.cgImage)
        XCTAssertEqual(cg.width, 120)
        XCTAssertEqual(cg.height, 120)
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let ctx = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.draw(cg, in: CGRect(x: -column, y: row - 119, width: 120, height: 120))
        }
        return bytes
    }

    func testOriginIsTopLeftAndColorAndStrokeSurvive() throws {
        let vector = icon(##"""
        <g transform="translate(2 1)" fill="#f00">
          <path d="M0,0 h20 v8 H0z"/>
          <path d="M0 16H20" stroke="rgb(0 255 0)" stroke-width="2"/>
        </g>
        """##)
        XCTAssertEqual(try pixel(vector, 50, 18), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(vector, 50, 85), [0, 255, 0, 255])
        XCTAssertEqual(try pixel(vector, 50, 110), [0, 0, 0, 0])
    }

    func testInternalGradientAndClip() throws {
        let image = icon(##"""
        <defs>
          <linearGradient id="t"><stop stop-color="red"/><stop offset="1" stop-color="blue"/></linearGradient>
          <clipPath id="c"><circle cx="12" cy="12" r="10"/></clipPath>
        </defs>
        <rect width="100%" height="100%" fill="url(#t)" clip-path="url(#c)"/>
        """##)
        XCTAssertEqual(try pixel(image, 2, 2)[3], 0)
        let left = try pixel(image, 24, 60)
        let right = try pixel(image, 96, 60)
        XCTAssertGreaterThan(left[0], left[2])
        XCTAssertGreaterThan(right[2], right[0])
    }

    func testUnsupportedElementsAndEmptyFilesUseSystemFallback() {
        for item in ["", "<title>No picture</title>", "<style/>", "<foreignObject/>", "<image/>", "<use/>",
                     "<path d=\"M0\"/>", "<path d=\"M0 0 L2 3\" fill=\"url(#absent)\"/>"] {
            XCTAssertNil(icon(item), item)
        }
        XCTAssertNil(CouliVectorIcon.image(Data(repeating: 0, count: 512 * 1024 + 1)))
    }
}
