import AgentCore
import BridgeHost
import ClientCore
import Combine
import Config
import CouliNetwork
import Foundation
import Generated
import os
import ProductSearch
import Router

/// App 的配置存储（03 §4.3；APP-03b）：持有 Core 的 `ConfigStore`，把快照发布给各 Feature。
///
/// - 环境闸门通过后才冷启动（读 LKG、后台拉取）：blocked 时任何模块都不得读缓存（EnvironmentStore）。
/// - 回前台带 ETag 拉取（304 不变）；拉取经 ApiClient（getConfig 在基本模式与隐私未决的白名单里）。
/// - LKG 文件放 Application Support（「清除缓存」不清）；切换环境时清掉（`ConfigLKGCleaner` 登记在切换环境的注册表）。
/// - 包内只读配置由 ReleaseDefaults 提供。生产包只用构建时导出的平台搜索开关与锁定的链接表。
/// - bridge_origins 验签（N-22）：随包公钥表 `signKeys`（构建配置 `CouliConfigSignKeys`）+ 本应用 appId（与 X-App-Id 同源）+
///   每次现取的运行环境 id，经 BridgeHost 的 `BridgeOriginsVerifier` 验；ConfigStore 只拿到验过的 {version, origins}。
@MainActor
final class AppConfig: ObservableObject {
    static let fileName = "config-lkg.json"
    /// Info.plist 里随包配置签名公钥表的键（= $(COULI_CONFIG_SIGN_KEYS)，见 App/Config/*.xcconfig）。
    nonisolated static let signKeysInfoKey = "CouliConfigSignKeys"

    /// 随包公钥表：Info.plist `CouliConfigSignKeys` 经 `ConfigSignKeys.parse`；缺键或为空时是空表（一律验不过、白名单为空）。
    nonisolated static var bundledSignKeys: ConfigSignKeys {
        ConfigSignKeys.parse(Bundle.main.object(forInfoDictionaryKey: signKeysInfoKey) as? String ?? "")
    }

    // 与快照同步刷新，避免每次重绘 Tab、搜索、订单时都解码整个配置。
    @Published private var confirmedAgent = AgentAvailability(config: "{}")
    private var expiryTask: Task<Void, Never>?

    var agentAccess: AgentAvailability {
        store.allowsTransactions ? confirmedAgent : AgentAvailability(config: "{}")
    }

    private struct EntryScope: Equatable {
        let generation: UInt64
        let state: SessionState
        let bindingEpoch: UInt64
    }

    private var entryScope: EntryScope?
    private var entryAfter: UInt64 = 0
    private var entryConfirmed = false
    @Published private(set) var snapshotJson: String
    @Published private(set) var source: String

    let store: ConfigStore
    let cleaner: ConfigLKGCleaner
    private var observation: ConfigObservation?
    private var started = false
    private var wasBackgrounded = false

    init(
        client: ApiClient,
        file: ClientFile = ClientFile(name: AppConfig.fileName),
        environmentRegistry: EnvironmentSwitchCleanerRegistry = .shared,
        clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        signKeys: ConfigSignKeys = AppConfig.bundledSignKeys,
        environmentId: @escaping () -> String = { EnvironmentStore.runtimeEnvironmentId() }
    ) {
        let store = ConfigStore(
            readFile: file.read,
            writeFile: file.write,
            fetcher: ConfigFetcher.make(client: client),
            clock: clock,
            bundled: ReleaseDefaults.bundled,
            verifyBridgeOrigins: Self.bridgeOriginsVerifier(
                appId: AppNetwork.identity.appId, signKeys: signKeys, environmentId: environmentId
            )
        )
        self.store = store
        snapshotJson = store.snapshotJson
        source = store.sourceRaw
        cleaner = ConfigLKGCleaner(store: store)
        environmentRegistry.replace(cleaner)
        observation = store.observe { [weak self] updated in
            MainActor.assumeIsolated {
                self?.apply(updated)
            }
        }
    }

    /// ConfigStore 的 bridge_origins 验签闭包：每次调用现取运行环境 id（切换环境后用新环境）；通过返回 {version, origins}。
    /// 验不过记一条系统日志（reason + kid + env；不写 jws 全文与 origins）。ConfigStore 只在 200 新配置生效与旧 LKG 现验时
    /// 调它，所以天然是一版文档一条。
    nonisolated static func bridgeOriginsVerifier(
        appId: String, signKeys: ConfigSignKeys, environmentId: @escaping () -> String
    ) -> ([String: Any], Int?) -> (version: Int, origins: [String])? {
        { config, lastGoodVersion in
            let env = environmentId()
            let verdict = BridgeOriginsVerifier.verify(
                config: config, appId: appId, env: env, lastGoodVersion: lastGoodVersion, keys: signKeys
            )
            switch verdict {
            case let .accepted(allowlist):
                return (allowlist.version, allowlist.origins)
            case let .rejected(reason):
                let jws = (config["bridge_origins"] as? [String: Any])?["jws"] as? String
                let kid = jws.flatMap(BridgeOriginsVerifier.headerKid)
                AppConfigLog.originsRejected(reason: reason, kid: kid, env: env)
                return nil
            }
        }
    }

    /// 环境闸门通过后调用一次：读 LKG，后台拉取。
    func startIfSettled(_ gate: EnvironmentGate) {
        guard gate == .settled, !started else {
            return
        }
        started = true
        store.onColdStart()
    }

