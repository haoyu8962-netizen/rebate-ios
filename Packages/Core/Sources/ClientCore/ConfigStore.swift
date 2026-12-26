import Foundation

/// 一次 `/v1/config` 拉取的结果（fetcher 回调给 ConfigStore）。
public struct ConfigReply: Sendable, Equatable {
    public static let ok = "ok"
    public static let notModified = "not_modified"
    public static let failure = "failure"

    /// ok / not_modified / failure。
    public let kindRaw: String
    /// ok 时的 data（JSON 对象文本）。
    public let bodyJson: String?
    /// 响应头 ETag（原样，不拆引号或 W/ 前缀）。
    public let etag: String?

    public init(kindRaw: String, bodyJson: String?, etag: String?) {
        self.kindRaw = kindRaw
        self.bodyJson = bodyJson
        self.etag = etag
    }
}

/// 配置存储（03 §4.3）：启动先读 LKG 文件，再后台拉 `/v1/config`；拉取失败继续用 LKG；没有 LKG 用包内默认配置。
///
/// - 冷启动：同步读 LKG 文件（最近一次成功的响应），立即可读；随后发起后台拉取（不带 If-None-Match）。
/// - 回前台：带 If-None-Match（当前配置或 LKG 的 ETag，原样）拉取；304 时内容与来源都不变。
/// - 成功响应：先写 LKG 文件，再成为当前配置（写文件失败时当前配置照常生效，只是下次启动读不到这份 LKG）。
/// - 取值：`value(key:)`、`searchStatus(platform:)` 按「当前 → LKG → 包内」逐项回落；`linkPatterns` 按「当前 → 上一次成功的
///   完整版本 → 包内」。上一次成功的 link_patterns 随 LKG 文件保存（新响应没带链接表时不丢）。
/// - 可信 H5 源（N-22）：`trustedOrigins` 只取验签通过的「上次可用白名单」（随 LKG 文件的 `bridge_origins_last_good` 保存）；
///   新文档验不过保留上次可用，失败值不写成上次可用（AC-S1-180 ②）。见 ConfigStore+BridgeOrigins.swift。
/// - 同一时刻只有一个拉取在途（在途时回前台不再发）。切换环境（`clearForEnvironmentSwitch`）删 LKG 文件、丢掉当前配置，
///   在途拉取的结果到达后丢弃。「清除缓存」不清 LKG（03 §4.3）：LKG 文件放在 Application Support，不在缓存目录。
/// - 可观察：`observe` 登记的回调在快照或来源变化时调用。
///
/// 不是线程安全的：生产代码只在主线程使用（App 的 AppConfig 是 @MainActor，fetcher 回到主线程回调）。
/// TODO(N-21): 无缓存却收到 304、无 ETag 的后续请求、ETag 是否跨进程持久化、并发响应乱序未规定（rule-gaps 第 3 条）：
/// 这里 ETag 随 LKG 保存，回前台只发当前配置或 LKG 的 ETag，304 一律不改内容；同一时刻只有一个在途请求。
public final class ConfigStore {
    public static let sourceCurrent = "current"
    public static let sourceLKG = "lkg"
    public static let sourceBundled = "bundled"

    private let readFile: () throws -> String?
    private let writeFile: (String?) throws -> Void
    private let fetcher: (String?, @escaping (ConfigReply) -> Void) -> Void
    private let clock: () -> Int64
    private let bundled: ConfigDocument?
    /// bridge_origins 验签（N-22；App 注入 BridgeHost 的验签器，ClientCore 不依赖 BridgeHost）：入参是配置文档（data 对象）与
    /// 上次可用白名单的 version，通过返回 {version, origins}，不通过返回 nil。运行环境 id 由闭包在每次调用时现取。
    private let verifyBridgeOrigins: (_ config: [String: Any], _ lastGoodVersion: Int?)
        -> (version: Int, origins: [String])?

