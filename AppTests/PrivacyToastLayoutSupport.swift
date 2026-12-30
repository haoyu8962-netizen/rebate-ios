@testable import Couli
import DesignSystem
import Foundation
import UIKit
import XCTest

/// 一次提示从出现到消失的实测：显示期间的整屏图、提示框、锚点（与首行同组的读屏元素）框。
struct PrivacyToastShot {
    let image: UIImage
    let toast: CGRect
    let anchor: CGRect
    let navigationBottom: CGFloat
}

/// 提示出现前的页面：关键内容 `keys`（逐像素比）、不许压住的框 `boxes`（含整行）与锚点框。都在出现前取：显示期间的测量可能滞后。
struct PrivacyToastBaseline {
    let image: UIImage
    let keys: [(id: String, rect: CGRect)]
    let boxes: [(id: String, rect: CGRect)]
    let anchor: CGRect
}

/// 像素判据：基准图里 `rect` 这一块，在 `image` 里（允许整体上下移动 `shift`）还剩多少看不到。
enum PrivacyToastJudge {
    /// 关键内容允许的变化比例：只容抗锯齿，压住半个字就超。
    static let allowed = 0.01
    /// 单通道容差：容得下提示的淡阴影，容不下被盖住的字和图。
    private static let tolerance = 48

    static func lost(_ base: ProductVisualPixels, _ rect: CGRect, in now: ProductVisualPixels,
                     shift: CGFloat = 0) -> Double {
        let scale = base.scale
        let left = Int((rect.minX * scale).rounded()), right = Int((rect.maxX * scale).rounded())
        let top = Int((rect.minY * scale).rounded()), bottom = Int((rect.maxY * scale).rounded())
        guard right > left, bottom > top, now.scale == scale else { return 1 }
        let move = Int((shift * scale).rounded())
        var best = 1.0
        // 读屏框会取整：上下 2pt、左右 1 像素内找最吻合的位置，免得把对不齐当成遮挡
        for dy in (-6...6).sorted(by: { abs($0) < abs($1) }) {
            for dx in [0, -1, 1] {
                var total = 0
                var changed = 0
                for row in stride(from: top, to: bottom, by: 2) {
                    let target = row + move + dy
                    for column in stride(from: left, to: right, by: 2) {
                        total += 1
                        let inside = target >= 0 && target < now.height && column + dx >= 0 && column + dx < now.width
                        if !inside || !now.color(px: column + dx, target)
                            .near(base.color(px: column, row), tolerance: tolerance) {
                            changed += 1
                        }
                    }
                }
                best = min(best, Double(changed) / Double(total))
                if best <= allowed {
                    return best
                }
            }
        }
        return best
    }

    /// 框内与主要底色明显不同的像素数（提示真的画出了字，不挑底色和字色）。
    static func ink(_ pixels: ProductVisualPixels, in rect: CGRect) -> Int {
        var buckets: [Int: (count: Int, color: ProductVisualPixels.RGB)] = [:]
        _ = pixels.count(in: rect, step: 2) { color in
            let key = (color.red / 16) << 8 | (color.green / 16) << 4 | (color.blue / 16)
            buckets[key, default: (0, color)].count += 1
            return false
        }
        guard let ground = buckets.values.max(by: { $0.count < $1.count })?.color else { return 0 }
        return pixels.count(in: rect) { !$0.near(ground, tolerance: 80) }
    }
}

@MainActor
extension PrivacyVisualTestCase {
    // MARK: - 读屏树里的实际框（不要求生产代码给提示加测量）

    private func nodes() -> [A11yNode] {
        page?.window.map { A11yTree.nodes($0) } ?? []
    }

    private func inWindow(_ frame: CGRect) -> CGRect {
        guard let window = page?.window else { return frame }
        return window.convert(frame, from: window.screen.coordinateSpace)
    }

    /// 正在显示、名称含 `text` 的元素；有几个取最小的（容器的名称可能由子元素拼成）。
    func toastFrame(_ text: String) -> CGRect? {
        nodes().filter { $0.isElement && $0.label.contains(text) && !$0.frame.isEmpty }
            .map { inWindow($0.frame) }
            .min { $0.width * $0.height < $1.width * $1.height }
    }

    func anchorFrame(_ id: String) -> CGRect? {
        nodes().first { $0.id == id && !$0.frame.isEmpty }.map { inWindow($0.frame) }
    }

    // MARK: - 流程

