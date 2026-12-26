import CouliNetwork
import Foundation
import Update

/// 冷启动的调用发生在 AppRouting 初始化中。等当前主线程装配完成、网络接上环境和隐私来源，再发请求。
@MainActor
final class NetworkUpdateChecker: UpdateChecker {
    private let client: ApiClient
    private var registrationSerial: UInt64 = 0
    private var needsDevice = false
    var retryAfterRegistration: (@MainActor () -> Void)?

    func deviceRegistered() {
        registrationSerial &+= 1
        guard needsDevice else { return }
        needsDevice = false
        retryAfterRegistration?()
    }

    private let configuration: () -> String?

    init(client: ApiClient, configuration: @escaping () -> String?) {
        self.client = client
        self.configuration = configuration
    }

    func check(completion: @escaping @MainActor (UpdateCheckOutcome) -> Void) {
        let owner = client.invalidationTicket
        let before = registrationSerial
        needsDevice = false
        Task { @MainActor [self] in
            let result = await client.send(ApiCall(operationId: "checkAppVersion"), ticket: owner)
            if client.invalidationTicket == owner, result == .localReject(reason: LocalRejectReason.deviceNotReady) {
                needsDevice = true
                completion(.failure)
                // 注册完成与本地拒绝的回调可能乱序，不能漏掉先到的一次通知。
                if before != registrationSerial, needsDevice {
                    needsDevice = false
                    retryAfterRegistration?()
                }
                return
            }
            guard client.invalidationTicket == owner,
                  case let .success(data?, _, _) = result,
                  let value = Self.parse(data, appUpdate: configuration()) else {
                completion(.failure)
                return
            }
            completion(.success(value))
        }
    }

    private struct Interval: Decodable {
        let recheckIntervalSec: Int32
    }

    /// 契约允许最低、建议、已上架版本为 null。缺字段与 null 不同，坏响应不能解除上一次强更。
    private struct NullableVersion: Decodable {
        let value: String?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            value = container.decodeNil() ? nil : try container.decode(String.self)
        }
    }

    private struct Check: Decodable {
        let latestVersion: String
        let minSupportedVersion: NullableVersion
        let recommendedVersion: NullableVersion
        let updateTitle: String
        let updateNotes: String
        let storeUrl: String
        let defaultStore: String
        let stores: [Listing]
    }

    private struct Listing: Decodable {
        let store: String
        let listedVersion: NullableVersion
    }

    private static func valid(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { $0 == "0" || $0.first != "0" }
            && UpdateGate.compareVersions(a: version, b: version) == 0
    }

    static func parse(_ data: Data, appUpdate: String?) -> UpdateCheckResult? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let check = try? decoder.decode(Check.self, from: data),
              !check.defaultStore.isEmpty, !check.storeUrl.isEmpty,
              valid(check.latestVersion),
              [check.minSupportedVersion.value, check.recommendedVersion.value].compactMap(\.self).allSatisfy(valid),
              check.stores.contains(where: { $0.store == check.defaultStore }) else { return nil }

        var seen = Set<String>()
        var stores: [UpdateStoreListing] = []
        for row in check.stores {
            guard !row.store.isEmpty, seen.insert(row.store).inserted else { return nil }
            guard let version = row.listedVersion.value else { continue }
            guard valid(version) else { return nil }
            stores.append(UpdateStoreListing(store: row.store, version: version))
        }
        let interval = appUpdate.flatMap { try? decoder.decode(Interval.self, from: Data($0.utf8)) }
        return UpdateCheckResult(
            minSupported: check.minSupportedVersion.value, recommended: check.recommendedVersion.value,
            latest: check.latestVersion, defaultStore: check.defaultStore, stores: stores,
            recheckIntervalSec: interval.map { Int($0.recheckIntervalSec) }.flatMap { $0 > 0 ? $0 : nil }
                ?? UpdateGate.defaultRecheckIntervalSec,
            updateTitle: check.updateTitle, updateNotes: check.updateNotes
        )
    }
}
