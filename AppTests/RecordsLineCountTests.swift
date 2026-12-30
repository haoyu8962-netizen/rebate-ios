@testable import Couli
import DesignSystem
import Foundation
import XCTest

/// `assertNotTruncated` 的行数口径：只吸收浮点尾差，不吸收任何真实超宽。测量值直接给定，不开页面。
@MainActor
final class RecordsLineCountTests: RecordsVisualTestCase {
    /// AX3 × 390 压力档【提交】按钮字的实测值（同一宽度，差 1 个 ULP）。
    private let natural: CGFloat = 70.33333333333333
    private let measured: CGFloat = 70.33333333333331
    private let oneLine: CGFloat = 44.333333333333485
    private var sample: CouliLayoutProbeRecord?

    override func record(_ id: String, file: StaticString = #filePath,
                         line: UInt = #line) throws -> CouliLayoutProbeRecord {
        try XCTUnwrap(sample, "没有给测量 \(id)", file: file, line: line)
    }

    private func check(natural: CGFloat, width: CGFloat, height: CGFloat) throws {
        sample = CouliLayoutProbeRecord(
            id: "sample",
            role: "text",
            rect: CGRect(x: 0, y: 0, width: width, height: height),
            naturalWidth: natural,
            fontSize: 37,
            baseFontSize: 17
        )
        try assertNotTruncated("sample", "样本")
    }

    private func checkRejected(_ reason: String, natural: CGFloat, width: CGFloat, height: CGFloat) throws {
        try XCTExpectFailure(reason, strict: true) {
            try check(natural: natural, width: width, height: height)
        } issueMatcher: { $0.compactDescription.contains("被截断 / 限行") }
    }

    func testMeasuredUlpDifferenceIsOneLine() throws {
        XCTAssertEqual(natural - measured, natural.ulp, "前提：两个宽度差 1 个 ULP")
        XCTAssertEqual((natural / measured).rounded(.up), 2, "前提：直接进一会误报两行")
        XCTAssertEqual(Self.requiredLines(natural: natural, width: measured), 1)
        try check(natural: natural, width: measured, height: oneLine)
    }

    /// 边界：4 个 ULP 以内算同宽，第 5 个就多一行。
    func testToleranceStopsAfterFourUlps() {
        for step in 0...8 {
            let width = natural - CGFloat(step) * natural.ulp
            XCTAssertEqual(Self.requiredLines(natural: natural, width: width), step <= 4 ? 1 : 2, "差 \(step) 个 ULP")
        }
    }

    /// 真实超宽一律多一行：@3x / @2x 一个像素，以及远小于一个像素的量；整数倍行宽处同样成立。
    func testRealOverflowAlwaysAddsLine() {
        for width in [measured, 70, 288, 358] as [CGFloat] {
            for count in [1, 2, 3] as [CGFloat] {
                XCTAssertEqual(Self.requiredLines(natural: count * width, width: width), count, "\(width) × \(count)")
                for extra in [1.0 / 2, 1.0 / 3, 0.01, 1e-6, 1e-9] as [CGFloat] {
                    XCTAssertEqual(Self.requiredLines(natural: count * width + extra, width: width), count + 1,
                                   "\(width) × \(count) 超出 \(extra)")
                }
            }
        }
    }

    /// 断言本身仍会红：超宽一个 @3x 像素、高度只有一行。高度够两行时通过。
    func testOnePixelOverflowStillNeedsSecondLine() throws {
        let width = natural - 1.0 / 3
        try checkRejected("超宽一个像素却只有一行高，必须判红", natural: natural, width: width, height: oneLine)
        try check(natural: natural, width: width, height: 2 * oneLine)
    }

    /// 需要三行却只给两行高，仍判红。
    func testMissingLaterLineIsStillRejected() throws {
        try checkRejected("少一行必须判红", natural: 2 * natural + 1.0 / 3, width: natural, height: 2 * oneLine)
        try check(natural: 2 * natural + 1.0 / 3, width: natural, height: 3 * oneLine)
    }
}
