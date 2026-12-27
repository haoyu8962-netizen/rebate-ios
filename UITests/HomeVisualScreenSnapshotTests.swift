import SnapshotTesting
import UIKit
import XCTest

/// a 组真 App 窗口截图；用 tools/testing/home-visual-tests.sh 固定模拟器状态栏为 9:41。
/// 840pt、画板长图由 AppTests 的真实 RootView 宿主负责。
@MainActor
final class HomeVisualScreenSnapshotTests: HomeVisualUITestCase {
    // 每张画板都重启一次 App，浅色、深色分开跑，云端机器慢时也不碰单条 600 秒上限；基准图文件名不变。
    func testAMatrixLightViewportBaselines() throws {
        try matrix(dark: false, mustCheckLookup: ["Main-v3-light", "HomeGuest-v3-light"])
    }

    func testAMatrixDarkViewportBaselines() throws {
        try matrix(dark: true, mustCheckLookup: ["Main-v3-dark", "HomeGuest-v3-dark"])
    }

    func testBMatrixViewportBaselines() throws {
        try matrix(overlays: true)
    }

    /// `dark` 为 nil 时深浅都跑。`mustCheckLookup`：这几张必须单独比到「查返利」按钮，找不到按钮要报错，不能悄悄漏掉。
    private func matrix(overlays: Bool = false, dark: Bool? = nil, mustCheckLookup: Set<String> = []) throws {
        var lookupChecked: Set<String> = []
        let cases = try HomeVisualFiles.cases()
        let selection = ProcessInfo.processInfo.environment["COULI_HOME_VISUAL_CASE"]
        // FU-X-CLIP-DEFAULT-ON（test-change）：consent 场景随用途说明弹层删除
        let floating: Set = ["popup", "clipboard_card", "clipboard_no_price", "clipboard_material",
                             "clipboard_30132", "clipboard_network", "invite"]
        for item in cases where item.width <= 390 && floating.contains(item.scene) == overlays &&
            (dark == nil || item.dark == dark) && (selection == nil || item.name == selection) {
            try launch(item)
            let state = try diagnostics()
            let sources = ["lkg": "lkg", "bundled": "bundled"]
            if let source = sources[item.scene] {
                XCTAssertEqual(state.source, source)
            }
            if item.scene == "loading" {
                XCTAssertNil(state.source)
            }
            if item.scene == "empty" {
                XCTAssertEqual(state.sectionCounts, ["icons": 10, "activities": 1])
            }
            if item.scene == "feed_failure" {
                assertHit(try reveal("home.feed.retry"))
                try alignForSnapshot("home.footer", bottom: true)
            }
            assertSceneMarker(item.scene)
            if item.scene == "clipboard_card" {
                let button = element("clipboard.card.0").buttons["价格与返利说明"].firstMatch
                XCTAssertTrue(button.waitForExistence(timeout: 5) && button.isHittable)
                assertHit(button)
                let window = CGRect(x: 0, y: 0, width: item.width, height: item.height)
                XCTAssertTrue(window.contains(button.frame), "说明按钮触控区域超出屏幕：\(button.frame)")
            }
            // 沿用已录的 matrix-overlays.* 文件名；移出 b 组不另起一套 a 基准。
            let image = snapshot(name: item.name, testName: "matrix(overlays:)")
            // #24 test-change：整窗必须严格等于夹具声明的宽高，不允许黑边、裁切或缩放。
            XCTAssertEqual(image.size, CGSize(width: item.width, height: item.height), item.name)
            if try assertLookupButton(image, named: item.name) {
                lookupChecked.insert(item.name)
            }
            keepTree(item.name)
        }
        if let selection {
            XCTAssertTrue(cases.contains { $0.name == selection && $0.width <= 390 })
        } else {
            XCTAssertEqual(mustCheckLookup.subtracting(lookupChecked), [], "没有单独比到「查返利」按钮")
        }
    }

