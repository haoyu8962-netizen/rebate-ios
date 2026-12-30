import Foundation
import XCTest

/// 只加入隔离的测试宿主。启动已安装的体验包，不重装，不清空旧记录。
@MainActor
final class PreviewLinksUITests: XCTestCase {
    private lazy var app = XCUIApplication(bundleIdentifier: "com.couli.localchecks.sample")
    private lazy var system = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private struct Refused: LocalizedError {
        let errorDescription: String?

        init(_ reason: String) {
            errorDescription = reason
        }
    }

    private enum Demo: String, CaseIterable {
        case share, paste, jump, callback

        var title: String {
            switch self {
            case .share: "分享回显"
            case .paste: "粘贴识别"
            case .jump: "平台跳转"
            case .callback: "链接回跳"
            }
        }
    }

    private enum Confirmation: String {
        case cancel = "取消"
        case open = "打开"
    }

    private func validateSimulator() throws {
        #if targetEnvironment(simulator)
        let process = ProcessInfo.processInfo
        let environment = process.environment
        let version = process.operatingSystemVersion
        guard version.majorVersion == 27, version.minorVersion == 3,
              environment["SIMULATOR_DEVICE_NAME"] == "凑狸联调（本地样例）",
              let actual = environment["SIMULATOR_UDID"],
              let expected = environment["COULI_LOCAL_PREVIEW_UDID"],
              UUID(uuidString: expected) != nil, actual == expected else {
            throw Refused("须在预先指定且编号完全匹配的 iOS 27.3 凑狸联调专用模拟器运行")
        }
        #else
        throw Refused("体验包链接验收不能在真机运行")
        #endif
    }

    func testDemoLinksOnlyNavigateBeforeManualCheckAndExport() async throws {
        continueAfterFailure = false
        try validateSimulator()
        guard #available(iOS 16.4, *) else { throw Refused("此系统不支持测试链接入口") }
        // 有上次尝试遗留的本工具确认框时，先只取消这一框。之后才从首页建立本次基线。
        _ = try respondIfPresent(.cancel)
        try launchHome()
        capture("00-home")
        for demo in Demo.allCases {
            try requireUnobstructedHost()
            let link = "couli-local-sample://demo/" + demo.rawValue
            let url = try XCTUnwrap(URL(string: link))
            guard url.absoluteString == link else { throw Refused("演示链接不匹配") }
            XCUIDevice.shared.system.open(url)
            try await awaitDestination(demo)
            try verifyIdlePage(demo)
            capture("01-demo-" + demo.rawValue)
        }
        // 重新打开同一个已装包回首页，四个演示入口均未点击运行。
        try launchHome()
        try tap("home.run")
        let completed = try visible("home.complete", timeout: 30)
        capture("02-manual-run")
        guard completed.label.contains("通过 55 / 55") else {
            throw Refused("手动运行未全部通过，保留当前样例以便复核")
        }
        try tap("home.summary")
        try tap("results.export")
        _ = try visible("results.saved")
        try requireUnobstructedHost()
        capture("03-exported")
    }

    private func launchHome() throws {
        app.launch()
        guard app.wait(for: .runningForeground, timeout: 12),
              app.navigationBars["凑狸联调"].waitForExistence(timeout: 5) else {
            throw Refused("已安装的凑狸联调体验包没有进入首页")
        }
        _ = try visible("home.run")
        try requireIdle()
    }

    /// 仅接受一张系统确认框、一个完整问题和两个精确按钮。绝不在整屏按按钮名查找。
    private func respondIfPresent(_ choice: Confirmation) throws -> Bool {
        let alerts = system.alerts.allElementsBoundByAccessibilityElement
        let sheets = system.sheets.allElementsBoundByAccessibilityElement
        let dialogs = alerts + sheets
        guard !dialogs.isEmpty else { return false }
        guard dialogs.count == 1, let dialog = dialogs.first else {
            throw Refused("系统弹窗不唯一，未执行任何点击")
        }
        let lines = dialog.staticTexts.allElementsBoundByAccessibilityElement.map(\.label)
        let titles = Set(([dialog.label] + lines).filter { !$0.isEmpty })
        let buttons = dialog.buttons.allElementsBoundByAccessibilityElement
        guard titles == ["在“凑狸样例回显”中打开？"],
              buttons.count == 2, Set(buttons.map(\.label)) == ["取消", "打开"],
              let button = buttons.first(where: { $0.label == choice.rawValue }),
              dialog.exists, button.isEnabled, button.isHittable else {
            throw Refused("不是预期的中文样例打开确认框，未点击")
        }
        button.tap()
        // 取消旧确认或接受本次请求后，重新在系统根节点查找，不能把旧元素失效当作清场。
        guard system.alerts.firstMatch.waitForNonExistence(timeout: 5),
              system.sheets.firstMatch.waitForNonExistence(timeout: 5),
              !system.alerts.firstMatch.exists else {
            throw Refused("样例确认框仍在，停止操作")
        }
        return true
    }

    private func awaitDestination(_ demo: Demo) async throws {
        var accepted = false
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if !accepted, try respondIfPresent(.open) {
                accepted = true
            }
            if app.state == .runningForeground, app.navigationBars[demo.title].exists,
               element("page.run").exists {
                return
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw Refused("未在样例应用前台进入「\(demo.title)」")
    }

    private func verifyIdlePage(_ demo: Demo) throws {
        try requireUnobstructedHost()
        try requireIdle()
        let action = element("page.run")
        guard app.navigationBars[demo.title].exists, action.exists, action.isHittable, action.isEnabled,
              !element("home.run").exists, !element("share.sheet").exists else {
            throw Refused("演示链接未停留在指定的单项检查页")
        }
    }

    private func requireIdle() throws {
        // 已保存的旧样例可原样显示。运行中有取消按钮，本进程完成后有完成标记。
        let runningOrDone = NSPredicate(format: "identifier IN %@", ["home.cancel", "home.complete"])
        let unexpected = app.descendants(matching: .any).matching(runningOrDone).firstMatch
        guard !unexpected.waitForExistence(timeout: 0.8) else {
            throw Refused("未点击运行前已出现运行中或完成状态")
        }
        try requireUnobstructedHost()
    }

    private func requireUnobstructedHost() throws {
        guard app.state == .runningForeground, !system.alerts.firstMatch.exists, !system.sheets.firstMatch.exists,
              !app.alerts.firstMatch.exists, !app.sheets.firstMatch.exists else {
            throw Refused("样例应用不在前台或有其他弹窗，停止操作")
        }
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func visible(_ id: String, timeout: TimeInterval = 4) throws -> XCUIElement {
        let target = element(id)
        for attempt in 0...4 {
            try requireUnobstructedHost()
            if target.waitForExistence(timeout: attempt == 0 ? timeout : 1), target.isHittable, target.isEnabled {
                return target
            }
            if attempt < 4 {
                try requireUnobstructedHost()
                app.swipeUp()
            }
        }
        throw Refused("未找到可见控件 \(id)")
    }

    private func tap(_ id: String) throws {
        let target = try visible(id)
        try requireUnobstructedHost()
        target.tap()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
