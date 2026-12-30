@testable import Couli
import DesignSystem
import Foundation
import Me
import MeCore
import SwiftUI
import UIKit
import UserNotifications
import XCTest

/// 第 4 批界面（R4 通知设置）：服务类推送开关之后有「系统权限」节和通知行，照实显示系统通知权限，点它去系统通知设置。
/// 依据：BR-ID-13 细则、app-notify-settings §6（G-S14）。页面是挂进窗口的生产 `SettingsScreen`；看画面上报的文字、读屏元素、点击后的副作用。
/// 不申请权限靠端口保证：`MeEnv` / `MeSystemPorts` 没有申请方法；`FakeMeSystem.permissionRequests` 没有任何地方会加，不拿它当证据。
@MainActor
final class NotifyPermissionRowTests: SettingsVisualTestCase {
    private let rowID = "notify.permission.push"
    private let statusID = "notify.permission.push.status"
    private let words = ["已允许", "未允许", "未申请"]

    override func setUp() async throws {
        try await super.setUp()
        // 必须在页面挂上之前打开，否则 SwiftUI 不建无障碍树
        try A11yTree.enable(self)
    }

    // MARK: - 取数

    private struct Stop {
        let object: NSObject
        let id: String
        let spoken: String

        @MainActor var isButton: Bool {
            object.accessibilityTraits.contains(.button)
        }
    }

    /// 读屏会停的每一处。
    private func stops() -> [Stop] {
        guard let window = page?.window else { return [] }
        return A11yTree.stops(window).map { object in
            let responds = object.responds(to: NSSelectorFromString("accessibilityIdentifier"))
            let id = responds ? object.value(forKey: "accessibilityIdentifier") as? String : nil
            return Stop(object: object, id: id ?? "",
                        spoken: (object.accessibilityLabel ?? "") + " " + (object.accessibilityValue ?? ""))
        }
    }

    private func spokenRow() -> String {
        stops().first { $0.id == rowID }?.spoken ?? ""
    }

    /// 在读屏元素上双击。
    private func activate(_ id: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        await waitUntil("读屏里没有 \(id)", file: file, line: line) { self.stops().contains { $0.id == id } }
        let target = try XCTUnwrap(stops().first { $0.id == id }, "没有 \(id)", file: file, line: line)
        XCTAssertTrue(target.object.accessibilityActivate(), "\(id) 激活没有响应", file: file, line: line)
        await settle()
    }

    /// 等读屏读到新状态，再让测量重报一次（「已允许」「未允许」同宽，只等测量可能拿到上一帧的字）。
    private func waitStatus(_ word: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        await waitUntil("通知行没有变成「\(word)」", file: file, line: line) { self.spokenRow().contains(word) }
        _ = try await frame(statusID, file: file, line: line)
    }

    // MARK: - 判据

    /// 画面与读屏都是这个状态；读屏只停一次，是按钮；不与隐私中心的行重号。
    private func assertRow(_ word: String, _ message: String, file: StaticString = #filePath,
                           line: UInt = #line) async throws {
        XCTAssertEqual(try text(statusID, file: file, line: line), word, "\(message)：画面状态", file: file, line: line)
        await waitUntil("\(message)：读屏里没有通知行", file: file, line: line) { !self.spokenRow().isEmpty }
        let rows = stops().filter { $0.id == rowID }
        XCTAssertEqual(rows.count, 1, "\(message)：读屏只停一次", file: file, line: line)
        let row = try XCTUnwrap(rows.first, file: file, line: line)
        XCTAssertTrue(row.spoken.contains("通知"), "\(message)：读屏「\(row.spoken)」有权限名", file: file, line: line)
        XCTAssertEqual(words.filter { row.spoken.contains($0) }, [word], "\(message)：读屏状态", file: file, line: line)
        XCTAssertTrue(row.isButton, "\(message)：读屏是按钮", file: file, line: line)
        let window = try XCTUnwrap(page?.window, file: file, line: line)
        let foreign = A11yTree.nodes(window).map(\.id).filter { $0.hasPrefix("privacy.permission") }
        XCTAssertEqual(foreign, [], "\(message)：不用隐私中心的标识", file: file, line: line)
    }

