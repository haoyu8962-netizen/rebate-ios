import XCTest

/// 系统分段（SwiftUI `Picker` + `.segmented`，订单「自购 / 分享」、搜索平台切换）的段定位。
/// 段上的读屏标识（`orders.tab.<scope>`、`search.tab.<平台>`）挂在段文字上，能否传到系统段按钮未验证；
/// 所以先按段标识找，找不到再按「分段控件（整组标识）+ 段名」找，最后按「任一分段控件里的同名段」找。
/// 选中状态（isSelected）只认系统段按钮，用 `button(...)`，不用按标识找到的元素（那可能是段里的文字）。
@MainActor
enum SegmentedTab {
    /// 用来点按的段：先标识、后分段控件 + 段名；等到其中一个出现（最多 `timeout` 秒）。
    static func segment(
        _ app: XCUIApplication, control: String, id: String, label: String, timeout: TimeInterval = 5
    ) -> XCUIElement {
        let byId = app.descendants(matching: .any)[id].firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if byId.exists {
                return byId
            }
            let segmentButton = button(app, control: control, label: label)
            if segmentButton.exists {
                return segmentButton
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return button(app, control: control, label: label)
    }

    /// 系统段按钮本身（带系统给的 isSelected）：整组标识找得到就在它里面找，否则在任一分段控件里按段名找。
    static func button(_ app: XCUIApplication, control: String, label: String) -> XCUIElement {
        let inControl = app.segmentedControls[control].buttons[label].firstMatch
        if inControl.exists {
            return inControl
        }
        return app.segmentedControls.buttons[label].firstMatch
    }

    /// 某段当前是否选中：读系统段按钮的 isSelected；段按钮按名找不到时退回按段标识找到的元素。
    static func isSelected(_ app: XCUIApplication, control: String, id: String, label: String) -> Bool {
        let segment = button(app, control: control, label: label)
        if segment.exists {
            return segment.isSelected
        }
        let byId = app.descendants(matching: .any)[id].firstMatch
        return byId.exists && byId.isSelected
    }

    // MARK: - 订单「自购 / 分享」

    /// 订单子 Tab 的段名（OrderKeys.tabSelfOrders / tabShareOrders 的文案）。
    static let orderScopeNames = ["self": "自购订单", "share": "分享订单"]

    static func orderScope(_ app: XCUIApplication, _ scope: String, timeout: TimeInterval = 5) -> XCUIElement {
        segment(app, control: "orders.tabs", id: "orders.tab.\(scope)", label: orderScopeNames[scope] ?? scope,
                timeout: timeout)
    }

    // MARK: - 搜索平台

    /// 搜索平台段名（文案键 platform.<平台>）。
    static let searchPlatformNames = ["taobao": "淘宝", "jd": "京东", "pdd": "拼多多"]

    static func searchPlatform(_ app: XCUIApplication, _ platform: String, timeout: TimeInterval = 5) -> XCUIElement {
        segment(app, control: "search.tabs", id: "search.tab.\(platform)",
                label: searchPlatformNames[platform] ?? platform, timeout: timeout)
    }

    static func searchPlatformSelected(_ app: XCUIApplication, _ platform: String) -> Bool {
        isSelected(app, control: "search.tabs", id: "search.tab.\(platform)",
                   label: searchPlatformNames[platform] ?? platform)
    }
}
