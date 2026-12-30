@testable import Couli
import CryptoKit
import Foundation
import MeCore
import XCTest

/// APP-12v 逻辑零改动证明与金额守卫（brief §3、§5；类名含 Funds，D10-512 不吃 verify 重试）：底版 8f6a740 绿，实现后必须仍绿；变了走「需要编排裁定」，不许改基线。
/// iOS 的执行器、纯规则全在 MeCore，视图在 Features/Me，本组钉死前者、对后者做字面检查。
final class MeVisualFundsGuardTests: XCTestCase {
    private let feature = "Packages/Features/Sources/Me/"

    private func read(_ path: String) throws -> Data {
        try Data(contentsOf: WalletVisualData.repo().appendingPathComponent(path))
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// test-change（D10-561 ①，#24）：去掉整行匹配 `pattern` 的行（只放行形状确定的单行，同行捎带别的改动不算匹配）。
    private func droppingLines(of data: Data, matching pattern: String) throws -> Data {
        let text = try XCTUnwrap(String(bytes: data, encoding: .utf8))
        let kept = text.components(separatedBy: "\n")
            .filter { $0.range(of: pattern, options: .regularExpression) == nil }
        return Data(kept.joined(separator: "\n").utf8)
    }

    /// 「我的」功能目录全部源码（实现者可以拆文件，守卫跟着走）。
    private func featureSources() throws -> [(name: String, text: String)] {
        let url = WalletVisualData.repo().appendingPathComponent(feature)
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path).filter { $0.hasSuffix(".swift") }
            .sorted()
        XCTAssertFalse(names.isEmpty, "功能目录读不到（守卫失效）")
        return try names.map { name in
            try (name, String(contentsOf: url.appendingPathComponent(name), encoding: .utf8))
        }
    }

    /// 只看「我的」Tab 视图的文件（设置一族里有与余额无关的写法，不连带）：实现者新拆的 MeTab* / MeHero* / MeBalance* / MeIdentity* / MeGuide* / MeGrid* 都算。
    private func tabSources() throws -> String {
        let prefixes = ["MeTab", "MeHero", "MeBalance", "MeIdentity", "MeGuide", "MeGrid", "MeToast"]
        return try featureSources().filter { file in prefixes.contains { file.name.hasPrefix($0) } }.map(\.text)
            .joined(separator: "\n")
    }

