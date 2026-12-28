import DesignSystem
import Foundation
import SwiftUI
import UIKit
import XCTest

/// 直接在同一个视图上独立读取 GeometryReader。无需账号页、接口、令牌或任何真实数据。
@MainActor
final class ProbeGeometryTests: XCTestCase {
    func testAX3TrailingCountsKeepSingleLineWidthAt390() async throws {
        let sample = GeometrySample()
        let labels = ["1 次", "2 次"]
        let page = VStack(alignment: .trailing, spacing: 8) {
            ForEach(labels, id: \.self) { label in
                // 同 WalletInfoRow 值的真实字体、自然宽探针和右对齐。两侧各 32，右缘是 358。
                Text(verbatim: label)
                    .couliFont(.footnote, monospacedDigits: true)
                    .fixedSize(horizontal: false, vertical: true)
                    .couliTextNaturalProbe(label, role: "text", text: label, style: .footnote)
                    .overlay { sample.reader(label) }
            }
        }
        .frame(width: 326, alignment: .trailing)
        let canvas = sample.host(page)
        defer { canvas.close() }
        await canvas.pump()
        for label in labels {
            let (raw, record) = try sample.pair(label)
            XCTAssertEqual(record.text, label)
            XCTAssertGreaterThan(record.fontSize, record.baseFontSize * 1.3)
            XCTAssertGreaterThan(record.naturalWidth, 0)
            XCTAssertEqual(record.rect.size, raw.size, "纯平移不能损失本地尺寸")
            XCTAssertLessThanOrEqual(record.naturalWidth, raw.size.width, "若这里失败，另查字体或真实宽度")
            // 沿用 RecordsVisualTestCase 的原始向上取整、行高和容差，不给比值减任何量。
            let lines = (record.naturalWidth / record.rect.width).rounded(.up)
            XCTAssertEqual(lines, 1)
            XCTAssertGreaterThanOrEqual(record.rect.height + 0.5, lines * record.fontSize * 1.1)
        }
    }

    func testTranslationChangesOriginAndKeepsExactFractionalWidthAndHeight() async throws {
        let sample = GeometrySample()
        let page = ZStack(alignment: .topLeading) {
            Color.clear
            sample.box("near")
            sample.box("far").offset(x: 289 + 1.0 / 3, y: 412 + 2.0 / 3)
        }
        let canvas = sample.host(page)
        defer { canvas.close() }
        await canvas.pump()
        let (near, first) = try sample.pair("near")
        let (far, moved) = try sample.pair("far")
        XCTAssertNotEqual(far.global.minX, far.global.minX.rounded())
        XCTAssertNotEqual(far.global.minY, far.global.minY.rounded())
        XCTAssertGreaterThan(moved.rect.minX - first.rect.minX, 280)
        XCTAssertGreaterThan(moved.rect.minY - first.rect.minY, 400)
        XCTAssertEqual(near.size, far.size)
        XCTAssertEqual(first.rect.size, near.size)
        XCTAssertEqual(moved.rect.size, far.size)
    }

    func testTrueWidthDeficitStillNeedsTwoLines() async throws {
        let sample = GeometrySample()
        let page = Color.clear.frame(width: 55, height: 37)
            .couliTextProbe("tight", role: "text", text: "示例", fontSize: 31, baseFontSize: 14,
                            naturalWidth: 55.33333333333333)
            .overlay { sample.reader("tight") }
        let canvas = sample.host(page)
        defer { canvas.close() }
        await canvas.pump()
        let (raw, record) = try sample.pair("tight")
        XCTAssertEqual(raw.size.width, 55)
        XCTAssertEqual(record.rect.size, raw.size)
        XCTAssertEqual(record.naturalWidth, 55.33333333333333)
        XCTAssertEqual((record.naturalWidth / record.rect.width).rounded(.up), 2)
    }

    func testScaleSmallScaleAndRotationKeepExactGlobalBoundingBoxes() async throws {
        let sample = GeometrySample()
        let page = VStack(spacing: 66) {
            sample.box("scaled").scaleEffect(x: 1.75, y: 0.625)
            sample.box("small").scaleEffect(x: 0.99999, y: 1.00001)
            sample.box("rotated").rotationEffect(.degrees(31))
        }
        let canvas = sample.host(page)
        defer { canvas.close() }
        await canvas.pump()
        for id in ["scaled", "small", "rotated"] {
            let (raw, record) = try sample.pair(id)
            XCTAssertNotEqual(raw.global.width, raw.size.width, "\(id) 必须真正改变宽度")
            XCTAssertNotEqual(raw.global.height, raw.size.height, "\(id) 必须真正改变高度")
            XCTAssertEqual(record.rect, raw.global, "\(id) 必须保留屏幕坐标包围框")
        }
    }
}

@MainActor
private final class GeometrySample {
    struct Reading: Equatable {
        let size: CGSize
        let global: CGRect
    }

    private let probes = A11yProbes()
    private var readings: [String: Reading] = [:]

    func host(_ page: some View) -> A11yCanvas {
        A11yCanvas(AnyView(page.environment(\.displayScale, 3)), width: 390, size: .accessibility3, probe: probes.probe)
    }

    func box(_ id: String) -> some View {
        Color.orange.frame(width: 55.33333333333333, height: 31.666666666666664)
            .couliProbe(id, role: "box")
            .overlay { self.reader(id) }
    }

    func reader(_ id: String) -> some View {
        GeometryReader { proxy in
            let value = Reading(size: proxy.size, global: proxy.frame(in: .global))
            Color.clear
                .onAppear { self.readings[id] = value }
                .onChange(of: value) { self.readings[id] = $0 }
        }
    }

    func pair(_ id: String) throws -> (Reading, CouliLayoutProbeRecord) {
        let raw = try XCTUnwrap(readings[id], id)
        let actual = try XCTUnwrap(probes[id], id)
        XCTAssertEqual(actual.rect.origin, raw.global.origin, "\(id) 原点保持全局坐标")
        print("probe-geometry \(id) local=\(raw.size) global=\(raw.global) reported=\(actual.rect)"
            + " natural=\(actual.naturalWidth) widthDelta=\(raw.global.width - raw.size.width)")
        return (raw, actual)
    }
}