    private var freshness: ConfigFreshness?
    private var lastAnnouncedFreshness = false
    private var current: Layer?
    private var lkg: Layer?
    /// 上一次成功的完整 link_patterns（随 LKG 文件保存）。
    private var lastGoodPatterns: [String: Any]?
    /// 上次可用（验签通过）的 bridge_origins 白名单（随 LKG 文件保存）；没有为 nil。
    private(set) var lastGoodOrigins: BridgeOriginsLastGood?
    /// 在途拉取的编号；没有为 nil。同一时刻只有一个在途拉取。
    private var inFlight: UInt64?
    /// 已发出的拉取的最大编号（单调递增，切换环境不归零）。
    private var sequence: UInt64 = 0
    /// 最近一次被服务端确认的拉取编号（200 取得新配置，或有效的 304 重新确认当前配置）；还没有为 0（APP-06a 共性 10）。
    private var appliedId: UInt64 = 0
    /// `requestFresh` 时有拉取在途：在途的这次结算后再发一次（在途的那次是此刻之前发出的，结果不能当作更新的配置）。
    private var pendingFresh = false
    /// 切换环境时 +1：之前发出的拉取结果丢弃。
    private var generation: UInt64 = 0
    private var observers: [UUID: (ConfigStore) -> Void] = [:]
    /// 生效文档的变化次数（每次通知订阅者 +1）：bridge_disabled_methods 形状不对的系统日志按它去重。
    private var revision: UInt64 = 0
    /// 已为哪一版生效文档记过 bridge_disabled_methods 的 warn（系统日志出口）。
    private var warnedDisabledRevision: UInt64?

    private struct Layer {
        let document: ConfigDocument
        let etag: String?
    }

    public init(
        readFile: @escaping () throws -> String?,
        writeFile: @escaping (String?) throws -> Void,
        fetcher: @escaping (String?, @escaping (ConfigReply) -> Void) -> Void,
        clock: @escaping () -> Int64,
        bundled: String,
        verifyBridgeOrigins: @escaping (_ config: [String: Any], _ lastGoodVersion: Int?)
            -> (version: Int, origins: [String])? = { _, _ in nil }
    ) {
        self.readFile = readFile
        self.writeFile = writeFile
        self.fetcher = fetcher
        self.clock = clock
        self.bundled = ConfigDocument.parse(bundled)
        self.verifyBridgeOrigins = verifyBridgeOrigins
    }

    // MARK: - 读

    /// current / lkg / bundled。
    public var sourceRaw: String {
        if current != nil {
            return Self.sourceCurrent
        }
        return lkg != nil ? Self.sourceLKG : Self.sourceBundled
    }

    /// 当前生效的配置 data（JSON 对象文本）。
    public var snapshotJson: String {
        effectiveDocument?.json ?? "{}"
    }

    /// 生效的那一份文档（当前 → LKG → 包内，整份选择；`snapshotJson` 即它的文本）。
    private var effectiveDocument: ConfigDocument? {
        current?.document ?? lkg?.document ?? bundled
    }

    public static let bridgeDisabledMethodsKey = "bridge_disabled_methods"

    /// 桥方法远程禁用名单（F-X-24；03 §5.3「方法远程禁用（试行）」）：与 bridge_origins、share_domains 同口径，从整份生效文档
    /// （`snapshotJson` 那一份）读取，不逐键回落——当前文档缺键或键无效时为空集合，不复活旧文档里的名单。
    /// 缺键 → 空集合、不记日志；形状不对（见 `ConfigResolver.bridgeDisabledMethods`）→ 整键按缺省空集合，记一条只含键名的 warn：
    /// 传了 `warn` 交给它；没传走系统日志（桥准入与能力列表每次都读，同一版生效文档只记一次）。
    public func bridgeDisabledMethods(warn: ((String) -> Void)? = nil) -> Set<String> {
        let key = Self.bridgeDisabledMethodsKey
        guard let raw = effectiveDocument?.object[key] else {
            return []
        }
        if let methods = ConfigResolver.bridgeDisabledMethods(raw) {
            return methods
        }
        if let warn {
            warn(key)
        } else if warnedDisabledRevision != revision {
            warnedDisabledRevision = revision
            ConfigLog.invalidKey(key)
        }
        return []
    }

    /// 键（"a.b" 路径）按当前 → LKG → 包内回落后的值（JSON 文本）。
    public func value(key: String) -> String? {
        for layer in layers {
            if let value = layer?.value(at: key) {
                return ConfigDocument.encode(value)
            }
        }
        return nil
    }

    /// 某个平台的搜索 Tab 状态（逐个平台回落；见 `ConfigResolver.searchStatus`）。
    public func searchStatus(platform: String) -> String? {
        ConfigResolver.searchStatus(layers: layers, platformKey: platform)
    }

    /// 某个平台的购买状态 `features.platform_status.<platform>`（契约 PlatformPurchaseStatus：on / maintenance /
    /// not_launched；APP-06a R2-01）：与搜索开关同样逐个平台回落（当前 → LKG → 包内），取第一层带该平台字符串取值的。
    /// 三层都没有时为 nil，由调用方决定（TODO(N-27)）。
    public func platformStatus(platform: String) -> String? {
        for layer in layers {
            if let value = layer?.value(at: "features.platform_status") as? [String: Any],
               let status = value[platform] as? String {
                return status
            }
        }
        return nil
    }

