import XCTest

/// 单独加入隔离的 UI 测试目标。每次在全新专用模拟器中只预置一个损坏的 last-run.json。
/// 测试只操作本工具的 UI，不读写宿主文件，也不接收外部路径。
@MainActor
final class CorruptRecordUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.couli.localchecks.sample")

    private struct UnexpectedState: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) {
            errorDescription = reason
        }
    }

    override func setUp() async throws {
        continueAfterFailure = false
        try launch()
    }

    private func launch(restarting: Bool = false) throws {
        guard ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "Couli LocalCheck Corrupt QA" else {
            throw UnexpectedState("此项只能在单独预置损坏记录的 Couli LocalCheck Corrupt QA 模拟器运行")
        }
        try DedicatedSimulator.launch(app, restarting: restarting)
    }

    func testUnreadableRecordCanBeClearedOnlyAfterConfirmation() throws {
        try openCorruptSummary()
        capture("01-unreadable")
        try visible("results.clear").tap()
        _ = try visible("confirm.clear")
        try visible("cancel.clear").tap()
        try requireAbsent("confirm.clear")
        _ = try visible("results.clear")

        // 重新进入仍应有清理入口，证明取消没有删除文件。
        try launch(restarting: true)
        try openCorruptSummary()
        capture("02-kept-after-cancelling")
        try visible("results.clear").tap()
        try visible("confirm.clear").tap()
        try requireAbsent("confirm.clear")
        try expectNoFiles()

        try launch(restarting: true)
        try visible("home.summary").tap()
        try expectNoFiles()
        capture("03-empty-after-relaunch")
    }

    private func openCorruptSummary() throws {
        try visible("home.summary").tap()
        _ = try visible("results.empty")
        try requireAbsent("results.export")
        _ = try visible("results.clear")
    }

    private func expectNoFiles() throws {
        _ = try visible("results.empty")
        try requireAbsent("results.clear")
        try requireAbsent("results.export")
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func visible(_ id: String) throws -> XCUIElement {
        let target = element(id)
        for attempt in 0...3 {
            if target.waitForExistence(timeout: attempt == 0 ? 5 : 1), target.isHittable, target.isEnabled {
                return target
            }
            if attempt < 3 {
                app.swipeUp()
            }
        }
        throw UnexpectedState("缺少可用的 \(id)，停止操作")
    }

    private func requireAbsent(_ id: String) throws {
        guard element(id).waitForNonExistence(timeout: 5) else {
            throw UnexpectedState("不应出现 \(id)，停止操作")
        }
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
