import UIKit
import XCTest

/// 整图比对有容差（precision 0.99），放得过一整行字：页面改了标题，旧基准照样能过（2026-12-22 查出 20 张）。
/// 标题栏一带单独严比：和基准同一位置，明显不同的像素不得超过千分之二。
enum SnapshotHeader {
    /// 标题栏所在的一带（点）：安全区顶 54 之下，含 200% 字号的标题。
    static let band: ClosedRange<CGFloat> = 54...100
    /// 换一个标题约差 2%，抗锯齿与系统小版本差异远小于它。
    static let allowed = 0.002

    /// 两张图标题栏一带明显不同的像素占比；尺寸不同或读不出：nil。
    static func difference(_ image: CGImage, _ reference: CGImage, scale: CGFloat) -> Double? {
        guard image.width == reference.width, image.height == reference.height,
              let shown = pixels(image, scale: scale),
              let expected = pixels(reference, scale: scale) else { return nil }
        var different = 0
        for index in stride(from: 0, to: shown.count, by: 4)
            where (0..<3).contains(where: { abs(Int(shown[index + $0]) - Int(expected[index + $0])) > 32 }) {
            different += 1
        }
        return Double(different) / Double(shown.count / 4)
    }

    private static func pixels(_ image: CGImage, scale: CGFloat) -> [UInt8]? {
        let area = CGRect(x: 0, y: band.lowerBound * scale, width: CGFloat(image.width),
                          height: (band.upperBound - band.lowerBound) * scale)
        guard let strip = image.cropping(to: area),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: strip.width * strip.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: strip.width, height: strip.height,
                                    bitsPerComponent: 8, bytesPerRow: strip.width * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(strip, in: CGRect(x: 0, y: 0, width: strip.width, height: strip.height))
            return context != nil
        }
        return drawn ? bytes : nil
    }
}

extension XCTestCase {
    /// 与 `assertSnapshot` 用同一组参数，紧跟在它后面调用；没有基准时不判（缺图由 `assertSnapshot` 判失败）。
    @MainActor
    func assertSnapshotHeader(of image: UIImage, named name: String, file: StaticString = #filePath,
                              testName: String = #function, line: UInt = #line) {
        let source = URL(fileURLWithPath: "\(file)")
        let test = testName.replacingOccurrences(of: "()", with: "")
        let url = source.deletingLastPathComponent().appendingPathComponent("__Snapshots__")
            .appendingPathComponent(source.deletingPathExtension().lastPathComponent)
            .appendingPathComponent("\(test).\(name).png")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let shown = image.cgImage, let reference = UIImage(contentsOfFile: url.path)?.cgImage,
              let difference = SnapshotHeader.difference(shown, reference, scale: image.scale) else {
            XCTFail("\(name)：标题栏没法比对（基准读不出或尺寸不同）", file: file, line: line)
            return
        }
        // 整图的容差可能让标题偏移漏过。单独保留失败帧，便于逐项检查偏移，不覆盖参考图。
        if difference > SnapshotHeader.allowed, let data = image.pngData() {
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            attachment.name = "Header-\(test).\(name)"
            add(attachment)
        }
        XCTAssertLessThanOrEqual(difference, SnapshotHeader.allowed, "\(name)：标题栏和基准不一样，基准可能过时",
                                 file: file, line: line)
    }
}