    /// link_patterns（当前 → 上一次成功 → 包内）。
    public var linkPatternsJson: String? {
        let previous = lastGoodPatterns.map { ConfigDocument(object: ["link_patterns": $0]) }
        return ConfigResolver.linkPatterns(layers: [current?.document, previous, bundled])
            .flatMap { ConfigDocument.encode($0) }
    }

    /// BR-ID-10：深链第三方目标只从当前生效文档读取。缺键/类型错误按空名单处理，不与旧配置拼接。
    public var externalHosts: [String] {
        effectiveDocument?.object["external_hosts"] as? [String] ?? []
    }

    private var layers: [ConfigDocument?] {
        [current?.document, lkg?.document, bundled]
    }

    /// 搜索 Tab 用的三层原始取值（APP-06a `SearchTabs.resolve` 的输入）：`current` / `lkg` / `bundled` 各为该层
    /// `features.search_status` 的原样对象（未知取值保留，由 SearchTabs 按 off 处理、不回落）；某层没有该对象时不放。
    public func searchStatusLayers() -> [String: Any] {
        var out: [String: Any] = [:]
        let named: [(String, ConfigDocument?)] = [
            (Self.sourceCurrent, current?.document), (Self.sourceLKG, lkg?.document), (Self.sourceBundled, bundled),
        ]
        for (name, layer) in named {
            if let object = layer?.value(at: "features.search_status") as? [String: Any] {
                out[name] = object
            }
        }
        return out
    }

    /// 最近一次被服务端确认的那份配置（当前配置，没有当前配置时为 LKG）里的 `features.search_status` 原样对象；
    /// 没有为 nil。search_disabled 之后只按它里面「明确为 on」恢复平台（APP-06a 共性 8）。
    public var confirmedSearchStatus: [String: Any]? {
        (current?.document ?? lkg?.document)?.value(at: "features.search_status") as? [String: Any]
    }

    /// 已发出的拉取的最大编号（单调递增）。编号大于它的拉取一定在此刻之后才发出。
    public var issuedFetchId: UInt64 {
        sequence
    }

    /// 最近一次被服务端确认（200 或有效的 304）的拉取编号；还没有为 0。
    public var appliedFetchId: UInt64 {
        appliedId
    }

    // MARK: - 生命周期

    /// 冷启动：同步读 LKG，再发起后台拉取。
    public func onColdStart() {
        loadLKG()
        notify()
        fetch(ifNoneMatch: nil)
    }

    /// 回前台：带 ETag 拉取（在途时不再发）。
    public func onForeground() {
        refreshFreshness()
        fetch(ifNoneMatch: conditionalEtag)
    }

    /// 要一份「此刻之后才发出」的配置（APP-06a 共性 2、8：50304 search_disabled 刷新配置）：没有在途拉取就立即拉取
    /// （带 ETag）；有在途拉取时，它结算（成功或失败）后再发一次。
    public func requestFresh() {
        guard inFlight == nil else {
            pendingFresh = true
            return
        }
        fetch(ifNoneMatch: conditionalEtag)
    }

    /// 切换环境：删 LKG 文件，丢掉当前配置与 LKG（回到包内默认），在途拉取的结果丢弃。删除失败抛错（清理器据此阻断）。
    public func clearForEnvironmentSwitch() throws {
        generation &+= 1
        inFlight = nil
        pendingFresh = false
        appliedId = 0
        freshness = nil
        current = nil
        lkg = nil
        lastGoodPatterns = nil
        lastGoodOrigins = nil
        notify()
        try writeFile(nil)
    }

    /// 快照或来源变化时回调（主线程）。返回的令牌释放时注销。
    public func observe(_ handler: @escaping (ConfigStore) -> Void) -> ConfigObservation {
        let id = UUID()
        observers[id] = handler
        return ConfigObservation { [weak self] in
            self?.observers[id] = nil
        }
    }

    /// 配置过期不丢只读内容。下单、转链或打开 Agent 前用当前时钟复核。
    public var freshForMillis: Int64? {
        freshness?.remainingMillis(now: clock())
    }

    public var allowsTransactions: Bool {
        freshForMillis != nil
    }

    public func refreshFreshness() {
        if lastAnnouncedFreshness != allowsTransactions {
            notify()
        }
    }
}

private extension ConfigStore {
    var conditionalEtag: String? {
        guard let etag = (current ?? lkg)?.etag, !etag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return etag
    }