    /// 小按钮换色可能落在整图 1% 的容差内，这里对互动卡上唯一的「查返利」按钮保留单独比对。
    /// 按钮这一块单独严比：明显不同的像素不超过 2%。按钮不在画面里或被弹层挡住读屏时不比，返回 false。
    private func assertLookupButton(_ image: UIImage, named name: String) throws -> Bool {
        // 每次读 frame 都是一次界面查询，云端很慢，只各读一次
        let target = element("lookup.open")
        guard target.exists else { return false }
        let lookup = target.frame, canvas = element("home.visual.canvas").frame
        guard !lookup.isEmpty, canvas.contains(lookup) else { return false }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__/HomeVisualScreenSnapshotTests/matrix-overlays.\(name).png")
        let shown = try XCTUnwrap(image.cgImage)
        let reference = try XCTUnwrap(UIImage(contentsOfFile: url.path)?.cgImage, "\(name)：基准读不出")
        XCTAssertEqual([shown.width, shown.height], [reference.width, reference.height], "\(name)：尺寸不同")
        let area = lookup.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
            .applying(CGAffineTransform(scaleX: image.scale, y: image.scale)).integral
        let now = try XCTUnwrap(HomeScreenShot.pixels(shown, area)).rgb
        let old = try XCTUnwrap(HomeScreenShot.pixels(reference, area)).rgb
        let different = stride(from: 0, to: now.count, by: 3).count { index in
            (0..<3).contains { abs(Int(now[index + $0]) - Int(old[index + $0])) > 32 }
        }
        XCTAssertLessThanOrEqual(Double(different) / Double(now.count / 3), 0.02,
                                 "\(name)：「查返利」按钮和基准不一样，基准可能过时")
        return true
    }

    func testEveryProductSectionAndFooterLightAndDark() throws {
        for dark in [false, true] {
            var item = HomeVisualCase.standard(level: "member")
            item.dark = dark
            try launch(item)
            for id in ["home.product.scroll.0", "home.product.grid.0", "home.product.feed.0", "home.footer"] {
                try alignForSnapshot(id, bottom: id == "home.footer")
                // #24 test-change（v5，编排定）：深色玻璃标签栏采样它底下的内容，那一条在复比之间有像素差（实现 r3-1：feed.0-dark
                // 4 次 3 绿，差异只在标签栏底下）。比对时按标签栏实际 frame 遮掉这一块；卡片区判据与阈值不动。
                // 标签栏本身由 ShellSystemTabBar* 用例守（显示、文字图标、品牌色、收起展开）。
                snapshot(name: "\(id)-\(dark ? "dark" : "light")", maskTabBar: true)
            }
        }
    }

    // 每种商品版式一条，云端机器慢时也不碰单条 600 秒上限；基准图文件名不变。
    func testStressAndNoRebateScrollBaselines() throws {
        try stressAndNoRebate("scroll")
    }

    func testStressAndNoRebateGridBaselines() throws {
        try stressAndNoRebate("grid")
    }

    func testStressAndNoRebateFeedBaselines() throws {
        try stressAndNoRebate("feed")
    }

    private func stressAndNoRebate(_ kind: String) throws {
        // 沿用拆分前已录的文件名。系统标签栏的玻璃有时深有时浅，这里遮住；标签栏本身由 ShellSystemTabBar* 用例守。
        let baseline = "testStressAndNoRebateBaselines()"
        for width in [320, 390] {
            try launch(.standard(scene: "stress_" + kind, width: width, category: "accessibilityExtraLarge"))
            let target = "home.product.\(kind).0"
            if width == 320, kind == "feed" {
                try alignWithFixedApproach(target)
            } else {
                try alignForSnapshot(target, tolerance: Self.samePixel)
            }
            snapshot(name: "stress-\(kind)-w\(width)", maskTabBar: true, testName: baseline)
        }
        // #24 test-change BR-PRICE-08：无返利展开截图仅测合法展示的淘宝礼金卡，保留同屏其他正常商品。
        try launch(.standard(scene: "no_rebate_tlj_" + kind))
        let info = try revealFullyVisible("home.info.\(kind).0")
        info.tap()
        XCTAssertTrue(element("home.info.content.\(kind).0").waitForExistence(timeout: 5))
        try alignForSnapshot("home.product.\(kind).0", tolerance: Self.samePixel)
        XCTAssertTrue(element("home.list").frame.contains(element("home.info.content.\(kind).0").frame),
                      "无返利展开文案必须完整进入截图")
        snapshot(name: "no-rebate-\(kind)-expanded", maskTabBar: true, testName: baseline)
    }

