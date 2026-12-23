import DesignSystem
import SwiftUI
import UIKit
import XCTest

/// 底部半屏滑入时整块一起动（2026-12-23「查返利」：正文先到位，底板和标题随后才滑上来）。
/// 半屏挂在导航栈外面才会出现，所以夹具照 `RootView` 的层级搭。
/// 滑入途中逐帧量「面板上沿 → 正文上沿」：整块一起动时，每一帧都等于停稳后的距离。
@MainActor
final class SheetMotionTests: XCTestCase {
    private final class Model: ObservableObject {
        @Published var shown = false
    }

    private struct Page: View {
        @ObservedObject var model: Model
        let bodyHeight: CGFloat

        var body: some View {
            NavigationStack {
                Color(red: 0, green: 0, blue: 1).ignoresSafeArea().toolbar(.hidden, for: .navigationBar)
            }
            .couliSheet(isPresented: model.shown, dismissOnScrim: nil) {
                CouliSheet(title: "半屏标题", closeLabel: "关闭", onClose: {},
                           content: { Color(red: 1, green: 0, blue: 0).frame(height: bodyHeight) },
                           actions: { EmptyView() })
            }
        }
    }

    /// 正文放得下，不滚动。
    func testShortSheetSlidesInAsOnePiece() async throws {
        try await assertSlidesInAsOnePiece(bodyHeight: 240)
    }

    /// 正文放不下，走滚动那一支。
    func testScrollingSheetSlidesInAsOnePiece() async throws {
        try await assertSlidesInAsOnePiece(bodyHeight: 1600)
    }

    private func assertSlidesInAsOnePiece(bodyHeight: CGFloat, file: StaticString = #filePath,
                                          line: UInt = #line) async throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("iOS 16 没有 geometryGroup，维持原样") }
        let model = Model()
        let canvas = A11yCanvas(AnyView(Page(model: model, bodyHeight: bodyHeight)))
        defer { canvas.close() }
        await canvas.pump()

        // 一次滑入只有 0.2 秒，机器忙时拍到的帧少，多开几次凑够；凑不够算失败，不算通过。
        var moving: [SheetEdges] = []
        var rest: SheetEdges?
        for _ in 0..<6 where moving.count < 8 {
            let frames = await SheetFrames.record(canvas.window) { model.shown = true }
            let last = try XCTUnwrap(frames.last, "没拍到半屏", file: file, line: line)
            rest = last
            moving += frames.filter { $0.panel > last.panel + 2 }
            model.shown = false
            await canvas.pump()
        }
        let gap = try XCTUnwrap(rest).gap
        XCTAssertGreaterThan(gap, 20, "停稳后标题应在正文上方", file: file, line: line)
        XCTAssertGreaterThanOrEqual(moving.count, 8, "滑入途中的画面没拍够", file: file, line: line)
        let apart = moving.filter { abs($0.gap - gap) > 2 }
        XCTAssertTrue(
            apart.isEmpty,
            "\(apart.count)/\(moving.count) 帧正文和面板没有一起动：\(apart.prefix(5).map(\.gap))，停稳后相距 \(gap)",
            file: file,
            line: line
        )
    }
}

/// 某一帧里面板和正文的上沿（pt，自窗口顶部）。
private struct SheetEdges {
    let panel: Int
    let body: Int

    var gap: Int {
        body - panel
    }
}

/// 跟着屏幕刷新逐帧画窗口正中一列像素，找白色面板和红色正文的上沿。
/// 正文露出来而面板还没露面，面板按还在屏幕底下算——这正是要抓的「文字先行」。
@MainActor
private final class SheetFrames: NSObject {
    private let window: UIWindow
    private var frames: [SheetEdges] = []

    private init(_ window: UIWindow) {
        self.window = window
    }

    static func record(_ window: UIWindow, change: () -> Void) async -> [SheetEdges] {
        let recorder = SheetFrames(window)
        let link = CADisplayLink(target: recorder, selector: #selector(capture))
        link.add(to: .main, forMode: .common)
        change()
        try? await Task.sleep(nanoseconds: 600_000_000)
        link.invalidate()
        return recorder.frames
    }

    @objc private func capture() {
        let height = Int(window.bounds.height)
        var pixels = [UInt8](repeating: 0, count: height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            context.translateBy(x: -window.bounds.midX, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            window.layer.render(in: context)
        }
        func top(where match: (_ red: UInt8, _ green: UInt8) -> Bool) -> Int? {
            (0..<height).first { match(pixels[$0 * 4], pixels[$0 * 4 + 1]) }
        }
        if let body = top(where: { $0 > 200 && $1 < 60 }) {
            frames.append(SheetEdges(panel: top(where: { $0 > 200 && $1 > 200 }) ?? height, body: body))
        }
    }
}
