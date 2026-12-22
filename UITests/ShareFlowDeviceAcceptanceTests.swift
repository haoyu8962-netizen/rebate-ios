import XCTest

/// APP-13s 设备验收（编排写，不属实现者自测）：首页搜索 → 详情【分享赚】→ 分享页 → 先勾第 2 张、再勾第 1 张 → 编辑文案 →
/// 打开第 2 张大图 → 关闭 → 核对选择、序号与已编辑文案 →【分享】→ 系统面板关闭（应零交接）→【分享】→ 选「测试接收器」。
/// 接收器读到的内容由本测试之外读模拟器日志（子系统 com.couli.testreceiver）判定；本测试只断言 App 内可见状态，
/// 并把各阶段时间写到 COULI_SHOT_DIR/phases.txt 供对照日志时间。
/// 前置：同一模拟器已装测试接收器（couli-runs/NATIVE/APP-13s/receivers/ios）。
@MainActor
final class ShareFlowDeviceAcceptanceTests: XCTestCase {
    static let arguments = ShareFlowAcceptanceTests.arguments
    static let marker = "EDIT2NDCHECK"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testTwoImagesPreviewBackCancelAndHandoff() {
        let app = XCUIApplication()
        app.launchArguments += Self.arguments
        app.launch()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30), "进入 Tab 外壳")
        phase("launched")

        // 1–2 搜索 → 详情
        el(app, "home.search").tap()
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "进搜索页")
        field.tap()
        field.typeText("milk")
        app.buttons["search.submit"].tap()
        let card = el(app, "search.card.0")
        XCTAssertTrue(card.waitForExistence(timeout: 15), "1 搜索出结果")
        shot(app, "a01-search")
        card.tapCardBody()
        let entry = el(app, "product.share")
        XCTAssertTrue(entry.waitForExistence(timeout: 15), "2 详情底栏出现【分享赚】")
        shot(app, "a02-detail")

        // 3 分享页生成
        entry.tap()
        XCTAssertTrue(el(app, "share.page").waitForExistence(timeout: 10), "3 进分享页")
        let tile1 = el(app, "share.tile.1")
        XCTAssertTrue(tile1.waitForExistence(timeout: 15), "3 物料就绪（两张图）")
        pause(1.5)
        shot(app, "a03-ready")

        // 4 先清掉默认选择，再先勾第 2 张、后勾第 1 张
        for i in 0..<2 {
            let s = el(app, "share.tile.\(i).select")
            if s.exists, let v = s.value as? String, !v.isEmpty { s.tap(); pause() }
        }
        el(app, "share.tile.1.select").tap(); pause()
        el(app, "share.tile.0.select").tap(); pause()
        let v1 = el(app, "share.tile.1.select").value as? String ?? ""
        let v0 = el(app, "share.tile.0.select").value as? String ?? ""
        shot(app, "a04-selected-2-then-1")
        phase("selected tile1=\(v1) tile0=\(v0)")
        XCTAssertTrue(v1.contains("1") && v0.contains("2"), "4 序号：第 2 张=1、第 1 张=2（实际 \(v1) / \(v0)）")

        // 5 编辑文案
        el(app, "share.copy.edit").tap(); pause()
        let editor = el(app, "share.copy.editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "5 进入编辑")
        editor.tap()
        editor.typeText(Self.marker)
        el(app, "share.copy.done").tap(); pause()
        shot(app, "a05-edited")
        XCTAssertTrue(copyText(app).contains(Self.marker), "5 文案含已编辑内容")
        phase("edited")

        // 6 打开第 2 张大图
        tile1.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.75)).tap()
        XCTAssertTrue(el(app, "share.preview").waitForExistence(timeout: 5), "6 打开大图")
        pause()
        let pos = el(app, "share.preview.position").label
        shot(app, "a06-preview-2")
        phase("preview position=\(pos)")
        XCTAssertTrue(pos.hasPrefix("2"), "6 大图是第 2 张（实际 \(pos)）")

        // 7 返回
        el(app, "share.preview.close").tap(); pause()
        XCTAssertFalse(el(app, "share.preview").exists, "7 预览已关闭")
        let w1 = el(app, "share.tile.1.select").value as? String ?? ""
        let w0 = el(app, "share.tile.0.select").value as? String ?? ""
        shot(app, "a07-back")
        phase("back tile1=\(w1) tile0=\(w0)")
        XCTAssertEqual([w1, w0], [v1, v0], "7 返回后选择与序号不变")
        XCTAssertTrue(copyText(app).contains(Self.marker), "7 返回后已编辑文案仍在")

        // 8 分享 → 关闭面板（应零交接）
        phase("cancel-begin")
        el(app, "share.share").tap(); pause(2.5)
        shot(app, "a08-sheet")
        let close = app.buttons["Close"].firstMatch.exists ? app.buttons["Close"].firstMatch : app.buttons["关闭"].firstMatch
        if close.waitForExistence(timeout: 3) { close.tap() } else { app.swipeDown() }
        pause(2)
        shot(app, "a08b-after-cancel")
        phase("cancel-end")
        XCTAssertTrue(el(app, "share.page").exists, "8 取消后仍在分享页")

        // 9 分享 → 测试接收器
        phase("handoff-begin")
        el(app, "share.share").tap(); pause(2.5)
        var target = app.descendants(matching: .any)["测试接收器"].firstMatch
        if !target.waitForExistence(timeout: 3) {
            let more = app.descendants(matching: .any)["更多"].firstMatch
            if more.exists { more.tap(); pause(1.5) }
            target = app.descendants(matching: .any)["测试接收器"].firstMatch
        }
        XCTAssertTrue(target.waitForExistence(timeout: 5), "9 系统面板里有「测试接收器」")
        target.tap()
        pause(5)
        shot(app, "a09-receiver")
        let done = app.descendants(matching: .any)["receiver.done"].firstMatch
        if done.exists { done.tap() } else { app.swipeDown() }
        pause(2)
        phase("handoff-end")
        shot(app, "a10-back-to-couli")
        XCTAssertTrue(el(app, "share.page").waitForExistence(timeout: 5), "10 从接收器回到分享页")
        XCTAssertTrue(copyText(app).contains(Self.marker), "10 回来后已编辑文案仍在")
    }

    private func copyText(_ app: XCUIApplication) -> String {
        let t = el(app, "share.copy.text")
        return [t.label, t.value as? String ?? ""].joined(separator: " ")
    }

    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func pause(_ seconds: Double = 0.6) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private var dir: String? {
        let d = ProcessInfo.processInfo.environment["COULI_SHOT_DIR"]
        return d?.isEmpty == false ? d : nil
    }

    private func phase(_ text: String) {
        guard let dir else { return }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(text)\n"
        let url = URL(fileURLWithPath: dir).appendingPathComponent("phases.txt")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = app.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let dir {
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