    /// #24 test-change（FU-IOS-NATIVE-TABBAR v3）：系统玻璃标签栏展开 / 收起的动画在 XCUI 按钮位置停稳后还会画几帧（实现 r1-2：
    /// 页脚用例 feed.0-dark、scroll.0-light 刚录完即比对不上）。截图前等画面停稳：间隔 0.3 秒连续两张整图逐字节相同才用；
    /// 4 秒内停不下（页面本身有动画，如加载骨架）就用最后一张，与改前一样。比对判据（precision 0.99 / perceptual 0.98）不变。
    private func stableShot(of canvas: XCUIElement) -> UIImage {
        var last = canvas.screenshot()
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            let next = canvas.screenshot()
            if next.pngRepresentation == last.pngRepresentation {
                return next.image
            }
            last = next
        }
        return last.image
    }

    /// 把 `area`（屏幕坐标，pt）在整窗截图里涂成纯色块（截图以 canvas 左上为原点，按截图自身的 scale 换算）。
    private func masked(_ image: UIImage, canvas: CGRect, area: CGRect) -> UIImage {
        let local = area.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
            .intersection(CGRect(origin: .zero, size: image.size))
        guard !local.isNull, !local.isEmpty else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { context in
            image.draw(at: .zero)
            UIColor.magenta.setFill()
            context.fill(local)
        }
    }

    private func assertSceneMarker(_ scene: String) {
        let markers = [
            "invalid": "home.loadFailed", "popup": "home.popup.close",
            "clipboard_card": "clipboard.cardList", "clipboard_no_price": "clipboard.cardList",
            "clipboard_material": "clipboard.cardList", "clipboard_30132": "clipboard.searchByName",
            "clipboard_network": "clipboard.retry", "invite": "clipboard.invite.confirm",
        ]
        if let id = markers[scene] {
            XCTAssertTrue(element(id).exists)
        }
    }

    @discardableResult
    private func snapshot(
        name: String,
        maskTabBar: Bool = false,
        file: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line
    ) -> UIImage {
        let canvas = element("home.visual.canvas")
        XCTAssertTrue(canvas.exists, "必须截整个真实 RootView（包含系统浮层）", file: file, line: line)
        var image = stableShot(of: canvas)
        XCTAssertGreaterThan(image.size.width, 0, file: file, line: line)
        if maskTabBar {
            let bar = ShellTabBar.bar(app)
            XCTAssertTrue(bar.exists, "要遮的标签栏不在", file: file, line: line)
            image = masked(image, canvas: canvas.frame, area: bar.frame)
        }
        // 仅让录缺图的 SnapshotTesting 失败继续；前面的场景、几何和命中前置检查仍立即失败。
        let previous = continueAfterFailure
        continueAfterFailure = ProcessInfo.processInfo.environment["COULI_RECORD_SNAPSHOTS"] == "1"
        defer { continueAfterFailure = previous }
        withSnapshotTesting(record: ProcessInfo.processInfo
            .environment["COULI_RECORD_SNAPSHOTS"] == "1" ? .missing : .never) {
                assertSnapshot(of: image, as: .image(precision: 0.99, perceptualPrecision: 0.98), named: name,
                               file: file, testName: testName, line: line)
            }
        return image
    }
}
