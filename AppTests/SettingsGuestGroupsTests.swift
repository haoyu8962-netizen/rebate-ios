@testable import Couli
import DesignSystem
import Foundation
import MeCore
import SwiftUI
import UIKit
import XCTest

/// 第 4 批界面（R4 my-settings.js 游客设置）：游客设置页画成「隐私」「通用」两组，底部说明 + 去登录。
/// 只改显示层：执行器给的条目（G-S03 向量，一组六行）、行的去向、请求次数、基本模式与会员页都不变。
/// 页面是真实 App 组装后挂进窗口的生产 `SettingsScreen`；看两处：组件上报的测量（画在哪）、无障碍树（读屏听到什么、有没有重复）。
@MainActor
final class SettingsGuestGroupsTests: SettingsVisualTestCase {
    /// 读屏会停的一处。
    private struct Stop {
        let object: NSObject
        let id: String
        let label: String
        let header: Bool
    }

    private struct Group {
        let probe: String
        let title: String
        let rows: [String]
    }

    private let groups = [
        Group(probe: "settings.group.privacy", title: "隐私", rows: ["privacy_center", "agreement"]),
        Group(probe: "settings.group.general", title: "通用",
              rows: ["clipboard_auto", "clear_cache", "help", "about"]),
    ]

    private var guestRows: [String] {
        groups.flatMap(\.rows).map { "settings.row." + $0 }
    }

    override func setUp() async throws {
        try await super.setUp()
        // 必须在页面挂上之前打开，否则 SwiftUI 不建无障碍树
        try A11yTree.enable(self)
    }

    // MARK: - 取数

    /// 已上报的组卡（不含 `.title`、`.divider.N`）。
    private func shownCards() throws -> [String] {
        try XCTUnwrap(page).probes.ids(prefix: "settings.group.")
            .filter { $0.split(separator: ".").count == 3 }
    }

    private func shownTitles() throws -> [String] {
        try XCTUnwrap(page).probes.ids(prefix: "settings.group.").filter { $0.hasSuffix(".title") }
    }

    /// 已上报的行，按画面从上到下。
    private func shownRows() throws -> [String] {
        let probes = try XCTUnwrap(page).probes
        return probes.ids(prefix: "settings.row.").filter { $0.split(separator: ".").count == 3 }
            .sorted { (probes[$0]?.rect.minY ?? 0) < (probes[$1]?.rect.minY ?? 0) }
    }

    /// 读屏顺序。等到 `last` 出现再取（无障碍树比画面晚一拍）。
    private func stops(until last: String, file: StaticString = #filePath, line: UInt = #line) async throws -> [Stop] {
        let window = try XCTUnwrap(page?.window, file: file, line: line)
        func read() -> [Stop] {
            A11yTree.stops(window).map { object in
                let responds = object.responds(to: NSSelectorFromString("accessibilityIdentifier"))
                let id = responds ? object.value(forKey: "accessibilityIdentifier") as? String : nil
                return Stop(object: object, id: id ?? "", label: object.accessibilityLabel ?? "",
                            header: object.accessibilityTraits.contains(.header))
            }
        }
        await waitUntil("无障碍树里没有 \(last)", file: file, line: line) { read().contains { $0.id == last } }
        return read()
    }

    // MARK: - 判据