    /// 纯规则、解析、本机偏好、客服出口、App 环境与清理名单逐字节不变（brief §5）。
    /// test-change（v2）：MeTabController.swift、App/Sources/Me/AppMe.swift、AppMe+Pages.swift 解钉——编排裁定 iOS 受限会话自动读 getMe
    /// 是真缺陷，
    /// 在本任务单独修（F-X-14、followups.md:151、03 受限会话不拉取），改动点就在这三个文件。解钉后由 `testExecutorLinesKept` 钉住其余逻辑。
    /// test-change（D10-561 ①，#24）：MeDraftTexts.swift 只放行 G-S05 的 `SettingsItems.idDelete` 标题映射这一行，原哈希不变。
    /// test-change（第 4 批界面，负责人 2026-12-18 同意更新基线）：MeView、MeJSON、MeDraftTexts、AppMe+Env 四个文件换成第 4 批合入后的哈希。
    /// 改动是宫格去掉「找回订单」、加提现记录 / 我的收藏 / 分享赚 / 补填邀请码，和 BR-INV-19 的推广入口隐藏；不涉及金额字段。其余九个文件哈希不变。
    func testLogicFilesByteIdentical() throws {
        let pinned: [String: String] = [
            "Packages/Core/Sources/MeCore/MeView.swift":
                "6be108e275b39b7bc61e875e7adc4f3ad496a31f5eb6becb18fa8f6f84bb9ef9",
            "Packages/Core/Sources/MeCore/MeRepository.swift":
                "55711ac215088cd3dbe71c11c0e3add2d2c9d988284397d70b1ab206b1b75c5b",
            "Packages/Core/Sources/MeCore/MePresentation.swift":
                "3e51563efb9e7aee25f7ed5c0d4fc3883110b080c96d8f3172cc0fc223ae0609",
            "Packages/Core/Sources/MeCore/MeLocalStore.swift":
                "4862eaf040c073a016ffaf3a822823e74f544471f2cdda8963d2b67756a5bff0",
            "Packages/Core/Sources/MeCore/PushReportPolicy.swift":
                "8823ef5d27bb49952aee206bc09ac064c1c0114edf86554d5d8031db66c4200a",
            "Packages/Core/Sources/MeCore/CustomerServiceEntry.swift":
                "745edc5c50e6eb76e183e1f77d1d3211ddd8c7c0d0f9d72ad1ec381b9970fe29",
            "Packages/Core/Sources/MeCore/MeJSON.swift":
                "344cfb3cd896c92d6d1893fa59246df2d44f8c14e3783362fed0e035eb8df9c9",
            "Packages/Core/Sources/MeCore/MeDraftTexts.swift":
                "1dc86bf83229d4c5e5395dafb196a02c246b46e6846a763e82fc5979a78ce43d",
            "App/Sources/Me/AppMe+Env.swift": "07d55dd78a53883ed8cb4350f3af2c061a758b682af56c7a32478e1fc16eeca2",
            "App/Sources/Me/AppMe+Flows.swift": "5fb08371a46e880a1e7eb20b0471bbb76f85eb192e3a9ba0074c3ede352f0af6",
            "App/Sources/Me/AppMeTexts.swift": "8d696683f1cf48dbe271770c368659581d54db44aac39f8c12cb10150792db01",
            "App/Sources/Me/MeRouteViews.swift": "ebeb11196b3b3cfe5626bbfa486a6cb8c9196aa63c3a1219df50edff2baaf141",
            "App/Sources/Me/MeSystem.swift": "dd28b244d77a73ff16327b12b9850a829ca14be9e6f1cb250fee6a013b5a7a82",
        ]
        let allowedLine = [
            "Packages/Core/Sources/MeCore/MeDraftTexts.swift":
                #"^\s*SettingsItems\.idDelete: "settings\.delete_account",$"#,
        ]
        for (path, expected) in pinned.sorted(by: { $0.key < $1.key }) {
            let data = try read(path)
            let body = try allowedLine[path].map { try droppingLines(of: data, matching: $0) } ?? data
            XCTAssertEqual(digest(body), expected, "\(path) 被改（brief §5）")
        }
    }

    /// 解钉的三个文件：F-X-14 只加自动路径的受限判定（`autoRefresh`），这些行（快照版本与身份核对、离开撤销、引导条、进入判定）一字不改。
    /// test-change（R4）：【提现】改去 Withdraw，去掉「打开 Wallet」一行；它前面的版本、身份核对仍逐字钉住，新分支由
    /// `testWithdrawBranchesOnReturnedRiskOnly` 守。
    func testExecutorLinesKept() throws {
        let kept: [String: [String]] = [
            "Packages/Core/Sources/MeCore/MeTabController.swift": [
                // refresh 本身不加 guard：受限判定只在自动路径的 autoRefresh
                "guard alive, identity.member else { return false }\n"
                    + "        return deps.repo.refresh(identity, page: self, pull: pull)",
                // test-change（第 4 批界面，负责人 2026-12-18 同意更新基线）：复制邀请码的判定多了 BR-INV-19 的 hidesPromotion，
                // 版本、身份、码三项核对仍在同一条 guard 里，一项不少。
                "guard alive, !deps.env.hidesPromotion, snapshot.version == version, snapshot.identity == identity,\n"
                    + "              snapshot.me?.inviteCode == code else {",
                "guard alive, snapshot.version == version, snapshot.identity == identity, "
                    + "snapshot.me != nil else { return }",
                "deps.env.openNotificationSettings()",
                "deps.local?.markGuideClosed(deps.env.nowMillis())",
                "deps.repo.release(self)",
                "guard grid.contains(cell) else { return }",
            ],
            "App/Sources/Me/AppMe+Pages.swift": [
                "guard tabVisible, !tabEntered else { return }",
                "if tabHost.controller.hasLeft || tabHost.controller.identity != identity {",
                "tabHost.controller.checkGuideBar()",
                "tabHost.controller.leave()",
                "router.tabRoot.route == Self.me && router.path.isEmpty && sceneActive",
            ],
            "App/Sources/Me/AppMe.swift": ["rebuildPages(next)", "deps.repo.reset(next)", "pushTracker.sync()"],
        ]
        for (path, lines) in kept.sorted(by: { $0.key < $1.key }) {
            let text = try XCTUnwrap(String(bytes: read(path), encoding: .utf8))
            for line in lines {
                XCTAssertTrue(text.contains(line), "\(path) 改了 F-X-14 以外的逻辑：\(line)")
            }
        }
    }

