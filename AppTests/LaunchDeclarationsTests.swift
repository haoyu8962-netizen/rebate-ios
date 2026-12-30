@testable import Couli
import Foundation
import Generated
import XCTest

/// 上架要用的系统声明（规划 03 §3.5、§4.9，05 QA-07）：缺一项就传不上去或会被拒审。
/// Debug 包里能直接看的看 Bundle.main；只在 Release 分支里的看源文件，正式包由 tools/ci/verify.sh 核对。
@MainActor
final class LaunchDeclarationsTests: XCTestCase {
    /// 相册用途说明：代码引用了相册接口，没有这句上传时会被退回，运行时申请会直接崩溃。文字只来自权限清单登记的文案键。
    func testPhotoPurposeMatchesPermissionList() throws {
        let entry = try XCTUnwrap(
            SystemPermissions.entries.first { $0.platform == "ios" && $0.type == "photos" }, "权限清单里没有 iOS 相册"
        )
        let expected = try XCTUnwrap(entry.purposeKey.flatMap { DefaultTexts.text($0) })
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") as? String,
            expected
        )
    }

    /// 权限声明只来自清单：Info.plist 里的用途说明逐项对得上，不多不少（Release 没有清单以外的权限）。
    func testUsageDescriptionsAreExactlyThePermissionList() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual(info.keys.filter { $0.hasSuffix("UsageDescription") }, ["NSPhotoLibraryAddUsageDescription"])
    }

    /// 出口合规：只用系统 HTTPS、签名与哈希，属豁免；引入自带加密的 SDK 时要重新判断。
    func testExportComplianceIsDeclared() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "ITSAppUsesNonExemptEncryption") as? Bool, false)
    }

    /// 隐私清单如实列出收集的数据：不得为空，全部关联用户、不追踪；随埋点上报的标统计用途。
    /// #24 test-change：QA-07。提现申请的金额和账号申诉正文入库，按 Apple 定义另列财务信息与客户支持。
    /// 仍逐一检查全量类型、用户关联、用途和追踪状态。
    func testPrivacyManifestListsCollectedData() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        )
        let items = try XCTUnwrap(plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        let prefix = "NSPrivacyCollectedDataType"
        let names = items.compactMap { ($0[prefix] as? String).map { String($0.dropFirst(prefix.count)) } }
        XCTAssertEqual(names, [
            "PhoneNumber", "Name", "PaymentInfo", "OtherFinancialInfo", "UserID", "DeviceID", "PurchaseHistory",
            "SearchHistory", "BrowsingHistory", "ProductInteraction", "CustomerSupport", "OtherUserContent",
            "OtherDataTypes",
        ])
        for item in items {
            XCTAssertEqual(item[prefix + "Linked"] as? Bool, true)
            XCTAssertEqual(item[prefix + "Tracking"] as? Bool, false)
            let name = (item[prefix] as? String).map { String($0.dropFirst(prefix.count)) } ?? ""
            let tracked = ["UserID", "DeviceID", "BrowsingHistory", "ProductInteraction"].contains(name)
            XCTAssertEqual(
                item[prefix + "Purposes"] as? [String],
                (name == "BrowsingHistory" ? [] : [prefix + "PurposeAppFunctionality"])
                    + (tracked ? [prefix + "PurposeAnalytics"] : []), name
            )
        }
    }

    /// 埋点字段一变就要重新核对隐私清单：registered_domain 是浏览过的网站（已报 BrowsingHistory）；其余不含搜索词与个人信息。
    func testTrackedFieldsAreTheOnesTheManifestWasCheckedAgainst() throws {
        let data = try Data(contentsOf: SourceScan.root()
            .appendingPathComponent("contracts/snapshot/specs/events.json"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let events = try XCTUnwrap(root["events"] as? [String: [String: Any]])
        let fields = Set(events.values.flatMap { ($0["fields"] as? [String: Any] ?? [:]).keys })
        // #24 test-change：v7 新增分享交接渠道、步骤和保存计数，仍是 ProductInteraction。
        // 不允许带上分享文案、口令、商品或图片地址，即使字段名恰好被其他事件使用。
        XCTAssertEqual(fields.sorted(), [
            "attempt_id", "bridge_version", "cancelled", "category", "code", "config_version", "dropped_count",
            "duration_ms", "entry", "expected", "failed", "failure_reason", "frame", "h5_release", "handoff_channel",
            "hit", "installed", "kind", "link_id", "message_id", "method", "outcome", "page_version", "phase", "reason",
            "received", "registered_domain", "result", "route", "run_id", "schema_version", "sdk_error_code",
            "sdk_open_by", "stage", "step", "succeeded", "total", "type", "union_platform", "version",
        ])
        let share = events.filter { $0.key.hasPrefix("share_") }
        let expected = [
            "share_generate": ["result"], "share_copy": ["kind"], "share_cancel": ["stage"],
            "share_handoff": ["handoff_channel", "result"],
            "share_save_images": ["cancelled", "failed", "succeeded", "total"],
        ]
        XCTAssertEqual(share.mapValues { ($0["fields"] as? [String: Any] ?? [:]).keys.sorted() }, expected)
        for value in (share["share_save_images"]?["fields"] as? [String: [String: Any]] ?? [:]).values {
            XCTAssertEqual(value["type"] as? String, "integer")
        }
    }

    /// 正式包的自有 scheme：契约 apps.json 给 iOS 登记的、Info.plist 的 #else 分支声明的是同一个（解析配置见 D03）。
    func testReleaseSchemeMatchesContract() throws {
        let data = try Data(contentsOf: SourceScan.root()
            .appendingPathComponent("contracts/snapshot/contracts/apps.json"))
        let apps = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let inbound = try XCTUnwrap(apps["inbound"] as? [[String: Any]])
        let schemes = inbound.filter {
            $0["kind"] as? String == "custom_scheme" && ($0["platforms"] as? [String])?.contains("ios") == true
        }.compactMap { $0["scheme"] as? String }
        XCTAssertEqual(schemes, ["couli"])

        let plist = try SourceScan.read("App/Info.plist")
        let start = try XCTUnwrap(plist.range(of: "#if COULI_DEBUG_DEEPLINK"))
        let tail = plist[start.upperBound...]
        let release = try XCTUnwrap(tail.range(of: "#else"))
        let end = try XCTUnwrap(tail.range(of: "#endif"))
        let branch = tail[release.upperBound..<end.lowerBound]
        XCTAssertEqual(branch.components(separatedBy: "<string>couli</string>").count - 1, 1)
        XCTAssertFalse(branch.contains("couli-debug"))
    }
}
