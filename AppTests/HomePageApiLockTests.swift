@testable import Couli
import CryptoKit
import Foundation
import Generated
import XCTest

/// #24 test-change：iOS 1.0.0 升锁 170d8faec（CT-02ze 等），DSX-140 增锁 10 份共享向量并升级设计令牌至 07d8543。
/// 保留全部 35 个文件的独立逐字节校验。同步工具还从对应的 git 提交重建一次，避免只校验本地文件。
/// 本组另核对草稿占位符与契约同名键、倒计时插值和提现到账说明。
final class HomePageApiLockTests: XCTestCase {
    static let lockedCommit = "170d8faec424d338cf1a80ce7b037ff9048eb417"
    /// DS-02-iOS-1 按 #24 换值：令牌锁升到 couli f088f04（v0.5.1，D10-665 ①）；安卓、鸿蒙 TOKENS-PIPE 升到同一提交；
    /// FU-IOS-TOKENS-V053（#24，D10-3258）再升到 couli c404003（v0.5.3）。
    static let designLockCommit = "07d85430b3e07ea1419ec2e6f3e26eae97b6507a"

    /// 从锁定提交按 YAML 1.2 的 off 语义转写。重新计算后另外核过 LoginPersonalization.required 与 iOS 权限。
    static let sameNameHashes: [String: String] = [
        "contracts/agent-stream.schema.json":
            "c7c6960cd0d606ef3b07757f44aad653681788d5ed1338d9ec4ea4d728c7a38d",
        "contracts/apps.json":
            "921470f2784b2eb41496e3ee890a51a454ddc27ae7e869587062a9e063a0e167",
        "contracts/bridge.schema.json":
            "ed2d736b1e8c967ed0427b03b262ab411d8faf8607f94e65ad8af52375bd06d5",
        "contracts/enums/admin.json":
            "e847a624da0d707344dad6be30dbcfaafe238cf3f68586c5d650a728aa700675",
        "contracts/enums/fund.json":
            "fbdfbe6f4698b6e55d4ce613774a6d7dd1477b042fe33b30988f05b0549439ac",
        "contracts/enums/identity.json":
            "299bfc28454fb752059aede6c648decfdb8dc83b36b7cc85625f04ef7bb363ce",
        "contracts/enums/ops.json":
            "de06744044d913f62403fbaf4cbfa9ebc26630740fe46c645bfa03a0c8ea02ac",
        "contracts/enums/order.json":
            "10cb34f7028892b0c4a2a30a7523e1d203017a3bdb1c6abe0ded1d6cda78a9e0",
        "contracts/enums/pay.json":
            "d77e1a6f1ccfb414500cf2c420e9dfa6babcab14441a533ebf6ec06449e297f1",
        "contracts/enums/platform.json":
            "cc4043466111363f8273dc48164f90d489b7e0e14fec5769d8a1e43af2b36a98",
        "contracts/enums/trade.json":
            "c1a93c5990aaacc7864d63917fb24cd16c34335ee899d76aae4223e9b1590aa4",
        "contracts/error-codes.json":
            "6a7a05065362073151b3668b1ec277042e9385ec1ef0872c0772e5ad079ca69b",
        "contracts/openapi.json":
            "abd79b190519a27b74cef9d1d959c648fbeabe5d65652e7e8cd45a1e6014c078",
        "contracts/routes.json":
            "4e578baef05df6ae9da7eb4576a2c00ef5b9b7e34f802f33ec6eabfbd5c7e2d8",
        "contracts/texts.default.json":
            "276513680901108c114bf34b27d50a0c896621216741711cc447e9c6abe9dea7",
        "design/design-tokens.json":
            "2b01a9da691021ede617de57ab9ab0bd030fe7028ae3954a977ad9fd8d42b8ea",
        "specs/app-stores.json":
            "19ad122d9cf7b92044819edd30c615f4f111668a0388eea28814394e130822cf",
        "specs/client/clipboard-candidates-vectors.json":
            "a97c2f124ff6196676f92bbd66f096f6cbd5500950a0af197a47464321966e74",
        "specs/client/clipboard-vectors.json":
            "01b01f0172c25954ea397402f5a9cdef742a5f024bae1e150a01b07ed4d113d7",
        "specs/client/format-vectors.json":
            "69e1fbd9bf6044ae4ec844686d0afcbb2c6526d682de2143404c8d8205021a98",
        "specs/client/home-sdui-vectors.json":
            "ad1668e89b8f1e4d32773ae7adabfec5ee206dfeb5b1880e720e22352c69bf5d",
        "specs/client/login-vectors.json":
            "1c400c92741824cbb6890e161b95cebb90ff0e8c7e9c1b66af9e8b2da1eeb2e1",
        "specs/client/me-vectors.json":
            "d63b7360d7fc1ff421929ec622ea82063ad095a60ac3a8b6bfa756e15d2cba3b",
        "specs/client/oauth-login-vectors.json":
            "9c7611b341a843fe1a97cd45913ca3796d4a50f9ca3832cc643b0caca78aa85f",
        "specs/client/order-vectors.json":
            "8bf935d528a1d1cf447a9ac9371a18a5b01285da6d8052549f3c8746798bc74d",
        "specs/client/privacy-visual-vectors.json":
            "ba1cc1bee7b92d2dabddc742f72532fdb909e6ea380d361d0e99547a5016be5b",
        "specs/client/risk-appeal-visual-vectors.json":
            "28cf2d63714c368304bd06fe6d7cb7634eb3fc9a50a05675b594205d9df07ac5",
        "specs/client-public-ids.json":
            "1ef9e57a1a77dc849899ec72f53d7911ff57b6583cb3eaf78527a3bc6fb9f7b3",
        "specs/client-security-baseline.json":
            "0a5399fd8be85c108daacc56e0897e8c3c3ce5af338ec435f2211f1112da2719",
        "specs/device-hash.vectors.json":
            "9c679ba2d4a7a0c5723602dd8879f251ae5250663702b3ef6e3ad0ba359065aa",
        "specs/events.json":
            "015106231d21ba8e569fc0300c209b847000df98f011653131e32baa2ebd3831",
        // #24 test-change：从同一提交原样转写联盟域名表与三端共用导航用例，旧摘要全部保留。
        "specs/external-navigation.vectors.json":
            "af4261950bc0f7d6bbdfc23f26d17746742b0b09f3f7362c6f779a379ae38f1a",
        "specs/link-patterns.json":
            "cae5a55e1dc17d1570142a9c6b66017d07580727f91b8049e5c5f621c1caa502",
        "specs/request-sign.vectors.json":
            "42512225bf4ada0642b761176d5cf5010c44c0d168f99b087166459518c1cbf9",
        "specs/system-permissions.json":
            "4abcef2e8c00bc12922650daecc0f1d72cba87480b45e102a80be3dad92f191e",
    ]

