import ClientCore
import Config
import CouliNetwork
import Foundation
import Login
import Router

/// 最近一次校验成功的正式协议。只缓存公开正文，是否同意及点击时间另由 PrivacyStore 管理。
/// 普通变更更新 latest。一个弹窗第一次打开链接后固定全套版本，避免阅读途中或点同意前被换掉。
@MainActor
final class AgreementLibrary {
    typealias Fetch = @Sendable (String) async -> AgreementPublication?
    private struct Stored: Codable {
        let environment: String
        let documents: [AgreementPublication]
    }

    private struct Version: Decodable {
        let version: Int32?
    }

    private let environment: String
    private let currentEnvironment: () -> String
    private let fetch: Fetch
    private let file: ClientFile
    private var sources: [String: AgreementPublication] = [:]
    private var latest: [String: BundledAgreement]
    enum Reading {
        case launch, login, renewal
    }

    private var reading: Reading?
    private var pinned: [String: BundledAgreement]?
    private var minimum: [String: Int32] = [:]
    private var observation: ConfigObservation?
    private var refreshTasks: [String: Task<Void, Never>] = [:]

    static func production(client: ApiClient, settled: Bool) -> AgreementLibrary? {
        guard settled, let bundle = BundledAgreements.current,
              EnvironmentStore.runtimeEnvironmentId() == AppEnvironment.prod.id else { return nil }
        return AgreementLibrary(
            bundle: bundle, environment: AppEnvironment.prod.id,
            currentEnvironment: { EnvironmentStore.runtimeEnvironmentId() },
            file: ClientFile(name: "published-agreements-v1.json"),
            fetch: { await client.currentAgreement(type: $0) }
        )
    }

    init?(
        bundle: BundledAgreements, environment: String, currentEnvironment: @escaping () -> String,
        file: ClientFile, fetch: @escaping Fetch
    ) {
        guard bundle.status == .published, currentEnvironment() == environment,
              bundle.documents.count == AgreementPublication.types.count,
              Set(bundle.documents.map(\.type)) == AgreementPublication.types,
              bundle.documents.allSatisfy({ $0.isValid(published: true) }) else { return nil }
        self.environment = environment
        self.currentEnvironment = currentEnvironment
        self.file = file
        self.fetch = fetch
        latest = Dictionary(uniqueKeysWithValues: bundle.documents.map { ($0.type, $0) })
        restore()
    }

    var available: Bool {
        currentEnvironment() == environment
    }

    var versions: LegalVersions? {
        let selected = pinned ?? latest
        guard available, let privacy = selected["privacy"], let agreement = selected["agreement"] else { return nil }
        return LegalVersions(privacy: Int(privacy.version), agreement: Int(agreement.version))
    }

    func document(type: String) -> BundledAgreement? {
        guard available else { return nil }
        return (pinned ?? latest)[type]
    }

    func document(for destination: RouteDestination) -> BundledAgreement? {
        guard destination.route == "Agreement", let type = destination.params["type"]?.stringValue,
              let selected = document(type: type) else { return nil }
        if let specific = destination.params["version"] {
            guard case let .integer(value) = specific, value == Int64(selected.version) else { return nil }
        }
        return selected
    }

    func pin(for flow: Reading) {
        guard available, reading != flow, reading == nil || flow == .renewal else { return }
        reading = flow
        pinned = latest
    }

    func unpin(_ flow: Reading) {
        guard reading == flow else { return }
        reading = nil
        pinned = nil
    }

    func prepareRenewal() async -> Bool {
        guard await refresh(type: "privacy") else { return false }
        if let required = minimum["agreement"], (latest["agreement"]?.version ?? 0) < required {
            guard await refresh(type: "agreement") else { return false }
        }
        guard !Task.isCancelled else { return false }
        pin(for: .renewal)
        return reading == .renewal
    }

    func observe(_ config: ConfigStore) {
        observation = config.observe { [weak self] store in
            MainActor.assumeIsolated { self?.updated(store) }
        }
        updated(config)
    }

    private func updated(_ config: ConfigStore) {
        guard available, config.sourceRaw != ConfigStore.sourceBundled,
              let json = config.value(key: "legal"),
              let versions = try? JSONDecoder().decode([String: Version].self, from: Data(json.utf8)) else { return }
        for (type, item) in versions {
            guard let version = item.version, let base = latest[type], version > base.version else { continue }
            minimum[type] = max(version, minimum[type] ?? 0)
            guard refreshTasks[type] == nil else { continue }
            refreshTasks[type] = Task { [weak self] in
                _ = await self?.refresh(type: type)
                self?.refreshTasks[type] = nil
            }
        }
    }

    /// 10004 必须从当前环境的在线元数据及其指定文章重新验证，不接受旧缓存作为本次成功。
    @discardableResult
    func refresh(type: String) async -> Bool {
        guard available, AgreementPublication.types.contains(type), !Task.isCancelled,
              let result = await fetch(type), result.metadata.type == type, available, !Task.isCancelled,
              result.metadata.version >= (minimum[type] ?? 1), let previous = latest[type],
              let document = AgreementText.document(result, replacing: previous) else { return false }
        latest[type] = document
        sources[type] = result
        save()
        return true
    }

    private func restore() {
        guard let raw = try? file.read(), raw.utf8.count <= 8 * 1024 * 1024,
              let stored = try? JSONDecoder().decode(Stored.self, from: Data(raw.utf8)),
              stored.environment == environment, stored.documents.count <= AgreementPublication.types.count,
              Set(stored.documents.map(\.metadata.type)).count == stored.documents.count else { return }
        for source in stored.documents {
            let type = source.metadata.type
            guard let base = latest[type], source.metadata.version > base.version,
                  let newer = AgreementText.document(source, replacing: base) else { continue }
            latest[type] = newer
            sources[type] = source
        }
    }

    private func save() {
        let stored = Stored(
            environment: environment,
            documents: sources.values.sorted { $0.metadata.type < $1.metadata.type }
        )
        guard let bytes = try? JSONEncoder().encode(stored),
              let text = String(data: bytes, encoding: .utf8) else { return }
        try? file.write(text)
    }
}
