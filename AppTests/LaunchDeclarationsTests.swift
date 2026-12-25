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

    /// 隐私清单如实列出收集的数据：不得为空，全部关联用户、不追踪；随埋点上报的四项另标统计用途。
    func testPrivacyManifestListsCollectedData() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        )
        let items = try XCTUnwrap(plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        let prefix = "NSPrivacyCollectedDataType"
        let names = items.compactMap { ($0[prefix] as? String).map { String($0.dropFirst(prefix.count)) } }
        XCTAssertEqual(names, [
            "PhoneNumber", "Name", "PaymentInfo", "UserID", "DeviceID", "PurchaseHistory", "SearchHistory",
            "ProductInteraction", "OtherUserContent", "OtherDataTypes",
        ])
        for item in items {
            XCTAssertEqual(item[prefix + "Linked"] as? Bool, true)
            XCTAssertEqual(item[prefix + "Tracking"] as? Bool, false)
            let name = (item[prefix] as? String).map { String($0.dropFirst(prefix.count)) } ?? ""
            let tracked = ["UserID", "DeviceID", "SearchHistory", "ProductInteraction"].contains(name)
            XCTAssertEqual(
                item[prefix + "Purposes"] as? [String],
                [prefix + "PurposeAppFunctionality"] + (tracked ? [prefix + "PurposeAnalytics"] : []), name
            )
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
