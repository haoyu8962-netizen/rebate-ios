import DesignSystem
import Foundation
import SwiftUI
import UIKit
import XCTest

/// 固定接收方、探针编号和窗口。先从 UIKit 读到本次显示，再独立检查最后一条完整记录。
@MainActor
final class LiveProbeRecordTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    func testOnlyTextChangesWithTheSameFrameAndMonospacedWidth() async throws {
        let first = ProbeSample(text: "2468")
        let second = ProbeSample(text: "8642")
        XCTAssertEqual(first.natural, second.natural, accuracy: 0.01)
        let host = ProbeWindow(first)
        defer { host.canvas.close() }
        let before = try await host.current(first)
        host.model.sample = second
        let after = try await host.current(second)
        XCTAssertEqual(after.rect, before.rect)
        XCTAssertEqual(host.model.mounts, 1)
    }

    func testMaskAndRevealUpdateTextAndNaturalWidthTogetherInTheSameControl() async throws {
        let amount = ProbeSample(text: CouliFormat.money(fen: 1234))
        let mask = ProbeSample(text: "****")
        XCTAssertGreaterThan(abs(amount.natural - mask.natural), 1)
        let host = ProbeWindow(amount)
        defer { host.canvas.close() }
        let before = try await host.current(amount)
        for sample in [mask, amount, mask] {
            host.model.sample = sample
            let last = try await host.current(sample)
            XCTAssertEqual(last.rect, before.rect)
        }
        XCTAssertEqual(host.model.mounts, 1)
    }

    func testEachFontMetricCanChangeWithoutMovingTheControlOrMeasuringWidth() async throws {
        // couliTextProbe 允许不传自然宽，此时改字号不能依赖自然宽变化触发上报。
        var sample = ProbeSample(text: "5678", measureWidth: false)
        let host = ProbeWindow(sample)
        defer { host.canvas.close() }
        let before = try await host.current(sample)
        sample.size = 26
        host.model.sample = sample
        let scaled = try await host.current(sample)
        XCTAssertEqual(scaled.rect, before.rect)
        sample.base = 20
        host.model.sample = sample
        let restyled = try await host.current(sample)
        XCTAssertEqual(restyled.rect, before.rect)
        XCTAssertEqual(host.model.mounts, 1)
    }

    func testResizeAndMovePublishTheCurrentFrameEvenWhenTextIsUnchanged() async throws {
        var sample = ProbeSample(text: CouliFormat.money(fen: 5678))
        let host = ProbeWindow(sample)
        defer { host.canvas.close() }
        let before = try await host.current(sample)
        sample.width += 36
        sample.height += 12
        sample.leading += 20
        sample.top += 28
        host.model.sample = sample
        let after = try await host.current(sample)
        XCTAssertEqual(after.rect.minX - before.rect.minX, 20, accuracy: 0.5)
        XCTAssertEqual(after.rect.minY - before.rect.minY, 28, accuracy: 0.5)
        XCTAssertEqual(host.model.mounts, 1)
    }

    func testSeveralWritesInOneFrameLeaveOnlyTheFinalTextMetricsAndBounds() async throws {
        let amount = ProbeSample(text: CouliFormat.money(fen: 1234))
        let final = ProbeSample(text: "****", size: 29, base: 21, width: 213, height: 66, leading: 18, top: 31)
        let host = ProbeWindow(amount)
        defer { host.canvas.close() }
        let before = try await host.current(amount)
        // 不让出主线程。允许 SwiftUI 合并中间状态，最终记录不能拼入其中任何一组旧值。
        host.model.sample = ProbeSample(text: "****", size: 25, base: 19, width: 210, height: 70)
        host.model.sample = ProbeSample(text: CouliFormat.money(fen: 9999), size: 24, base: 22, leading: 8)
        host.model.sample = final
        let after = try await host.current(final)
        XCTAssertEqual(after.rect.minX - before.rect.minX, final.leading, accuracy: 0.5)
        XCTAssertEqual(after.rect.minY - before.rect.minY, final.top, accuracy: 0.5)
        XCTAssertEqual(host.model.mounts, 1)
    }

    func testRemovingAndRemountingTheSameIDReplacesTheRecordThenCleansUp() async throws {
        let first = ProbeSample(text: CouliFormat.money(fen: 1234))
        let second = ProbeSample(text: "****", size: 22, width: 164, height: 56)
        let host = ProbeWindow(first)
        defer { host.canvas.close() }
        _ = try await host.current(first)
        await host.remove()
        host.model.sample = second
        _ = try await host.current(second)
        XCTAssertEqual(host.model.mounts, 2)
        await host.remove()
    }

    func testClosingTheWindowWithALiveControlLeavesNoRecordOrLateUpdates() async throws {
        let first = ProbeSample(text: CouliFormat.money(fen: 5678))
        let host = ProbeWindow(first)
        do {
            defer { host.canvas.close() }
            _ = try await host.current(first)
            // 同一轮内销毁宿主，输入尚未结算。接收方和模型继续存活，不能靠两者一起释放通过。
            host.model.sample = ProbeSample(text: "****")
        }
        await host.canvas.pump()
        XCTAssertNil(host.canvas.window.rootViewController)
        XCTAssertNil(host.probes[ProbeSample.id])
        host.model.sample = first
        await host.canvas.pump(0.15)
        XCTAssertNil(host.probes[ProbeSample.id])
    }
}