    /// 画面：恰好两组、标题文字、每组的行与顺序、行在自己的卡里且互不重叠、分隔线条数。
    private func assertTwoGroups(_ message: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try shownCards(), groups.map(\.probe).sorted(), "\(message)：恰好两张组卡", file: file, line: line)
        XCTAssertEqual(try shownTitles(), groups.map { $0.probe + ".title" }.sorted(), "\(message)：两个组标题",
                       file: file, line: line)
        XCTAssertEqual(try shownRows(), guestRows, "\(message)：六行从上到下，没有账户行", file: file, line: line)
        var above: CGFloat = 0
        for group in groups {
            let card = try rect(group.probe, file: file, line: line)
            let title = try record(group.probe + ".title", file: file, line: line)
            XCTAssertEqual(title.text, group.title, "\(message)：组标题", file: file, line: line)
            XCTAssertGreaterThan(title.rect.minY, above, "\(message)：\(group.title) 在上一组下面", file: file, line: line)
            XCTAssertLessThanOrEqual(title.rect.maxY, card.minY, "\(message)：\(group.title) 标题在卡上方", file: file,
                                     line: line)
            var previous = card.minY
            for name in group.rows {
                let row = try rect("settings.row." + name, file: file, line: line)
                assertInside(row, card, "\(message)：\(name) 在「\(group.title)」卡内", file: file, line: line)
                XCTAssertGreaterThanOrEqual(row.minY + 0.5, previous, "\(message)：\(name) 不压上一行", file: file,
                                            line: line)
                previous = row.maxY
            }
            for index in 0..<(group.rows.count - 1) {
                XCTAssertTrue(has("\(group.probe).divider.\(index)"), "\(message)：\(group.title) 第 \(index) 条分隔线",
                              file: file, line: line)
            }
            XCTAssertFalse(has("\(group.probe).divider.\(group.rows.count - 1)"), "\(message)：末行下没有线", file: file,
                           line: line)
            above = card.maxY
        }
        let copy = try rect("settings.guest.text", file: file, line: line)
        XCTAssertGreaterThan(copy.minY, above, "\(message)：说明在最后一组下面", file: file, line: line)
        XCTAssertGreaterThanOrEqual(try rect("settings.guest.link", file: file, line: line).minY, copy.maxY,
                                    "\(message)：去登录在说明下面", file: file, line: line)
    }

    /// 读屏：组标题是标题、每项恰好停一次、顺序同画面、账户敏感项一个也没有。
    private func assertSpoken(_ message: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let items = try await stops(until: "settings.login", file: file, line: line)
        let heard = items.map(\.label)
        XCTAssertEqual(items.filter { $0.header && $0.label != "设置" }.map(\.label), groups.map(\.title),
                       "\(message)：组标题读作标题，各一次", file: file, line: line)
        XCTAssertEqual(items.map(\.id).filter { $0.hasPrefix("settings.row.") }, guestRows,
                       "\(message)：六行各停一次", file: file, line: line)
        var cursor = -1
        for text in ["隐私", "隐私中心", "用户协议与隐私政策", "通用", "打开 App 自动识别剪贴板", "清除缓存", "帮助中心", "关于凑狸",
                     "登录后可以管理账号、授权和通知", "去登录"] {
            // 清除缓存那一行把大小一起读出来，其余整句相等
            let hits = heard.indices.filter { heard[$0] == text || (text == "清除缓存" && heard[$0].hasPrefix(text)) }
            XCTAssertEqual(hits.count, 1, "\(message)：「\(text)」恰好一次，读屏顺序 \(heard)", file: file, line: line)
            guard let index = hits.first else { continue }
            XCTAssertGreaterThan(index, cursor, "\(message)：「\(text)」顺序不对，读屏顺序 \(heard)", file: file, line: line)
            cursor = index
        }
        let account = ["账号与安全", "昵称", "手机号", "授权管理", "注销账号", "通知设置", "重新显示下单须知", "退出登录"]
        for word in account {
            XCTAssertFalse(heard.contains { $0.hasPrefix(word) }, "\(message)：游客不该听到「\(word)」", file: file, line: line)
            XCTAssertFalse(allTexts.contains(word), "\(message)：游客不该看到「\(word)」", file: file, line: line)
        }
    }

    // MARK: - 游客

    /// 默认字号 390：分组、顺序、读屏；间距与会员页同一套（标题 12、名到卡 8、组间 20、导航栏下 8）。
    func testGuestShowsPrivacyAndGeneral() async throws {
        try await open(Setup(level: .guest), waitFor: "settings.guest.link")
        try assertTwoGroups("390")
        try await assertSpoken("390")
        let privacy = try rect("settings.group.privacy")
        let general = try rect("settings.group.general")
        let first = try rect("settings.group.privacy.title")
        let second = try rect("settings.group.general.title")
        try assertNear(first.minY - navBottom(), 8, 2, "内容上边距")
        assertNear(privacy.minY - first.maxY, 8, 2, "「隐私」名到卡")
        assertNear(second.minY - privacy.maxY, 20, 2, "组间")
        assertNear(general.minY - second.maxY, 8, 2, "「通用」名到卡")
        for group in groups {
            try assertBase(group.probe + ".title", 12, "「\(group.title)」")
            try assertNear(rect(group.probe).minX, 16, 1, "「\(group.title)」卡左边距")
            try assertNear(rect(group.probe).width, 358, 1, "「\(group.title)」卡通栏")
        }
    }

    /// 大字（AX3 ≈ 200%）× 390 / 320：分组与顺序不变；标题、行名、说明不截断，确实放大。
    func testGuestLargeTextNarrow() async throws {
        for width in [390, 320] as [CGFloat] {
            let canvas = SettingsVisualHost.Canvas(width: width, height: 3000, size: .accessibility3)
            try await open(Setup(level: .guest, canvas: canvas), waitFor: "settings.guest.link")
            let screen = CGRect(x: 0, y: 0, width: width, height: 3000)
            try assertTwoGroups("AX3 \(width)")
            try await assertSpoken("AX3 \(width)")
            for group in groups {
                let title = try record(group.probe + ".title")
                try assertWhole(title.id, inside: screen, "AX3 \(width)「\(group.title)」")
                XCTAssertGreaterThan(title.fontSize, title.baseFontSize * 1.3, "AX3 \(width)「\(group.title)」真放大")
                for name in group.rows {
                    try assertWhole("settings.row.\(name).title", inside: rect(group.probe), "AX3 \(width) \(name)")
                }
            }
            try assertWhole("settings.row.clipboard_auto.subtitle", inside: rect("settings.group.general"),
                            "AX3 \(width) 剪贴板说明")
            try assertDisjoint(rect("settings.row.clipboard_auto.subtitle"), rect("settings.row.clipboard_auto.switch"),
                               "AX3 \(width) 剪贴板说明 / 开关")
        }
    }

    /// 重排后每一行仍是执行器原来的那个行：在页面上双击（读屏激活），去向与原来相同；全程不读账户。
    func testGuestRowsKeepTheirActions() async throws {
        let routes = [("settings.row.privacy_center", "PrivacyCenter"), ("settings.row.help", "Help"),
                      ("settings.row.about", "About"), ("settings.login", "Login")]
        for (id, route) in routes {
            let host = try await activate(id)
            await waitUntil("\(id) 没有打开 \(route)") { host.fixture.router.path.last?.route == route }
            XCTAssertEqual(meReads, 0, "\(id)：游客不读 /v1/me")
        }
        try await activate("settings.row.agreement")
        await waitUntil("协议半屏没有打开") { (try? self.settings.state.sheet) != nil }
        let host = try await activate("settings.row.clear_cache")
        await waitUntil("清除缓存没有出确认框") {
            (try? self.settings.state.dialog?.kind) == SettingsState.clearDialog
        }
        XCTAssertEqual(host.fixture.system.cleared, 0, "确认前不清除")
        XCTAssertEqual(meReads, 0, "游客不读 /v1/me")
    }

    /// 新开一页游客设置，在读屏元素上双击。
    @discardableResult
    private func activate(_ id: String, file: StaticString = #filePath,
                          line: UInt = #line) async throws -> SettingsVisualHost {
        let (host, _) = try await open(Setup(level: .guest), waitFor: "settings.guest.link", file: file, line: line)
        let target = try await stops(until: id, file: file, line: line).first { $0.id == id }
        let object = try XCTUnwrap(target?.object, "没有 \(id)", file: file, line: line)
        XCTAssertTrue(object.accessibilityActivate(), "\(id) 激活没有响应", file: file, line: line)
        return host
    }

    /// 数据层照旧（G-S03）：执行器仍给一个未命名组、六行原顺序；页面分组不能靠改它。
    func testGuestModelStaysUngrouped() async throws {
        try await open(Setup(level: .guest))
        let model = try settings.model()
        XCTAssertEqual(model.groups.map(\.name), [""], "一个未命名组")
        XCTAssertEqual(model.groups.flatMap(\.rows).map(\.id), [
            SettingsItems.idPrivacy, SettingsItems.idAgreement, SettingsItems.idAbout, SettingsItems.idClipboard,
            SettingsItems.idClearCache, SettingsItems.idHelp,
        ], "G-S03 顺序")
        XCTAssertEqual(model.footer, SettingsItems.footerLogin)
    }

    // MARK: - 另外两种身份原样

    func testBasicStaysOneUntitledGroup() async throws {
        try await open(Setup(level: .basic), waitFor: "settings.basic.notice")
        XCTAssertEqual(try shownCards(), ["settings.group.main"], "基本模式一张卡")
        XCTAssertEqual(try shownTitles(), [], "基本模式没有组标题")
        XCTAssertEqual(try shownRows(), ["privacy_center", "agreement", "about", "help"].map { "settings.row." + $0 })
        XCTAssertFalse(has("settings.guest.link"), "基本模式没有去登录")
    }

    func testMemberStaysThreeGroups() async throws {
        try await open(Setup(), waitFor: "settings.logout.button")
        XCTAssertEqual(try shownCards(), ["account", "general", "privacy"].map { "settings.group." + $0 })
        XCTAssertEqual(try shownRows(), [
            "nickname", "phone", "auth", "privacy_center", "agreement", "notify", "reset_tip", "clipboard_auto",
            "clear_cache", "help", "about",
        ].map { "settings.row." + $0 }, "会员行顺序")
        XCTAssertFalse(has("settings.guest.link"), "会员没有去登录")
    }
}