    /// R4【提现】：先核对快照，再看服务端明确返回的 frozen，最后才打开；不去 Wallet，不拿金额或别的风险状态在本端推断能不能提。
    func testWithdrawBranchesOnReturnedRiskOnly() throws {
        let path = "Packages/Core/Sources/MeCore/MeTabController.swift"
        let text = try XCTUnwrap(String(bytes: read(path), encoding: .utf8))
        let start = try XCTUnwrap(text.range(of: "public func withdraw(version: Int) {"), "没有 withdraw(version:)")
        let end = try XCTUnwrap(text.range(of: "\n    }\n", range: start.upperBound..<text.endIndex))
        let body = text[start.upperBound..<end.lowerBound]
        let check = try XCTUnwrap(body.range(of: "snapshot.version == version"), "缺快照核对")
        let frozen = try XCTUnwrap(body.range(of: "riskState == \"frozen\""), "缺明确的 frozen 判断")
        let open = try XCTUnwrap(body.range(of: "deps.env.open("), "缺打开路由")
        XCTAssertLessThan(check.lowerBound, frozen.lowerBound, "先核对快照再判冻结")
        XCTAssertLessThan(frozen.lowerBound, open.lowerBound, "先判冻结再打开")
        for word in ["MeView.wallet", "availableFen", "withdrawableFen", "estimatedTotalFen", "appealing", "banned",
                     "frozenUntil"] {
            XCTAssertFalse(body.contains(word), "【提现】出现 \(word)")
        }
    }

    /// `specs/me-vectors.json` 已有 25 组逐字节不变（visualMe 之前的全部字节，尾部逗号是追加时带来的）。
    func testExistingVectorsByteIdentical() throws {
        let data = try read("specs/me-vectors.json")
        let marker = Data("  \"visualMe\": {".utf8)
        let cut = try XCTUnwrap(data.range(of: marker), "缺 visualMe").lowerBound
        XCTAssertEqual(digest(data[data.startIndex..<cut]),
                       "96d9a9d6333e48c350df050f745c49126008655fb04594c317152d03c01ec464", "已有向量被改（G-M18）")
    }

