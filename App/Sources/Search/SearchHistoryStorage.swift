import ClientCore
import Clipboard
import Combine
import Config
import CouliNetwork
import Foundation
import Privacy
import ProductSearch

/// 搜索记录按环境和本次登录隔离，用户清空、退出账号、撤回同意、换环境都删除。未同意时不读取。
@MainActor
final class SearchHistoryStorage: EnvironmentSwitchCleaning {
    struct Scope: Codable, Equatable {
        let environment: String
        let epoch: String?
    }

    private struct Record: Codable {
        let scope: Scope
        let words: [String]
    }

    static let shared = SearchHistoryStorage(file: ClientFile(name: "search-history-v1.json"))
    let cleanerName = "Search.history"
    private let file: ClientFile
    private weak var history: SearchHistory?
    private var owner: Scope?
    private var scope: () -> Scope? = { nil }
    private var session: AnyCancellable?

    init(file: ClientFile) {
        self.file = file
    }

    func register(withdrawal: EnvironmentSwitchCleanerRegistry = PrivacyWithdrawalCleanup.registry,
                  environmentSwitch: EnvironmentSwitchCleanerRegistry = .shared) {
        for registry in [withdrawal, environmentSwitch] where !registry.registeredNames.contains(cleanerName) {
            registry.register(self)
        }
    }

    func attach(history: SearchHistory, login: AppLogin, routing: AppRouting, client: ApiClient) {
        bind(history: history) { [weak routing, weak client] in
            guard let routing, let client, routing.environment.gate == .settled, !routing.environment.switching,
                  routing.privacy.state.decision == .consented,
                  PrivacyWithdrawalCleanup.runner.credentialsReadable else { return nil }
            let identity = client.currentIdentity(credentialsReadable: true)
            guard identity.identityKnown, !identity.member || identity.loginEpoch?.isEmpty == false else { return nil }
            return Scope(
                environment: routing.environment.current.id,
                epoch: identity.member ? identity.loginEpoch : nil
            )
        }
        session = login.$sessionVersion.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.sessionChanged() }
        }
        routing.privacy.observeState { [weak self] state in
            guard let self, state.decision != .consented else { return }
            owner = nil
            history.replace(with: [])
        }
    }

    func bind(history: SearchHistory, scope: @escaping () -> Scope?) {
        self.history = history
        self.scope = scope
        history.onOpen = { [weak self] in self?.restore() }
        history.onEdit = { [weak self] words in self?.save(words) }
    }

    func sessionChanged() {
        guard owner != nil || !((history?.keywords ?? []).isEmpty) else {
            // 冷启动还没到搜索页就退出账号时也要移除旧记录。
            if let current = scope(), let data = try? file.read(),
               let saved = try? JSONDecoder().decode(Record.self, from: Data(data.utf8)), saved.scope != current {
                try? cleanForEnvironmentSwitch()
            }
            return
        }
        let current = scope()
        guard owner != current || current == nil else { return }
        try? cleanForEnvironmentSwitch()
        owner = current
    }

    func cleanForEnvironmentSwitch() throws {
        history?.replace(with: [])
        owner = nil
        try file.write(nil)
    }

    private func restore() {
        guard let current = scope() else {
            owner = nil
            history?.replace(with: [])
            return
        }
        if current == owner {
            return
        }
        history?.replace(with: [])
        owner = current
        guard let raw = try? file.read() else { return }
        guard let saved = try? JSONDecoder().decode(Record.self, from: Data(raw.utf8)), saved.scope == current else {
            try? file.write(nil)
            return
        }
        let safe = saved.words.filter(SearchInput.isKeyword)
        history?.replace(with: safe)
        if safe != saved.words {
            save(safe)
        }
    }

    private func save(_ input: [String]) {
        let words = input.filter(SearchInput.isKeyword)
        guard !words.isEmpty else {
            try? file.write(nil)
            return
        }
        guard let owner, owner == scope() else { return }
        do {
            let data = try JSONEncoder().encode(Record(scope: owner, words: words))
            try file.write(String(bytes: data, encoding: .utf8))
            var url = file.url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        } catch {
            try? file.write(nil)
        }
    }
}