    /// 服务开关 → 「系统权限」标题 → 通知行，从上到下。
    private func assertSection(_ message: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let titles = try XCTUnwrap(page).probes.records.values.filter { $0.text == "系统权限" }
        XCTAssertEqual(titles.count, 1, "\(message)：一个「系统权限」标题", file: file, line: line)
        let title = try XCTUnwrap(titles.first, file: file, line: line).rect
        let card = try rect("notify.card", file: file, line: line)
        let row = try rect(rowID, file: file, line: line)
        XCTAssertGreaterThanOrEqual(title.minY, card.maxY, "\(message)：标题在服务卡之后", file: file, line: line)
        XCTAssertGreaterThanOrEqual(row.minY, title.maxY - 0.5, "\(message)：行在标题之后", file: file, line: line)
    }

    private func assertOpened(_ times: Int, _ message: String, file: StaticString = #filePath,
                              line: UInt = #line) throws {
        let system = try XCTUnwrap(page, file: file, line: line).fixture.system
        XCTAssertEqual(system.notificationSettingsOpened, times, "\(message)：系统通知设置", file: file, line: line)
        XCTAssertEqual(system.appSettingsOpened, 0, "\(message)：不是 App 总设置", file: file, line: line)
        XCTAssertEqual(system.opened, [], "\(message)：不开外部链接", file: file, line: line)
    }

    // MARK: - 四种系统状态

    func testGrantedRowOpensNotificationSettings() async throws {
        try await openNotify(Setup(push: "granted"), waitFor: statusID)
        try await assertRow("已允许", "已允许")
        try assertSection("已允许")
        XCTAssertFalse(has("notify.bar"), "已允许没有警告条")
        try assertOpened(0, "进页不自动跳")
        try await activate(rowID)
        try assertOpened(1, "点通知行一次")
    }

    /// 拒绝：原警告条和【去设置】还在，新行另给一个入口，两个入口各跳一次、互不遮挡。
    func testDeniedKeepsBarAndAddsRow() async throws {
        try await openNotify(waitFor: statusID)
        try await assertRow("未允许", "已拒绝")
        try assertSection("已拒绝")
        XCTAssertEqual(try text("notify.bar.text"), "通知权限已关闭，可以在系统设置中开启")
        XCTAssertEqual(try text("notify.goSettings.link"), "去设置")
        try assertDisjoint(rect("notify.bar"), rect(rowID), "警告条 / 通知行")
        try await activate("notify.goSettings")
        try assertOpened(1, "【去设置】")
        try await activate(rowID)
        try assertOpened(2, "通知行")
    }

    /// iOS 未决定（BR-ID-13 细则）：只有中性提示，没有任何去设置或开启的按钮。行画不画都行；画了就写「未申请」、不能点。
    func testNotAskedHasNoWayToSettings() async throws {
        try await openNotify(Setup(push: "not_asked"), waitFor: "notify.neutral")
        await waitUntil("无障碍树没有建好") { self.stops().contains { $0.id == "notify.switch" } }
        XCTAssertEqual(try text("notify.neutral.text"), "购物后回到 App 时，可以在订单同步提示里开启通知")
        XCTAssertFalse(has("notify.bar"), "不是警告条")
        if has(statusID) {
            XCTAssertEqual(try text(statusID), "未申请")
        }
        for wrong in ["已允许", "未允许"] {
            XCTAssertFalse(allTexts.contains(wrong), "未决定不能写「\(wrong)」")
        }
        let buttons = stops().filter(\.isButton)
        for button in buttons {
            XCTAssertFalse(button.id.hasPrefix("notify.permission"), "未决定时通知行不是按钮")
            for word in ["去设置", "开启通知"] {
                XCTAssertFalse(button.spoken.contains(word), "未决定时没有「\(word)」按钮")
            }
        }
        for stop in stops() where stop.id.hasPrefix("notify.permission") {
            _ = stop.object.accessibilityActivate()
        }
        await settle()
        try assertOpened(0, "未决定时点哪里都不跳")
    }

    /// 除「已允许」「未决定」外一律按已关闭（G-S14）：行与警告条说同一件事，不认识的值也不能当已允许或未申请。
    func testOtherStatusesReadAsNotAllowed() async throws {
        for raw in ["denied", "unavailable", "unrecognized_value"] {
            try await openNotify(Setup(push: raw), waitFor: statusID)
            XCTAssertTrue(has("notify.bar"), "\(raw)：警告条")
            try await assertRow("未允许", raw)
        }
    }

