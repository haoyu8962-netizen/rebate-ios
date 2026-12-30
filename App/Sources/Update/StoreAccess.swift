import Foundation
import Generated
import UIKit

/// 本机的商店能力：安装来源、能否打开某家商店的详情页、打开。
/// `canOpen` 只是能力检查；真正打开失败时由 `open` 的回调告知（rule-gaps G08）。
@MainActor
protocol StoreAccess: AnyObject {
    /// 已按商店对照表归一化的安装来源商店键；读不到或不在表里为 nil。
    var installSource: String? { get }
    func canOpen(_ storeKey: String) -> Bool
    func open(_ storeKey: String, completion: @escaping @MainActor (Bool) -> Void)
}

/// iOS 只有 App Store。只接受当前平台与渠道的商店，跳转地址来自随包核对的应用 ID。
/// 商店表尚无键时，按契约 iOS 示例用同名渠道键。表中已有键后只接收表中值。
/// 不执行远端 store_url，版本是否已上架仍由 UpdateGate 在外跳前核对。
@MainActor
final class AppStoreAccess: StoreAccess {
    static let platform = "ios"
    static let channel = InstallChannel.appstore.rawValue
    static var bundledProductID: String? {
        Bundle.main.object(forInfoDictionaryKey: "CouliAppStoreID") as? String
    }

    private let store: AppStoreSpec?
    private let productID: String?
    private let application: () -> UIApplication

    init(table: [AppStoreSpec] = AppStores.forPlatform(AppStoreAccess.platform),
         productID: String? = nil,
         application: @escaping () -> UIApplication = { UIApplication.shared }) {
        let matching = table.filter { $0.platform == Self.platform && $0.channels.contains(Self.channel) }
        store = matching.count == 1 ? matching.first : nil
        self.productID = productID
        self.application = application
    }

    var installSource: String? {
        guard let store else { return nil }
        return store.key ?? (productID == nil ? nil : Self.channel)
    }

    func canOpen(_ storeKey: String) -> Bool {
        guard let url = detailURL(storeKey) else { return false }
        return application().canOpenURL(url)
    }

    func open(_ storeKey: String, completion: @escaping @MainActor (Bool) -> Void) {
        guard let url = detailURL(storeKey) else {
            completion(false)
            return
        }
        application().open(url, options: [:]) { success in
            completion(success)
        }
    }

    func detailURL(_ storeKey: String) -> URL? {
        guard let store, !storeKey.isEmpty, storeKey == installSource,
              let productID, let number = UInt64(productID), number > 0,
              String(number) == productID else { return nil }
        let address = "https://apps.apple.com/app/id" + productID
        guard store.target == nil || store.target == address else { return nil }
        return URL(string: address)
    }
}
