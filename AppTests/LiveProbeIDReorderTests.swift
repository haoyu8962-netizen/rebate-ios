import DesignSystem
import Foundation
import SwiftUI
import UIKit
import XCTest

/// 同一个视图可以换测量编号，同一个编号也会换主人。只检查布局完成后公开的结果，不规定回调顺序。
@MainActor
final class LiveProbeIDReorderTests: XCTestCase {
    private let first = RenumberedRow(id: "first", slot: "0", fen: 1234, size: 17)
    private let second = RenumberedRow(id: "second", slot: "1", fen: 5678, size: 21)
    private let third = RenumberedRow(id: "third", slot: "2", fen: 905, size: 25)

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    func testRenamingOneLiveViewOnlyChangesItsKeysAndRetiresEveryOldKey() async throws {
        let host = RenumberedWindow()
        defer { host.canvas.close() }
        try await host.show([first])
        let frame = try XCTUnwrap(host.probes[first.amountID]).rect
        for slot in ["3", "7", "0"] {
            let renamed = first.at(slot)
            try await host.show([renamed])
            XCTAssertEqual(host.probes[renamed.amountID]?.rect, frame)
        }
        try await host.show([])
    }

    func testTwoFixedViewsExchangeIDsAndEachSurvivingOwnerKeepsItsNewRecord() async throws {
        let host = RenumberedWindow()
        defer { host.canvas.close() }
        try await host.show([first, second])
        try await host.show([first.at("1"), second.at("0")])
        try await host.show([second.at("0")])
        try await host.show([])
    }

    func testReorderingRowsWithStableProbeIDsMovesTheirFramesWithoutRemounting() async throws {
        let host = RenumberedWindow()
        defer { host.canvas.close() }
        try await host.show([first, second, third])
        try await host.show([third, first, second])
        try await host.show([second, third, first])
        try await host.show([])
    }

    func testReorderingAndCompactingIndexBasedIDsRetiresTheVacatedTail() async throws {
        let host = RenumberedWindow()
        defer { host.canvas.close() }
        try await host.show([first, second, third])
        try await host.show([third.at("0"), first.at("1"), second.at("2")])
        try await host.show([third.at("0"), second.at("1")])
        try await host.show([second.at("0")])
        try await host.show([])
    }

    func testSameFrameTransferFromDisappearingRowLeavesOnlyTheFinalOwner() async throws {
        let host = RenumberedWindow()
        defer { host.canvas.close() }
        try await host.show([first, second])
        // 每次赋值内部编号唯一。中间态可以被合并，但前任消失不能清掉刚接手的第二行。
        host.model.rows = [second.at("3"), first.at("4")]
        host.model.rows = [second.at("4"), first.at("3")]
        try await host.show([second.at("0")])
        try await host.show([second.at("9")])
        try await host.show([])
    }

    func testClosingAfterRenamingAndSwappingClearsTheStillLiveReceiver() async throws {
        let host = RenumberedWindow()
        do {
            defer { host.canvas.close() }
            try await host.show([first, second])
            try await host.show([first.at("1"), second.at("0")])
            try await host.show([second.at("3"), first.at("4")])
        }
        await host.canvas.pump()
        XCTAssertNil(host.canvas.window.rootViewController)
        XCTAssertTrue(host.probes.records.isEmpty, "窗口已销毁仍有记录 \(host.probes.records)")
        host.model.rows = [third]
        await host.canvas.pump(0.15)
        XCTAssertTrue(host.probes.records.isEmpty, "销毁后又收到了旧视图的上报")
    }
}

private struct RenumberedRow: Identifiable {
    // ForEach 按 id 保留真实行。slot 只用于探针，不用作视图身份。
    let id: String
    var slot: String
    let fen: Int64
    let size: CGFloat

    var text: String {
        CouliFormat.money(fen: fen)
    }

    var amountID: String {
        "amount." + slot
    }

    var boxID: String {
        "box." + slot
    }

    var uiID: String {
        "live.row." + id
    }

    @MainActor var natural: CGFloat {
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

    func at(_ slot: String) -> Self {
        var copy = self
        copy.slot = slot
        return copy
    }
}

@MainActor
private final class RenumberedModel: ObservableObject {
    @Published var rows: [RenumberedRow] = []
}

private struct RenumberedPage: View {
    @ObservedObject var model: RenumberedModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(model.rows) { row in
                RenumberedCell(row: row)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
    }
}

private struct RenumberedCell: View {
    let row: RenumberedRow
    // 只作为测试控件的生命周期见证。若通过换视图掩盖了编号变更，原有行的标记就会改变。
    @State private var lifetime = UUID()