    /// 系统授权状态到四个原始值的对应；系统以后新增的状态不能落到已允许。
    func testSystemStatusMapping() throws {
        XCTAssertEqual(PermissionSystem.pushStatus(.notDetermined), "not_asked")
        XCTAssertEqual(PermissionSystem.pushStatus(.denied), "permanently_denied")
        XCTAssertEqual(PermissionSystem.pushStatus(.authorized), "granted")
        XCTAssertEqual(PermissionSystem.pushStatus(.provisional), "granted")
        let future = try XCTUnwrap(UNAuthorizationStatus(rawValue: 99))
        XCTAssertEqual(PermissionSystem.pushStatus(future), "unavailable")
    }

    // MARK: - 与服务类推送互相独立

    /// 换上指定的服务开关后端，进通知页。
    private func openNotify(push: String, backend: RecordingNotifyBackend) async throws {
        let (host, _) = try await open(Setup(push: push))
        host.useCustomPage(routes: nil, nickname: host.fixture.nickname, notify: backend)
        host.mount(host.canvas)
        _ = try await frame { $0.controller?.state.cacheBytes != nil }
        try tapRow(SettingsItems.idNotify)
        _ = try await frame(statusID) { $0.controller?.notify?.state.loading == false }
    }

    /// 开关与系统权限相反时各说各的；切开关不改权限状态、不跳设置，点通知行不写开关。
    func testStatusIgnoresServiceSwitch() async throws {
        for (push, word, service) in [("granted", "已允许", false), ("permanently_denied", "未允许", true)] {
            let backend = RecordingNotifyBackend(service: service)
            try await openNotify(push: push, backend: backend)
            XCTAssertEqual(try settings.notify?.state.service, service, "前提：开关与权限相反")
            try await assertRow(word, "\(push)，开关 \(service)")
            try await activate("notify.switch")
            await waitUntil("开关没有写入") {
                backend.puts == [!service] && (try? self.settings.notify?.state.switching) == false
            }
            _ = try await frame(statusID)
            try await assertRow(word, "\(push)，切开关之后")
            try assertOpened(0, "切开关不跳设置")
            try await activate(rowID)
            try assertOpened(1, "点通知行")
            XCTAssertEqual(backend.puts, [!service], "点通知行不写开关")
            XCTAssertEqual(try settings.notify?.state.service, !service, "点通知行不动开关")
        }
    }

    /// 开关读取失败、或公开版没有开关：通知行照常显示、照常可点。
    func testRowSurvivesWithoutServiceSwitch() async throws {
        try await openNotify(push: "granted", backend: RecordingNotifyBackend(service: true, readable: false))
        XCTAssertNotNil(try settings.notify?.state.error, "前提：开关读取失败")
        try await assertRow("已允许", "开关读取失败")
        try await openNotify(Setup(push: "permanently_denied", noSwitch: true), waitFor: statusID)
        XCTAssertFalse(has("notify.switch"), "前提：没有开关")
        try await assertRow("未允许", "没有开关")
        try assertSection("没有开关")
        try await activate(rowID)
        try assertOpened(1, "没有开关")
    }

    // MARK: - 回前台

    /// 从系统设置回来：页面收到前台事件后自己重查，行与提示条一起变；允许后又关掉也要跟着变。
    func testForegroundRefreshesRow() async throws {
        let (host, _) = try await open(Setup(push: "permanently_denied"))
        host.useCustomPage(routes: nil, nickname: host.fixture.nickname, notify: host.fixture.notify)
        let box = NotifyPhaseBox()
        let screen = try AnyView(SettingsScreen(host: XCTUnwrap(host.custom).host))
        host.mountScreen(AnyView(NotifyPhaseScreen(box: box, screen: screen)), canvas: host.canvas)
        _ = try await frame { $0.controller?.state.cacheBytes != nil }
        try tapRow(SettingsItems.idNotify)
        _ = try await frame(statusID)
        try await assertRow("未允许", "离开前")
        for (raw, word) in [("granted", "已允许"), ("permanently_denied", "未允许")] {
            box.phase = .background
            await quietWindow(0.2)
            host.fixture.system.status["push"] = raw
            box.phase = .active
            try await waitStatus(word)
            try await assertRow(word, "回前台 \(raw)")
            XCTAssertEqual(has("notify.bar"), raw != "granted", "回前台 \(raw)：警告条同步")
        }
        try assertOpened(0, "回前台不自动跳")
    }