    func toastBaseline(_ image: UIImage, keys: [String], row: String? = nil, anchor: String,
                       file: StaticString = #filePath, line: UInt = #line) throws -> PrivacyToastBaseline {
        let frame = try XCTUnwrap(anchorFrame(anchor), "读屏树里没有 \(anchor)", file: file, line: line)
        let rects = try keys.map { try (id: $0, rect: rect($0, file: file, line: line)) }
        let rows = try row.map { try [(id: $0, rect: rect($0, file: file, line: line))] } ?? []
        return PrivacyToastBaseline(image: image, keys: rects, boxes: rects + rows, anchor: frame)
    }

    /// 触发一次，取显示期间的画面和框，再等它自己消失。像素比较放到消失之后，不占住主线程影响计时。
    func watchToast(_ text: String, anchor: String, _ name: String, file: StaticString = #filePath,
                    line: UInt = #line, trigger: () throws -> Void) async throws -> PrivacyToastShot {
        XCTAssertFalse(text.isEmpty, "\(name)：没有文案", file: file, line: line)
        XCTAssertNil(toastFrame(text), "\(name)：触发前就有提示", file: file, line: line)
        try trigger()
        await waitUntil("\(name)：提示没有出现", timeout: 6, file: file, line: line) { self.toastFrame(text) != nil }
        let born = Date()
        // 等入场动画落定
        await quietWindow(0.6)
        let image = try XCTUnwrap(page?.render(), file: file, line: line)
        let toast = try XCTUnwrap(toastFrame(text), "\(name)：提示一闪就没了", file: file, line: line)
        let frame = try XCTUnwrap(anchorFrame(anchor), "\(name)：提示期间首行不见了", file: file, line: line)
        let bar = try navBottom(file: file, line: line)
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        add(attachment)

        await waitUntil("\(name)：提示没有自己消失", timeout: 6, file: file, line: line) {
            self.toastFrame(text) == nil
        }
        let shown = Date().timeIntervalSince(born)
        XCTAssertGreaterThan(shown, 1.2, "\(name)：显示太短，来不及读", file: file, line: line)
        XCTAssertLessThan(shown, 4, "\(name)：约两秒后消失", file: file, line: line)
        return PrivacyToastShot(image: image, toast: toast, anchor: frame, navigationBottom: bar)
    }

    /// V-2：提示期间首行关键内容看得到、不被压住，提示不盖系统栏，自己的字也画出来。首行可以原地不动，也可以整体让位。
    func assertClear(_ shot: PrivacyToastShot, _ base: PrivacyToastBaseline, _ name: String,
                     file: StaticString = #filePath, line: UInt = #line) {
        let shift = shot.anchor.minY - base.anchor.minY
        let before = ProductVisualPixels(base.image)
        let now = ProductVisualPixels(shot.image)
        for box in base.boxes {
            assertDisjoint(shot.toast, box.rect.offsetBy(dx: 0, dy: shift), "\(name)：提示压住 \(box.id)",
                           file: file, line: line)
        }
        for key in base.keys {
            let lost = PrivacyToastJudge.lost(before, key.rect, in: now, shift: shift)
            XCTAssertLessThanOrEqual(lost, PrivacyToastJudge.allowed, "\(name)：\(key.id) 有一部分看不到", file: file,
                                     line: line)
        }
        XCTAssertGreaterThanOrEqual(shot.toast.minY, shot.navigationBottom - 0.5, "\(name)：提示盖住系统导航栏",
                                    file: file, line: line)
        let canvas = CGRect(origin: .zero, size: shot.image.size)
        assertInside(shot.toast, canvas, "\(name)：提示在屏幕内", file: file, line: line)
        XCTAssertGreaterThan(PrivacyToastJudge.ink(now, in: shot.toast), 60, "\(name)：提示的字没有画出来",
                             file: file, line: line)
    }

    /// 提示消失后页面回到原样：首行位置和画面都和出现前一致。
    func assertRestored(_ base: PrivacyToastBaseline, anchor: String, _ name: String,
                        file: StaticString = #filePath, line: UInt = #line) async throws {
        await waitUntil("\(name)：首行没有回到原位", timeout: 3, file: file, line: line) {
            self.anchorFrame(anchor).map { abs($0.minY - base.anchor.minY) <= 1 } ?? false
        }
        await quietWindow(0.5)
        let before = ProductVisualPixels(base.image)
        let now = try ProductVisualPixels(XCTUnwrap(page?.render(), file: file, line: line))
        for key in base.keys {
            XCTAssertLessThanOrEqual(PrivacyToastJudge.lost(before, key.rect, in: now), PrivacyToastJudge.allowed,
                                     "\(name)：消失后 \(key.id) 没有恢复", file: file, line: line)
        }
    }
}
