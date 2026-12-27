@testable import Couli
import CryptoKit
import Foundation
import XCTest

/// APP-12w-b 逻辑零改动守卫（brief §0.1、§5；隐私红线页）：底版 ffd404c 绿，实现后必须仍绿；变了走「需要编排裁定」，不许改基线。
/// 执行器、纯规则钉文件哈希；视图允许改版式，只钉回调结构体的文件段与接线字面（实现者可以拆文件，按整个功能目录找）。
final class PrivacyVisualGuardTests: XCTestCase {
    private let featurePath = "Packages/Features/Sources/Me/"

    private func read(_ path: String) throws -> Data {
        try Data(contentsOf: WalletVisualData.repo().appendingPathComponent(path))
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func featureFiles() throws -> [(name: String, text: String)] {
        let url = WalletVisualData.repo().appendingPathComponent(featurePath)
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path).filter { $0.hasSuffix(".swift") }
            .sorted()
        XCTAssertFalse(names.isEmpty, "功能目录读不到（守卫失效）")
        return try names.map { try ($0, String(contentsOf: url.appendingPathComponent($0), encoding: .utf8)) }
    }

    /// 本组三个页面（含实现者新拆的 Privacy* / About* / Cs* 文件）。
    private func pageSource(_ prefix: String...) throws -> String {
        try featureFiles().filter { file in prefix.contains { file.name.hasPrefix($0) } }.map(\.text)
            .joined(separator: "\n")
    }