    /// 还没查到时不写任何状态；回前台的新结果先到、旧查询晚到，旧结果不能盖掉新的。
    func testUnknownShowsNothingAndLateAnswerIsIgnored() async throws {
        let host = try fresh(Setup())
        let app = host.fixture.me
        let env = HeldPermissionEnv(base: app)
        addTeardownBlock { @MainActor in env.releaseAll() }
        let deps = MeDeps(api: app.deps.api, env: env, gates: app.gates, texts: app.deps.texts, local: app.local,
                          mask: app.mask, nickname: host.fixture.nickname, notify: host.fixture.notify)
        let settings = SettingsController(deps: deps, identity: env.identity(), page: nil)
        let pageHost = MePageHost(settings)
        pageHost.onAppear = { [weak settings] in settings?.refresh() }
        let box = NotifyPhaseBox()
        host.mountScreen(AnyView(NotifyPhaseScreen(box: box, screen: AnyView(SettingsScreen(host: pageHost)))),
                         canvas: host.canvas)
        _ = await host.stable { _ in settings.state.cacheBytes != nil && deps.repo.state.me != nil }
        let entry = try XCTUnwrap(settings.model().groups.flatMap(\.rows).first { $0.id == SettingsItems.idNotify })
        SettingsActions.make(settings, settings.state).row(entry)
        _ = await host.stable { env.queries == 1 && $0.probes["notify.switch"] != nil }
        for word in words {
            XCTAssertFalse(allTexts.contains(word), "还没查到，画面不能写「\(word)」")
            XCTAssertFalse(stops().contains { $0.spoken.contains(word) }, "还没查到，读屏不能读「\(word)」")
        }
        XCTAssertFalse(has("notify.bar") || has("notify.neutral"), "还没查到，不下结论")

        box.phase = .background
        await quietWindow(0.2)
        box.phase = .active
        await waitUntil("回前台没有重查") { env.queries == 2 }
        env.release(1, "permanently_denied")
        try await waitStatus("未允许")
        env.release(0, "granted")
        await quietWindow(0.3)
        _ = await host.stable { $0.probes[self.statusID] != nil }
        try await assertRow("未允许", "旧查询晚到")
        XCTAssertTrue(has("notify.bar"), "旧查询晚到，警告条还在")
    }

    // MARK: - 大字与窄屏

    /// AX3 × 390 / 320：状态和行内每段字都完整、真放大，行可点、不出屏、不压住警告条与服务卡。
    func testLargeTextNarrow() async throws {
        for width in [390, 320] as [CGFloat] {
            for (push, word) in [("permanently_denied", "未允许"), ("granted", "已允许")] {
                let message = "AX3 \(width) \(push)"
                let canvas = SettingsVisualHost.Canvas(width: width, height: 3000, size: .accessibility3)
                try await openNotify(Setup(canvas: canvas, push: push), waitFor: statusID)
                try await assertRow(word, message)
                try assertSection(message)
                let row = try rect(rowID)
                assertInside(row, CGRect(x: 0, y: 0, width: width, height: 3000), "\(message)：行在屏内")
                XCTAssertGreaterThanOrEqual(row.height, 43.5, "\(message)：可点高度")
                let parts = try XCTUnwrap(page).probes.ids(prefix: rowID + ".").filter { try !text($0).isEmpty }
                for id in parts {
                    try assertWhole(id, inside: row, "\(message) \(id)")
                }
                let status = try record(statusID)
                XCTAssertGreaterThan(status.fontSize, status.baseFontSize * 1.3, "\(message)：状态真放大")
                try assertDisjoint(row, rect("notify.card"), "\(message)：通知行 / 服务卡")
                if push != "granted" {
                    try assertDisjoint(row, rect("notify.bar"), "\(message)：通知行 / 警告条")
                }
            }
        }
    }
}