    var body: some View {
        Text(verbatim: row.text)
            .font(Font.system(size: row.size, weight: .semibold).monospacedDigit())
            .frame(width: 208, height: 60)
            .couliTextProbe(row.amountID, role: "amount", text: row.text, fontSize: row.size,
                            baseFontSize: row.size, naturalWidth: row.natural)
            .couliProbe(row.boxID, role: "cell", card: row.id, text: row.text)
            .accessibilityIdentifier(row.uiID)
            .accessibilityValue(Text(verbatim: row.slot + "|" + lifetime.uuidString))
    }
}

@MainActor
private final class RenumberedWindow {
    let model: RenumberedModel
    let probes: A11yProbes
    let canvas: A11yCanvas
    private var lifetimes: [String: String] = [:]

    init() {
        let model = RenumberedModel()
        let probes = A11yProbes()
        self.model = model
        self.probes = probes
        canvas = A11yCanvas(AnyView(RenumberedPage(model: model)), probe: probes.probe)
    }

    func show(_ rows: [RenumberedRow], file: StaticString = #filePath, line: UInt = #line) async throws {
        model.rows = rows
        // 等 UIKit 看到新编号、文字和实际位置。既不从探针决定是否结束等待，也不依赖树的枚举顺序。
        let visible = await canvas.wait(2) { nodes in
            let cells = nodes.filter { $0.isElement && $0.id.hasPrefix("live.row.") }
            return cells.count == rows.count && rows.allSatisfy { row in
                cells.contains { $0.id == row.uiID && $0.label == row.text && $0.value.hasPrefix(row.slot + "|") }
            }
        }
        XCTAssertTrue(visible, "窗口未呈现本轮行和编号", file: file, line: line)
        await canvas.pump(0.18)
        let cells = A11yTree.elements(canvas.window).filter { $0.id.hasPrefix("live.row.") }
        XCTAssertEqual(cells.count, rows.count, file: file, line: line)
        let live = probes.records
        let expected = Set(rows.flatMap { [$0.amountID, $0.boxID] })
        XCTAssertEqual(Set(live.keys), expected, "不应留下旧编号或删掉现有编号", file: file, line: line)
        var previous: CGFloat?
        for row in rows {
            let cell = try XCTUnwrap(cells.first { $0.id == row.uiID }, file: file, line: line)
            XCTAssertEqual(cell.label, row.text, file: file, line: line)
            let prefix = row.slot + "|"
            XCTAssertTrue(cell.value.hasPrefix(prefix), file: file, line: line)
            let token = String(cell.value.dropFirst(prefix.count))
            XCTAssertNotNil(UUID(uuidString: token), file: file, line: line)
            if let old = lifetimes[row.id] {
                XCTAssertEqual(token, old, "原有行不应重建", file: file, line: line)
            }
            lifetimes[row.id] = token
            if let previous {
                XCTAssertEqual(cell.frame.midY - previous, 72, accuracy: 1, file: file, line: line)
            }
            previous = cell.frame.midY
            try verify(live, row: row, cell: cell, file: file, line: line)
        }
    }

    private func verify(_ live: [String: CouliLayoutProbeRecord], row: RenumberedRow, cell: A11yNode,
                        file: StaticString, line: UInt) throws {
        let amount = try XCTUnwrap(live[row.amountID], file: file, line: line)
        let box = try XCTUnwrap(live[row.boxID], file: file, line: line)
        XCTAssertEqual(amount.id, row.amountID, file: file, line: line)
        XCTAssertEqual(amount.role, "amount", file: file, line: line)
        XCTAssertEqual(amount.text, cell.label, file: file, line: line)
        XCTAssertEqual(amount.fontSize, row.size, file: file, line: line)
        XCTAssertEqual(amount.baseFontSize, row.size, file: file, line: line)
        XCTAssertEqual(amount.naturalWidth, row.natural, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(amount.rect.width, 208, accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(amount.rect.height, 60, accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(amount.rect.midY, cell.frame.midY, accuracy: 1, file: file, line: line)
        XCTAssertEqual(box.id, row.boxID, file: file, line: line)
        XCTAssertEqual(box.role, "cell", file: file, line: line)
        XCTAssertEqual(box.card, row.id, file: file, line: line)
        XCTAssertEqual(box.text, cell.label, file: file, line: line)
        XCTAssertEqual(box.rect, amount.rect, file: file, line: line)
    }
}
