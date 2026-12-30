import XCTest

/// 只从专用工具向自己的回显扩展发送两个内置样例。面板没有准确的目标时留图失败。
@MainActor
final class LocalEchoUITests: XCTestCase {
    private let host = XCUIApplication(bundleIdentifier: "com.couli.localchecks.sample")
    private let echoID = "com.couli.localchecks.sample.echo"
    private let echoName = "凑狸样例回显"
    private let moreLabels = ["更多", "More"]

    private struct Unavailable: LocalizedError {
        let errorDescription: String?
        init(_ message: String) {
            errorDescription = message
        }
    }

    override func setUp() async throws {
        continueAfterFailure = false
        try DedicatedSimulator.launch(host)
    }

    func testTextThroughSystemShareSheet() throws {
        try exercise("share.taobao.text")
    }

    func testMixedAttachmentsThroughSystemShareSheet() throws {
        try exercise("share.taobao.mixed")
    }

    private func exercise(_ id: String) throws {
        try control("home.share").tap()
        try control("page.run").tap()
        try control("result." + id).tap()
        _ = try control("details." + id)
        let share = try control("share.sheet")
        capture(id + "-01-detail")
        share.tap()
        try chooseEcho(id)

        let expected = "echo." + id
        let echo = try control(expected, inEcho: expected)
        capture(id + "-04-echo")
        try control("echo.save", inEcho: expected).tap()
        try verifyStatus("已在本机保存 LocalEcho.json。", sample: expected)
        capture(id + "-05-saved")
        try control("echo.clear", inEcho: expected).tap()
        try verifyStatus("本机回显文件已清除。", sample: expected)
        capture(id + "-06-cleared")
        let close = try control("echo.close", inEcho: expected)
        close.tap()
        if !close.waitForNonExistence(timeout: 10) || echo.exists {
            capture(id + "-close-failed")
            throw Unavailable("回显扩展未关闭")
        }
    }

    private func chooseEcho(_ id: String) throws {
        let own = NSPredicate(format: "identifier == %@ OR label == %@", echoID, echoName)
        let more = NSPredicate(format: "label IN %@", moreLabels)
        let panel = host.descendants(matching: .any)
        let choices = panel.matching(NSCompoundPredicate(orPredicateWithSubpredicates: [own, more]))
        _ = choices.firstMatch.waitForExistence(timeout: 10)
        capture(id + "-02-system-sheet")

        if let target = exactChoice(own), isEcho(target) {
            target.tap()
            return
        }
        // 不按位置猜应用，不点击系统推荐、联系人或其他操作。只允许展开应用列表。
        if let button = exactChoice(more), moreLabels.contains(button.label) {
            button.tap()
            _ = panel.matching(own).firstMatch.waitForExistence(timeout: 6)
            capture(id + "-03-more-apps")
            if let target = exactChoice(own), isEcho(target) {
                target.tap()
                return
            }
        }
        capture(id + "-missing-own-extension")
        throw Unavailable("系统分享面板内找不到可点击的凑狸样例回显，未选择其他应用")
    }

    private func isEcho(_ item: XCUIElement) -> Bool {
        item.identifier == echoID || item.label == echoName
    }

    /// 同一个按钮和它的标签可同时出现。若有两个不同位置的同名操作，拒绝猜测。
    private func exactChoice(_ predicate: NSPredicate) -> XCUIElement? {
        // 只查系统分享面板或它的应用列表，不在整屏按文字猜测可点区域。
        let sheet = host.descendants(matching: .any).matching(identifier: "ActivityListView")
        for scope in [sheet, host.sheets, host.collectionViews, host.tables] {
            let matches = scope.descendants(matching: .any).matching(predicate).allElementsBoundByAccessibilityElement
            let candidates = matches.filter {
                [.button, .cell, .staticText, .icon].contains($0.elementType) && $0.isEnabled && $0.isHittable
            }
            guard let first = candidates.first else { continue }
            guard candidates.allSatisfy({ first.frame.intersects($0.frame) }) else { return nil }
            return first
        }
        return nil
    }

    private func verifyStatus(_ message: String, sample: String) throws {
        _ = try control("echo.status", inEcho: sample)
        let match = NSPredicate(format: "identifier == %@ AND (label == %@ OR value == %@)",
                                "echo.status", message, message)
        if !host.descendants(matching: .any).matching(match).firstMatch.waitForExistence(timeout: 5) {
            capture(sample + "-wrong-status")
            throw Unavailable("回显文件的状态不符，预期为 \(message)")
        }
    }

    private func control(_ id: String, inEcho sample: String? = nil) throws -> XCUIElement {
        let target = host.descendants(matching: .any).matching(identifier: id).firstMatch
        _ = target.waitForExistence(timeout: id == sample ? 12 : 3)
        for _ in 0..<6 {
            if target.exists, target.isHittable, target.isEnabled {
                return target
            }
            if let sample {
                // 只有确认是自有扩展时才在它的滚动区操作。不能在分享面板中盲滑。
                guard let scroll = echoScroll(sample) else { break }
                if target.exists, target.frame.midY < scroll.frame.minY {
                    scroll.swipeDown()
                } else {
                    scroll.swipeUp()
                }
            } else {
                host.swipeUp()
            }
        }
        capture("missing-" + id)
        throw Unavailable("找不到可用控件 \(id)")
    }

    private func echoScroll(_ sample: String) -> XCUIElement? {
        for container in [host.scrollViews, host.collectionViews, host.tables] {
            for anchor in [sample, "echo.save", "echo.clear", "echo.close"] {
                let scroll = container.containing(.any, identifier: anchor).firstMatch
                if scroll.exists, scroll.isHittable {
                    return scroll
                }
            }
        }
        return nil
    }

    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}
