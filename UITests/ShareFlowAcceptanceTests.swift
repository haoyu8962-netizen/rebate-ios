import XCTest

/// APP-13s 分享商品页切片的复现入口（给编排在模拟器上走一遍、留截图用）：**只做导航与截图，不做断言、不替代人工验收**。
/// 下面的 `XCTAssertTrue(waitForExistence)` 只是「走到了这一步」的前置等待，不判定任何验收项。
///
/// 路径：首页搜索框 → 搜「milk」→ 淘宝 Tab 第 1 张合成商品（tb:milk）→ 详情底栏【分享赚】→ 分享页（生成）→ 勾第 2 张图 →
/// 点第 2 张开大图 → 关闭 →【编辑】文案再【取消】→ 点【分享】弹系统分享面板 → 关掉面板。
///
/// 需要的启动参数（Debug 包，本机假服务，不连网）：
///   -CouliPrivacyPreset consented -CouliFakeLoginServer -CouliUpdateReset 1 -CouliHideDebugInfo 1
///   -CouliFakeTradeLoggedIn（已登录、已绑手机的假账号）-CouliRouteAvailable ProductShare（路由可用性覆盖：本构建按可用打开分享页）
/// 可选：环境变量 TEST_RUNNER_COULI_SHARE_SCENARIO 原样作为 `-CouliFakeShare` 的值（lost / fail / auth / slow / imgfail，可逗号组合；
/// 见 App/Sources/Debug/DebugFakeShare.swift）；TEST_RUNNER_COULI_SHOT_DIR 时截图另存到该目录（另有 XCTest 附件）。
@MainActor
final class ShareFlowAcceptanceTests: XCTestCase {
    static let arguments = [
        "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
        "-CouliHideDebugInfo", "1", "-CouliFakeTradeLoggedIn", "-CouliRouteAvailable", "ProductShare",
    ]

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testWalkFromHomeSearchToSystemShareSheet() {
        let app = XCUIApplication()
        app.launchArguments += Self.arguments
        if let scenario = ProcessInfo.processInfo.environment["COULI_SHARE_SCENARIO"], !scenario.isEmpty {
            app.launchArguments += ["-CouliFakeShare", scenario]
        }
        app.launch()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30), "前置：进入 Tab 外壳")
        save(app, "share-0-home")
        openShareFromHomeSearch(app)
        let second = element(app, "share.tile.1")
        guard second.waitForExistence(timeout: 15) else {
            // 生成失败场景（fail / auth / lost）停在失败弹窗：只截图，留给人工判断
            save(app, "share-3-failed")
            return
        }
        pause(1.5)
        save(app, "share-4-ready")
        selectAndPreviewSecondImage(app, second)
        enterAndLeaveCopyEditing(app)
        openAndCloseSystemShareSheet(app)
    }

    /// 文案【编辑】→ 截编辑态（输入框 + 锁定的口令行与口径句）→【取消】。
    private func enterAndLeaveCopyEditing(_ app: XCUIApplication) {
        let edit = element(app, "share.copy.edit")
        guard edit.waitForExistence(timeout: 5), edit.isHittable else { return }
        edit.tap()
        pause()
        save(app, "share-7b-editing")
        let cancel = element(app, "share.copy.cancel")
        if cancel.exists, cancel.isHittable {
            cancel.tap()
            pause()
        }
    }

    /// 首页搜索框 → 搜「milk」→ 第 1 张卡进详情 → 【分享赚】→ 分享页。
    private func openShareFromHomeSearch(_ app: XCUIApplication) {
        element(app, "home.search").tap()
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "前置：进搜索页")
        field.tap()
        field.typeText("milk")
        app.buttons["search.submit"].tap()
        let card = element(app, "search.card.0")
        XCTAssertTrue(card.waitForExistence(timeout: 15), "前置：有搜索结果")
        save(app, "share-1-search")
        card.tapCardBody()
        let entry = element(app, "product.share")
        XCTAssertTrue(entry.waitForExistence(timeout: 15), "前置：详情底栏有【分享赚】（需 -CouliRouteAvailable ProductShare）")
        pause()
        save(app, "share-2-detail")
        entry.tap()
        XCTAssertTrue(element(app, "share.page").waitForExistence(timeout: 10), "前置：进分享页")
        save(app, "share-3-generating")
    }

    /// 勾第 2 张（蓝底三角）→ 点第 2 张开大图 → 关闭回到原页面。
    private func selectAndPreviewSecondImage(_ app: XCUIApplication, _ second: XCUIElement) {
        let select = element(app, "share.tile.1.select")
        if select.exists, select.isHittable {
            select.tap()
            pause()
            save(app, "share-5-second-selected")
        }
        // 点格子左下部（右上角是序号圈），开大图
        second.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.75)).tap()
        if element(app, "share.preview").waitForExistence(timeout: 5) {
            pause()
            save(app, "share-6-preview")
            element(app, "share.preview.close").tap()
            pause()
        }
        save(app, "share-7-back-from-preview")
    }

    /// 点【分享】弹系统分享面板 → 关掉面板（面板自己的关闭按钮；找不到就下滑）。
    private func openAndCloseSystemShareSheet(_ app: XCUIApplication) {
        let share = element(app, "share.share")
        guard share.waitForExistence(timeout: 5), share.isHittable else { return }
        share.tap()
        pause(2)
        save(app, "share-8-system-sheet")
        let close = app.buttons["Close"].firstMatch
        if close.waitForExistence(timeout: 3) {
            close.tap()
        } else {
            app.swipeDown()
        }
        pause()
        save(app, "share-9-after-sheet")
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func pause(_ seconds: Double = 0.6) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func save(_ app: XCUIApplication, _ name: String) {
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["COULI_SHOT_DIR"], !dir.isEmpty {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