private struct ProbeSample {
    static let id = "test.live.amount"
    var text: String
    var size: CGFloat = 17
    var base: CGFloat = 17
    var width: CGFloat = 180
    var height: CGFloat = 48
    var leading: CGFloat = 0
    var top: CGFloat = 0
    var measureWidth = true

    @MainActor var natural: CGFloat {
        guard measureWidth else { return 0 }
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }
}

@MainActor
private final class ProbeModel: ObservableObject {
    @Published var sample: ProbeSample?
    var mounts = 0
}

private struct ProbePage: View {
    @ObservedObject var model: ProbeModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let value = model.sample {
                // 与 MeAmount 一样走 CouliWholeDigits。所有样例均放得下，不能靠切换溢出分支刷新。
                CouliWholeDigits(minimumWidth: value.natural) {
                    Text(verbatim: value.text)
                        .font(Font.system(size: value.size, weight: .semibold).monospacedDigit())
                        .frame(width: value.width, height: value.height, alignment: .leading)
                        .couliTextProbe(ProbeSample.id, role: "amount", text: value.text, fontSize: value.size,
                                        baseFontSize: value.base, naturalWidth: value.natural)
                        .accessibilityIdentifier(ProbeSample.id)
                }
                .padding(.leading, value.leading)
                .padding(.top, value.top)
                .onAppear { model.mounts += 1 }
            }
        }
    }
}

@MainActor
private struct ProbeWindow {
    let model: ProbeModel
    let probes: A11yProbes
    let canvas: A11yCanvas

    init(_ initial: ProbeSample) {
        let model = ProbeModel()
        model.sample = initial
        let probes = A11yProbes()
        self.model = model
        self.probes = probes
        canvas = A11yCanvas(AnyView(ProbePage(model: model)), probe: probes.probe)
    }

    func current(_ value: ProbeSample, file: StaticString = #filePath,
                 line: UInt = #line) async throws -> CouliLayoutProbeRecord {
        let rendered = await canvas.wait(2) { nodes in
            nodes.contains { $0.isElement && $0.id == ProbeSample.id && $0.label == value.text }
        }
        XCTAssertTrue(rendered, "窗口未显示本轮文字", file: file, line: line)
        // 同一文字也可能只改了字号或布局。等后续布局完成，检查最终接收值，不按探针命中提前返回。
        await canvas.pump(0.18)
        let actual = try XCTUnwrap(probes[ProbeSample.id], file: file, line: line)
        XCTAssertEqual(actual.id, ProbeSample.id, file: file, line: line)
        XCTAssertEqual(actual.role, "amount", file: file, line: line)
        XCTAssertEqual(actual.text, value.text, file: file, line: line)
        XCTAssertEqual(actual.naturalWidth, value.natural, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.fontSize, value.size, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.baseFontSize, value.base, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.rect.width, value.width, accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(actual.rect.height, value.height, accuracy: 0.5, file: file, line: line)
        return actual
    }

    func remove(file: StaticString = #filePath, line: UInt = #line) async {
        model.sample = nil
        await canvas.pump()
        XCTAssertNil(A11yTree.node(ProbeSample.id, in: canvas.window), file: file, line: line)
        XCTAssertNil(probes[ProbeSample.id], "视图消失后仍留有旧记录", file: file, line: line)
    }
}