    /// 切换环境提交完成后（LKG 已在清理阶段删掉）：在新环境重新读 LKG、重新拉取（APP-03b 共性 5）。
    func environmentChanged() {
        guard started else {
            return
        }
        store.onColdStart()
    }

    func enteredBackground() {
        wasBackgrounded = true
    }

    /// BR-AI-12：换号、退出或手机绑定变化时先收起。ConfigStore 会合并在途请求后的刷新。
    func agentSessionChanged(generation: UInt64, state: SessionState, bindingEpoch: UInt64 = 0) {
        // 冷启动 getMe 只补齐既有事实。实际绑定成功才会改变 PhoneBindingStore.epoch。
        let access: SessionState = state == .phoneBound ? .loggedIn : state
        let next = EntryScope(generation: generation, state: access, bindingEpoch: bindingEpoch)
        guard entryScope != next else { return }
        entryScope = next
        entryAfter = store.issuedFetchId
        entryConfirmed = false
        confirmedAgent = AgentAvailability(config: "{}")
        requestFresh()
    }

    private func apply(_ updated: ConfigStore) {
        let snapshot = updated.snapshotJson
        // 本地文件和包内示例没有本次身份的确认。相同内容的 200 或有效的 304 也可以恢复。
        rescheduleExpiry(updated)
        let confirmed = updated.appliedFetchId > entryAfter && updated.allowsTransactions
        if confirmed != entryConfirmed || (confirmed && snapshotJson != snapshot) {
            confirmedAgent = AgentAvailability(config: confirmed ? snapshot : "{}")
            entryConfirmed = confirmed
        }
        if snapshotJson != snapshot {
            snapshotJson = snapshot
        }
        source = updated.sourceRaw
    }

    /// 页面停留在前台也按期收起入口，回前台和点击时另按实时时钟核对。
    private func rescheduleExpiry(_ updated: ConfigStore) {
        expiryTask?.cancel()
        expiryTask = nil
        guard let remaining = updated.freshForMillis else { return }
        expiryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(remaining))
            } catch {
                return
            }
            self?.store.refreshFreshness()
        }
    }

    deinit {
        expiryTask?.cancel()
    }

    /// 50304 或身份变化后请求新配置。环境闸门未通过、还没冷启动时不拉。
    func requestFresh() {
        guard started else { return }
        store.requestFresh()
    }

    /// 回前台（之前进过后台）：带 ETag 拉取。
    func enteredForeground() {
        guard started, wasBackgrounded else {
            return
        }
        wasBackgrounded = false
        store.onForeground()
    }
}

/// 配置的系统日志（与 ClientCore 的 ConfigLog 同一 subsystem / category）。
enum AppConfigLog {
    static let logger = Logger(subsystem: "com.couli.app", category: "config")

    /// 仅记录公开标识中的 ASCII 字母数字、点、下划线和连字符，不把原始头或控制符写入系统日志。
    static func publicKeyLabel(_ kid: String?) -> String {
        guard let kid, !kid.isEmpty else { return "-" }
        let label = kid.utf8.prefix(64).map { byte -> UInt8 in
            switch byte {
            case 45, 46, 48...57, 65...90, 95, 97...122: byte
            default: 95
            }
        }
        return String(bytes: label, encoding: .utf8) ?? "-"
    }

    static func originsRejected(reason: String, kid: String?, env: String) {
        let kidText = publicKeyLabel(kid)
        let detail = "reason=\(reason) kid=\(kidText) env=\(env)"
        logger.warning("config: bridge_origins rejected \(detail, privacy: .public)")
    }
}

/// LKG 的清理项（只登记在切换环境的注册表：撤回同意不清配置；「清除缓存」不清 LKG，03 §4.3）。
@MainActor
final class ConfigLKGCleaner: EnvironmentSwitchCleaning {
    static let name = "ConfigStore.lkg"

    let cleanerName = ConfigLKGCleaner.name
    private let store: ConfigStore

    init(store: ConfigStore) {
        self.store = store
    }

    func cleanForEnvironmentSwitch() throws {
        try store.clearForEnvironmentSwitch()
    }
}

/// 搜索页的配置源（APP-06a）：Tab 三层取值、确认编号、刷新与订阅都转给 ConfigStore。
extension AppConfig: SearchConfigSource {
    func searchStatusLayers() -> [String: Any] {
        store.searchStatusLayers()
    }

    var confirmedSearchStatus: [String: Any]? {
        store.confirmedSearchStatus
    }

    var issuedFetchId: UInt64 {
        store.issuedFetchId
    }

    var appliedFetchId: UInt64 {
        store.appliedFetchId
    }

    func observeSearchConfig(_ handler: @escaping @MainActor () -> Void) -> SearchObservation {
        let token = store.observe { _ in
            MainActor.assumeIsolated { handler() }
        }
        return SearchObservation { token.cancel() }
    }
}

/// 详情页与搜索列表的平台购买状态（APP-06a R2-01）：`features.platform_status.<platform>` 逐个平台回落，订阅转给 ConfigStore。
extension AppConfig: PurchaseStatusSource {
    func purchaseStatus(platform: String) -> String? {
        purchaseStatus(platform: platform, override: nil)
    }

    func purchaseStatus(platform: String, override: String?) -> String? {
        let status = override ?? store.platformStatus(platform: platform)
        if store.allowsTransactions || status == PlatformPurchase.notLaunched.rawValue {
            return status
        }
        return PlatformPurchase.maintenance.rawValue
    }

    func observePurchaseStatus(_ handler: @escaping @MainActor () -> Void) -> SearchObservation {
        observeSearchConfig(handler)
    }
}