    private func lock() throws -> [String: Any] {
        let data = try Data(contentsOf: SourceScan.root().appendingPathComponent("contract.lock"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testLockPinsTheSharedCommitAndKeepsDesignTokens() throws {
        let lock = try lock()
        XCTAssertEqual((lock["rebate_platform"] as? [String: Any])?["commit"] as? String, Self.lockedCommit)
        XCTAssertEqual((lock["design_tokens"] as? [String: Any])?["commit"] as? String, Self.designLockCommit,
                       "design_tokens 锁在 07d8543（DSX-140）")
    }

    /// 35 个快照先比对锁定摘要，再从文件重算摘要。
    func testSnapshotFilesMatchThePinnedContractByteForByte() throws {
        let files = try XCTUnwrap(try lock()["files"] as? [String: String])
        XCTAssertEqual(files, Self.sameNameHashes, "contract.lock files 与已审核的摘要不一致")
        let root = try SourceScan.root().appendingPathComponent("contracts/snapshot")
        for (path, expected) in Self.sameNameHashes {
            let data = try Data(contentsOf: root.appendingPathComponent(path))
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(actual, expected, path)
        }
    }

    /// 三端同组向量：network-vectors 整文件与鸿蒙 / 安卓逐字节相同（第 125 行 30901 / pay_disabled，编排 11-04 05:35 认可）；
    /// home-sdui-vectors 三端本来逐字节相同、本单不改；wallet-vectors 第 243、261 行取新子键（11:24 认可）。
    /// FU-IOS-HOME-ENTRY-OBJECT-FIELDS（#24，D10-3094）：home-sdui-vectors 第 1061 行徽标换对象形态，
    /// 整份与安卓 1f87039 逐字节相同，sha256 70cab00a… → 53f478fb…。
    func testSharedVectorsMatchTheOtherPlatforms() throws {
        let root = try SourceScan.root().appendingPathComponent("specs")
        let digest: (String) throws -> String = { name in
            SHA256.hash(data: try Data(contentsOf: root.appendingPathComponent(name)))
                .map { String(format: "%02x", $0) }.joined()
        }
        XCTAssertEqual(try digest("network-vectors.json"),
                       "ac5220c17cc31ee0660eeed80e90cedec87d091261cd35116bb958ff1bf4f160")
        // DSX-140：原 53f478fb 与共享版 JSON 内容完全一致，改以三端共同分发的字节为准。
        let home = try SourceScan.root()
            .appendingPathComponent("contracts/snapshot/specs/client/home-sdui-vectors.json")
        let homeHash = SHA256.hash(data: try Data(contentsOf: home)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(homeHash, Self.sameNameHashes["specs/client/home-sdui-vectors.json"])
        let wallet = try String(contentsOf: root.appendingPathComponent("wallet-vectors.json"), encoding: .utf8)
            .components(separatedBy: "\n")
        XCTAssertTrue(wallet[242].hasPrefix(#"    {"name":"G03_G07_payee_daily_count","blockCode":30303,"#))
        XCTAssertTrue(wallet[242].hasSuffix(
            #""expect":{"actionRaw":"notice","textKey":"error.30303.payee_daily_count","fallbackUsed":false}},"#
        ))
        XCTAssertTrue(wallet[260].hasPrefix(#"    {"name":"G07_payee_daily_count","#))
        XCTAssertTrue(wallet[260].hasSuffix(
            #""expect":{"textKey":"error.30303.payee_daily_count","useFallback":false}},"#
        ))
    }

    /// 生成表随新锁：getPage、listPageSectionItems 都在；InviteLink / InviteBackfill 已登记（P1 由 HomePageApiP1RouteTests 管）。
    func testGeneratedTablesFollowTheNewLock() {
        XCTAssertNotNil(ApiOperations.byId("getPage"))
        XCTAssertNotNil(ApiOperations.byId("listPageSectionItems"))
        XCTAssertNotNil(Routes.spec("InviteLink"))
        XCTAssertNotNil(Routes.spec("InviteBackfill"))
    }

    /// 草稿表里与契约同名的键：占位符名（{name}）集合必须与契约文案相同——契约优先取字时，代入的名字就是契约的名字。
    /// 新锁里 login.code.countdown 是 {n}（草稿是 {sec}）；deletion.cooling.deadline 是 {cancel_deadline}（iOS 无草稿）。
    func testDraftPlaceholdersMatchTheContract() throws {
        let drafts = [
            "App/Sources/Update/UpdateDraftTexts.swift", "App/Sources/Shell/ShellDraftTexts.swift",
            "App/Sources/Trade/TradeDraftTexts.swift", "App/Sources/Search/SearchDraftTexts.swift",
            "App/Sources/Login/LoginDraftTexts.swift", "App/Sources/Clipboard/ClipboardDraftTexts.swift",
            "Packages/Core/Sources/HomeCore/HomeTextDrafts.swift",
            "Packages/Core/Sources/WalletCore/WalletDraftTable.swift",
            "Packages/Core/Sources/WalletCore/WalletDraftTable+Records.swift",
            "Packages/Core/Sources/MeCore/MeDraftTexts.swift",
            "Packages/Core/Sources/MeCore/MeDraftTable.swift",
        ]
        let pair = try NSRegularExpression(pattern: #""([a-z0-9_.]+)"\s*:\s*"((?:[^"\\]|\\.)*)""#)
        var compared = 0
        var mismatches: [String] = []
        for path in drafts {
            guard let text = try? SourceScan.read(path) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            for match in pair.matches(in: text, range: range) {
                guard let keyRange = Range(match.range(at: 1), in: text),
                      let valueRange = Range(match.range(at: 2), in: text) else { continue }
                let key = String(text[keyRange])
                guard let contract = DefaultTexts.text(key) else { continue }
                compared += 1
                if Self.placeholders(String(text[valueRange])) != Self.placeholders(contract) {
                    mismatches.append("\(path)：\(key)")
                }
            }
        }
        XCTAssertGreaterThan(compared, 50, "比对到的同名键太少，扫描有误")
        XCTAssertEqual(mismatches, [], "草稿占位符与契约不一致")
    }

    static func placeholders(_ text: String) -> Set<String> {
        let regex = try? NSRegularExpression(pattern: #"\{([a-z0-9_]+)\}"#)
        let range = NSRange(text.startIndex..., in: text)
        return Set((regex?.matches(in: text, range: range) ?? []).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        })
    }

    /// login.code.countdown：契约是 {n}；登录、绑手机、step-up 三处调用都代入 n（不改会显示字面量 {n}，鸿蒙 14:48 升锁回归）。
    func testCodeCountdownSubstitutesN() throws {
        XCTAssertEqual(DefaultTexts.text("login.code.countdown"), "{n} 秒后可重新获取", "前提：新锁的契约文案")
        XCTAssertEqual(LoginDraftTexts.format("login.code.countdown", ["n": "59"]), "59 秒后可重新获取")
        // #24 test-change：APP-17 两个入口共用 LoginWaitCopy，逐一检查接线，再检查实际插值点。
        let login = "Packages/Features/Sources/Login/"
        let callers = [
            ("LoginView+Code.swift", "LoginWaitCopy.format(seconds: remaining, first: model.step == .phone"),
            // #24 test-change：新版绑定页直接使用共享控制器的 resendRemaining，保留对实际入参、模板和插值键的检查。
            ("BindPhoneView+Fields.swift", "LoginWaitCopy.format(seconds: controller.resendRemaining, first: false"),
        ]
        for (path, invocation) in callers {
            let text = try SourceScan.read(login + path)
            XCTAssertFalse(text.contains("\"sec\""))
            XCTAssertTrue(text.contains(invocation), path)
        }
        let formatter = try SourceScan.read(login + "LoginPieces.swift")
        XCTAssertTrue(formatter.contains("LoginKeys.codeCountdown"))
        XCTAssertTrue(formatter.contains(#"texts.format(key, ["n": String(max(0, seconds))])"#))
        XCTAssertFalse(formatter.contains("\"sec\""))
        let stepUp = try SourceScan.read("Packages/Features/Sources/Wallet/StepUpSheet.swift")
        XCTAssertTrue(stepUp.contains("\"n\""))
        XCTAssertFalse(stepUp.contains("\"sec\""))
    }

    /// 包内 withdraw.sla_text 随新锁为 BR-TEXT-07 原文（服务端不下发时资金页显示的时效句）。
    func testBundledSlaTextIsTheRuleText() throws {
        let config = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(DefaultConfig.json.utf8)) as? [String: Any])
        let texts = try XCTUnwrap(config["texts"] as? [String: Any])
        XCTAssertEqual(texts["withdraw.sla_text"] as? String, "人工审核，工作日 24 小时内处理，节假日顺延")
    }

    /// D10-643：首页下拉刷新失败的轻提示用 DS 的 couliToast（HomeController 的 toast 模型不变，只换呈现层），不再自绘 overlay。
    func testHomeRefreshToastUsesCouliToast() throws {
        let text = try SourceScan.read("Packages/Features/Sources/Home/HomeSduiScreen.swift")
        XCTAssertNotNil(text.range(of: ".couliToast("), "首页没有用 couliToast")
        XCTAssertNil(text.range(of: "Text(verbatim: toast.message)"), "首页仍自绘轻提示")
        XCTAssertNil(text.range(of: "Task.sleep(for: .seconds(3))"), "首页仍自己计时消失")
    }
}