    /// 草稿表只新增（me.amount_shown，G-M16）：去掉这一行后与底版逐字节一致。
    /// test-change（D10-561 ①，#24）：另放行 notify.not_asked（G-S14）、settings.delete_account（G-S05）两个新键各一行，已有草稿仍比原哈希。
    /// test-change（APP-12w-b，D10-403 ⑥ G-P07、G-P16；tests-b-ios-handback §4）：`cs.safety` 只许是定稿句或旧句这两个整行值，比对前还原成旧句；
    /// 放行新键 `privacy.system_permissions.purpose.push`。F-IOS-68 ④ 收紧：整行匹配（含 me.amount_shown，原来是 contains）、
    /// 值里不许反斜杠（防插值）、文件头不许 BOM（解码会吃掉 BOM）。原哈希不变。
    /// test-change（D10-1838）：另放行新键 `privacy_center.personalization_reverted`（个性化回滚提示）一行，原哈希不变。
    /// test-change（第 4 批界面，负责人 2026-12-18 同意更新基线）：基线哈希换成第 4 批合入后的草稿表——删 `me.grid.find_order`
    /// （负责人同日定不做找回订单），加 `me.grid.withdraw_records`、`me.grid.backfill`、`me.grid.share`、`me.grid.favorites` 四个宫格名。
    /// 放行行与 cs.safety 的规则不变，以后仍只许新增。
    func testDraftTableOnlyAdds() throws {
        let path = "Packages/Core/Sources/MeCore/MeDraftTable.swift"
        let data = try read(path)
        XCTAssertFalse(data.starts(with: [0xEF, 0xBB, 0xBF]), "文件头出现 BOM")
        let text = try XCTUnwrap(String(bytes: data, encoding: .utf8))
        let safety = #"        "cs.safety": "客服不会向你索要验证码或密码","#
        let original = #"        "cs.safety": "客服不会向你索要登录验证码和密码","#
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.filter { $0 == safety || $0 == original }.count, 1, "cs.safety 只改这一行的值")
        let restored = lines.map { $0 == safety ? original : $0 }.joined(separator: "\n")
        let added = #"^\s*"(me\.amount_shown|notify\.not_asked|settings\.delete_account"#
            + #"|privacy\.system_permissions\.purpose\.push|privacy_center\.personalization_reverted)": "[^"\\]*",$"#
        XCTAssertEqual(digest(try droppingLines(of: Data(restored.utf8), matching: added)),
                       "a71de6d86160f876e0bb9c81c16f8c89a02c6c4e164e3186c4b32c8c77ceff5e", "已有草稿被改")
    }

    /// F-IOS-68 ④（S2-1、S2-3）：放行的 `idDelete` 映射只许在 settingsKeys 的 resetTip 之后；文件头不许 BOM。
    func testDraftTextsAllowedLineStaysPut() throws {
        let path = "Packages/Core/Sources/MeCore/MeDraftTexts.swift"
        let data = try read(path)
        XCTAssertFalse(data.starts(with: [0xEF, 0xBB, 0xBF]), "文件头出现 BOM")
        let text = try XCTUnwrap(String(bytes: data, encoding: .utf8))
        XCTAssertTrue(text.contains("SettingsItems.idResetTip: \"settings.reset_tip\",\n"
                + "        SettingsItems.idDelete: \"settings.delete_account\",\n"), "放行行的位置")
        XCTAssertEqual(text.components(separatedBy: "SettingsItems.idDelete:").count, 2, "放行行只有一处")
    }

    /// 回调捕获渲染时值（共性第 63 条）：版本与码在渲染时取出，【提现】、复制带它们执行。
    func testActionsCaptureRenderedValues() throws {
        let source = try tabSources()
        for literal in ["let version = snapshot.version",
                        "let code = snapshot.identity == controller.identity ? snapshot.me?.inviteCode : nil",
                        "controller?.copyInviteCode(version: version, code: code)",
                        "controller?.withdraw(version: version)"] {
            XCTAssertTrue(source.contains(literal), "渲染时回调被改：\(literal)")
        }
    }

    /// 金额不用浮点（硬规则 3）：Tab 视图禁字面 `Float(`、`Double(`（`CGFloat(` 也命中，尺寸换算用令牌，同钱包口径）。
    func testNoFloatingPointInTabSources() throws {
        let source = try tabSources()
        XCTAssertFalse(source.isEmpty, "Tab 视图源码读不到（守卫失效）")
        for literal in ["Float(", "Double("] {
            XCTAssertFalse(source.contains(literal), "Tab 视图出现 \(literal)")
        }
    }

    /// 余额卡只取服务端两个显示字段：视图不碰 available、不做加减、不接钱包摘要与待抵扣推算（G-M02 / G-M03）。
    func testBalanceNeverDerived() throws {
        let source = try tabSources()
        for word in ["availableFen", "available_fen", "wallet/summary", "WalletSummary", "negativeFen",
                     "negative_fen"] {
            XCTAssertFalse(source.contains(word), "Tab 视图出现 \(word)")
        }
        let arithmetic = #"(withdrawable|estimated)\w*\s*[-+*/]\s*\S"#
            + #"|\S\s*[-+*/]\s*(view\.)?(withdrawable|estimated)\w*"#
        XCTAssertNil(source.range(of: arithmetic, options: .regularExpression), "金额字段上出现算术")
    }

    /// 宫格只经 Router：Tab 视图不直接开 Withdraw（G-M05），引导条不走权限申请（BR-ID-13）。
    func testTabSourcesKeepExits() throws {
        let source = try tabSources()
        for word in ["\"Withdraw\"", "requestAuthorization", "PermissionRequester"] {
            XCTAssertFalse(source.contains(word), "Tab 视图出现 \(word)")
        }
    }
}