    func loadLKG() {
        guard let text = try? readFile(), let file = LKGFile.decode(text, verify: verifiedOrigins) else {
            freshness = nil
            lkg = nil
            lastGoodPatterns = nil
            lastGoodOrigins = nil
            return
        }
        freshness = ConfigFreshness(file)
        lkg = Layer(document: file.document, etag: file.etag)
        lastGoodPatterns = file.lastGoodPatterns ?? file.document.value(at: "link_patterns")
            .flatMap(ConfigResolver.completePatterns)
        // 解码时在当前运行环境复验，旧缓存的明文名单和版本号不直接生效。
        lastGoodOrigins = file.lastGoodOrigins
    }

    /// 用注入的验签闭包验一份文档的 bridge_origins；通过返回新的上次可用，不通过为 nil。
    func verifiedOrigins(_ document: ConfigDocument, lastGoodVersion: Int?) -> BridgeOriginsLastGood? {
        guard let accepted = verifyBridgeOrigins(document.object, lastGoodVersion),
              let jws = BridgeOriginsLastGood.signedValue(document) else { return nil }
        return BridgeOriginsLastGood(version: accepted.version, origins: accepted.origins, jws: jws)
    }

    func fetch(ifNoneMatch: String?) {
        guard inFlight == nil else {
            return
        }
        sequence &+= 1
        let id = sequence
        inFlight = id
        let sent = generation
        fetcher(ifNoneMatch) { [weak self] reply in
            self?.receive(reply, id: id, generation: sent, sentEtag: ifNoneMatch)
        }
    }

    func receive(_ reply: ConfigReply, id: UInt64, generation sent: UInt64, sentEtag: String?) {
        guard sent == generation, inFlight == id else {
            return
        }
        inFlight = nil
        apply(reply, id: id, sentEtag: sentEtag)
        refreshFreshness()
        if pendingFresh {
            pendingFresh = false
            fetch(ifNoneMatch: conditionalEtag)
        }
    }

    func apply(_ reply: ConfigReply, id: UInt64, sentEtag: String?) {
        if reply.kindRaw == ConfigReply.notModified {
            confirm(id, sentEtag: sentEtag, receivedEtag: reply.etag)
            return
        }
        guard reply.kindRaw == ConfigReply.ok,
              let document = ConfigDocument.parse(reply.bodyJson)
        else {
            // 失败、内容不是 JSON 对象：内容与来源都不变。
            return
        }
        let patterns = document.value(at: "link_patterns").flatMap(ConfigResolver.completePatterns)
            ?? lastGoodPatterns
        // 用当前上次可用的 version 验新文档：通过成为新的上次可用；不通过保留原上次可用（LKG 文件里照旧写原值，不写失败值）。
        let origins = verifiedOrigins(document, lastGoodVersion: lastGoodOrigins?.version) ?? lastGoodOrigins
        let file = LKGFile(
            document: document, etag: reply.etag, savedAt: clock(), lastGoodPatterns: patterns, lastGoodOrigins: origins
        )
        // 先写 LKG 文件（下次启动可读），再让新配置生效。写失败不影响本次使用。
        freshness = ConfigFreshness(file)
        try? writeFile(file.encode())
        lkg = current ?? lkg
        current = Layer(document: document, etag: reply.etag)
        lastGoodPatterns = patterns
        lastGoodOrigins = origins
        appliedId = id
        notify()
    }

    /// 有效的 304（APP-06a 共性 10）：带 ETag 发出、且本进程有对应的那份配置（当前配置或 LKG）时，服务端重新确认了它：
    /// 记下确认编号并通知订阅者（search_disabled 分界之后的确认据此恢复明确为 on 的平台）；仅刷新取回时刻，保留原内容、ETag 与来源。
    /// 没带 ETag、或没有可确认的配置时的 304 不改任何东西（TODO(N-21) rule-gaps 第 3 条）。同一时刻只有一个在途拉取、
    /// 切换环境作废在途结果，所以结算时被确认的仍是发出时那一份。
    func confirm(_ id: UInt64, sentEtag: String?, receivedEtag: String?) {
        guard let sentEtag, sentEtag == conditionalEtag, receivedEtag == nil || receivedEtag == sentEtag,
              let layer = current ?? lkg else { return }
        let file = LKGFile(
            document: layer.document, etag: sentEtag, savedAt: clock(),
            lastGoodPatterns: lastGoodPatterns, lastGoodOrigins: lastGoodOrigins
        )
        freshness = ConfigFreshness(file)
        try? writeFile(file.encode())
        appliedId = id
        notify()
    }

    func notify() {
        lastAnnouncedFreshness = allowsTransactions
        if !lastAnnouncedFreshness {
            freshness = nil
        }
        revision &+= 1
        for handler in observers.values {
            handler(self)
        }
    }
}