    private func folded(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private func segment(_ text: String, from start: String) throws -> String {
        let begin = try XCTUnwrap(text.range(of: start), "找不到 \(start)").lowerBound
        let end = try XCTUnwrap(text.range(of: "\n}\n", range: begin..<text.endIndex), "\(start) 没有结束").upperBound
        return String(text[begin..<end])
    }

    /// 执行器、纯规则、撤回协调器、向量、契约逐字节不变。
    func testRedLineFilesByteIdentical() throws {
        // #24 test-change：注册后补报首启同意，撤回前作废补报，收集清单改用契约的 collect_list。
        // #24 test-change：网页客服入口增加并发与归属核对，退出后旧回调不再弹窗。链接、资金和隐私页面不变，见 WebSupportLifetimeTests。
        // #24 test-change：同意记录按送审稿次与正式文档隔离，送审稿不触发正式同意补报。见 PrivacyDocumentContextTests。
        // #24 test-change：失败回滚使用上次生效的偏好时刻，保留原有的界面和业务顺序。
        // #24 test-change：同一提交增加 specs/link-patterns 与 external-navigation.vectors 两个快照，另 23 个文件及权限表逐字节未变。
        // #24 test-change：BR-ID-11/12 增加双协议版本、10004 补同意、拒绝返回基本模式与会话暂停。PrivacyRenewalTests 与集成测试覆盖保留记录、撤回和匿名请求。
        // #24 test-change：APP-20 只替换更多服务组，保留未配置和基本模式的固定格子，账户、金额及协议路由不变。见 PlacementUITests。
        // #24 test-change：BR-ID-11 号码认证登记在微信之后，退出同意时取消。原有初始化顺序、同意决策和清理规则不变，见 CarrierLoginWiringTests。
        // #24 test-change：仅调试路由探针改为按启动参数启用。正式页与客服、撤回接线未动，见 PrivacyVisualUITests 和 UpdateSmokeTests。
        let pinned: [String: String] = [
            "Packages/Core/Sources/MeCore/PrivacyCenterController.swift":
                "7d0c084646a4d47ddd6579d78aef19f6882ae64505b30edda4a4b645172ab7d2",
            "Packages/Core/Sources/MeCore/PrivacyCenterView.swift":
                "3ca4c944c2124cc61183e81709ed26f067b98a4519a680c2696fbc2aa1554dd8",
            "Packages/Core/Sources/MeCore/AboutController.swift":
                "86bb750f85f78c31a5d253aa3dc1f147ab07a82be61cef7b217b530384221bfb",
            "Packages/Core/Sources/MeCore/AboutRules.swift":
                "4427e9f53af0794d43c26f1d49b9b8351bf4876a9e44d13a55c3cf9d63023a60",
            "Packages/Core/Sources/MeCore/CsRules.swift":
                "94bb0bf72a41dd03230ae4fc40b20b29a22c9209374f8527e1dbd091b83159e9",
            "Packages/Core/Sources/MeCore/CustomerServiceEntry.swift":
                "18e1c2643428e9a5439225d1479e54c644a3bdee5df3f5d13a07aa88d5f94b8a",
            "Packages/Core/Sources/Privacy/PrivacyStore.swift":
                "211aa9785ddb5e80a9db76a46cdb166d8538319b8a5858832dc2f309a472a372",
            "App/Sources/Privacy/FirstLaunchConsent.swift":
                "b6766cb43c8bbe9670833fb0dca0ea321a5e3d821086c92fb55e05e9d4abab97",
            "Packages/Core/Sources/Privacy/PrivacyGate.swift":
                "de0354c6dbc6010fd4cea71c1173275cb4682d0defebfe7e7fabe700e81be65d",
            "App/Sources/Privacy/PrivacyController.swift":
                "fc32afe131dc81d52a2002d143cd0957603e18d7e30ea0d9c86ef6b90f1210f0",
            // #24 test-change：客服按打开编号关闭；撤回失败的系统提示等页面更新后再显示。两份界面源码均检查，
            // 撤回、清理、账号和金额逻辑的校验不变。交互覆盖见 MeOverlayLifetimeTests。
            "App/Sources/Me/MeRouteViews.swift":
                "0416fcea2bbfce315e5a52b25b9c66a07fe58a323fca45c3bee6ba9d93e105d0",
            "App/Sources/Me/CleanupPresentation.swift":
                "b9815f8c0dc377cb3e952d8d713593af85c4d8fc3f214279aeb8ba082601e48e",
            "App/Sources/Me/AppMe+Flows.swift":
                "efd86a151200e1860f488bce4da5de1848d2008468943500ca975967c84526d5",
            // #24 test-change：170d8faec 增加 Android 和鸿蒙网络状态权限，iOS 对应权限表逐项未变。
            // #24 DSX-140 锁定共享样例和设计配色。me 仅格式与两组诊断排除词的排列变化，权限条目未改。
            "contract.lock":
                "b1116bebfefeeb566fc0df47703e9b13d85c5ee9067cade7f4da2ef08a8239f0",
            "contracts/snapshot/specs/system-permissions.json":
                "4abcef2e8c00bc12922650daecc0f1d72cba87480b45e102a80be3dad92f191e",
            "contracts/snapshot/specs/client/me-vectors.json":
                "d63b7360d7fc1ff421929ec622ea82063ad095a60ac3a8b6bfa756e15d2cba3b",
        ]
        for (path, expected) in pinned.sorted(by: { $0.key < $1.key }) {
            XCTAssertEqual(digest(try read(path)), expected, "\(path) 被改（brief §0.1）")
        }
    }

    /// 回调结构体：渲染时捕获执行器、版本、半屏编号（共性第 6、7、13、20 条），换控件也不改这两段。
    func testActionStructsKept() throws {
        let source = try featureFiles().map(\.text).joined(separator: "\n")
        let pinned = [
            "public struct PrivacyCenterActions {": "8c4b71b7b39070c157e843aef2d146223fbbb16d11c9a1fd01a0308142450d4f",
            "public struct CsActions {": "43e0f14d74b65b3beec53501617d108f8135523d71e18d6369feb4a343294434",
        ]
        for (start, expected) in pinned.sorted(by: { $0.key < $1.key }) {
            XCTAssertEqual(digest(Data(try segment(source, from: start).utf8)), expected, "\(start) 被改")
        }
    }

    /// 隐私中心接线：逐条是红线点（§0.1）；空白不敏感，改写法也要保留语义。
    func testPrivacyWiringKept() throws {
        let source = folded(try pageSource("Privacy"))
        for literal in [
            // #24 test-change：确认及提交期间仍锁返回，系统模态隔离背景。
            ".id(host.serial)",
            ".navigationBarBackButtonHidden(state.dialog != nil || withdraw.busy)",
            "controller.refresh()",
            ".modifier(CouliConfirmation(",
            "request: state.dialog",
            "cancel: texts.text(\"privacy.withdraw.confirm.cancel\")",
            "confirm: texts.text(\"privacy.withdraw.confirm.ok\")",
            "restore: $withdrawFocused, cancel: actions.cancelWithdraw, confirm: actions.confirmWithdraw",
            // 【撤回同意】 loading / 禁用条件、去向
            "isLoading: withdraw.busy",
            "isEnabled: !withdraw.busy",
            "action: actions.askWithdraw",
            ".accessibilityFocused($withdrawFocused)",
            // 显隐只认模型（§5「不得另读状态决定显隐」）
            "if model.enableFullButton {",
            "if model.personalizationSwitch {",
            "if model.permissionSection {",
            "if model.withdrawButton {",
            "if !model.permissionRows.isEmpty {",
            // 开启完整功能、个性化、清单、权限
            "action: actions.enableFull",
            "onChange: actions.personalization",
            "isOn: state.personalizationOn",
            "enabled: !withdraw.busy",
            "actions.document(row.type)",
            "actions.permission(row.type)",
            "DocumentRow(key: \"privacy_center.collect_list\", type: \"collect_list\", id: \"privacy.list.collect\")",
            "DocumentRow(key: \"privacy_center.share_list\", type: \"sdk_list\", id: \"privacy.list.share\")",
            "DocumentRow(key: \"privacy_center.privacy_policy\", type: \"privacy\", id: \"privacy.policy\")",
            "DocumentRow(key: \"privacy_center.agreement\", type: \"agreement\", id: \"privacy.agreement\")",
            // 轻提示
            ".meToast(state.toast, texts: texts) { controller.consumeToast($0) }",
        ] {
            XCTAssertTrue(source.contains(literal), "接线被改：\(literal)")
        }
    }

    /// 关于、客服接线。
    func testAboutAndCsWiringKept() throws {
        let about = folded(try pageSource("About"))
        for literal in ["if let filing = controller.filing {", "controller.copyDiagnostics()",
                        ".meToast(controller.toast, texts: texts) { controller.consumeToast($0) }"] {
            XCTAssertTrue(about.contains(literal), "关于接线被改：\(literal)")
        }
        let sheet = folded(try pageSource("Cs"))
        for literal in [
            "let actions = CsActions.make(entry, sheet)",
            "ForEach(sheet.decision.buttons, id: \\.self)",
            "case CsEntryDecision.openWechat:",
            "case CsEntryDecision.retry:",
            "case CsEntryDecision.copyLink:",
            "action: actions.openWechat",
            "action: actions.copyLink",
            "action: actions.goHelp",
            "Button(action: actions.close)",
            "if let toast = entry.toast {",
            ".task(id: toast.id)",
            "MeAnnounce.post(toast.message(texts), assertive: false)",
            ".accessibilityFocused($titleFocused)",
            "titleFocused = true",
        ] {
            XCTAssertTrue(sheet.contains(literal), "客服接线被改：\(literal)")
        }
        XCTAssertEqual(sheet.components(separatedBy: "action: actions.openWechat").count - 1, 2, "打开微信、重试两处")
    }

    /// #24 test-change：核对系统确认框和编号传递，界面自动化另验证点背景不撤回。
    func testDialogScrimStaysInert() throws {
        let path = "Packages/DesignSystem/Sources/DesignSystem/Components/CouliConfirmation.swift"
        let source = folded(try XCTUnwrap(String(bytes: read(path), encoding: .utf8)))
        for literal in [".allowsHitTesting(request == nil)", ".accessibilityHidden(request != nil)",
                        #".alert(Text(verbatim: text?.title ?? ""), isPresented: presentation, presenting: request)"#,
                        "Button(role: .cancel) { cancel(current) }", "destructive: Bool = true",
                        "Button(role: text.destructive ? .destructive : nil) { confirm(current) }",
                        "restore?.wrappedValue = true"] {
            XCTAssertTrue(source.contains(literal), "确认框隔离、按钮或焦点被改：\(literal)")
        }
        XCTAssertFalse(source.contains(".onTapGesture"))
        // #24 test-change：登录可选普通操作，隐私撤回仍使用破坏性按钮。角色实测见 PrivacyVisualLayoutTests。
        XCTAssertFalse(try pageSource("Privacy").contains("destructive: false"))
        let overlay = folded(try XCTUnwrap(String(bytes: read("App/Sources/Me/CleanupPresentation.swift"),
                                                  encoding: .utf8)))
        for literal in ["preferredStyle: .alert", "me?.dismissWithdrawFailed(request)",
                        "me?.retryWithdrawCleanup(request)", "me.deps.withdraw.failed == request"] {
            XCTAssertTrue(overlay.contains(literal), "清理提示必须传递显示时的失败编号")
        }
    }

    /// 本组页面不发请求、不申请权限、不直接开外链 / 剪贴板；隐私中心没有注销入口（§0.1 红线 ③）；说明句不是链接；不写色值。
    func testForbiddenWordsAbsent() throws {
        let pages = try pageSource("Privacy", "About", "Cs")
        for word in [
            "requestAuthorization", "PermissionRequester", "UIPasteboard", "UIApplication", "openURL", "api.send",
            "getMe", "DeleteAccount", "deleteAccount", "delete_account", "Color(red:", "UIColor(", "Color(hex",
        ] {
            XCTAssertFalse(pages.contains(word), "本组页面出现 \(word)")
        }
        let privacy = try pageSource("Privacy")
        for word in ["onTapGesture", "Link(", "AttributedString", "openURL", "TextLink"] {
            XCTAssertFalse(privacy.contains(word), "隐私中心说明句不得变成可点（§0.1）：\(word)")
        }
    }

    /// G-P08：基本模式卡不再渲染副句（草稿键保留）。
    func testBasicDescNotRendered() throws {
        XCTAssertFalse(try pageSource("Privacy").contains("privacy_center.basic_desc"), "G-P08")
        let table = try XCTUnwrap(String(
            bytes: read("Packages/Core/Sources/MeCore/MeDraftTable.swift"),
            encoding: .utf8
        ))
        XCTAssertTrue(table.contains("\"privacy_center.basic_desc\":"), "键保留不删")
    }

    /// K2：隐私中心的个性化行仍把说明交给 `MeSwitchRow`（`.accessibilityHint`），状态不被说明覆盖。XCUI 读不到 hint，这里看字面，真机批次再核。
    func testPersonalizationSpeaksDescription() throws {
        let source = folded(try pageSource("Privacy"))
        XCTAssertTrue(source.contains("subtitle: texts.text(\"privacy_center.personalization_desc\")"), "说明进读屏")
        let row = try segment(
            try featureFiles().map(\.text).joined(separator: "\n"),
            from: "struct MeSwitchRow: View {"
        )
        XCTAssertTrue(row.contains(".accessibilityHint(Text(verbatim: subtitle ?? \"\"))"), "K2")
        XCTAssertTrue(row.contains(".accessibilityLabel(Text(verbatim: title))"), "名称不被说明覆盖")
    }
}
