import Combine
import CouliNetwork
import Foundation
import WalletCore

/// 临时导出物只持有本机文件。取消、账户变更或选择保存位置结束后立即清理临时副本。
public final class CopyExportFile: Identifiable, Sendable {
    public let id = UUID()
    public let local: URL

    public static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("CouliCopyExports", isDirectory: true)
    }

    public static func destination() -> URL {
        folder.appendingPathComponent("Couli-" + UUID().uuidString + ".zip")
    }

    public init?(local: URL) {
        let name = local.deletingPathExtension().lastPathComponent
        guard local.isFileURL, local.pathExtension == "zip", name.hasPrefix("Couli-"),
              UUID(uuidString: String(name.dropFirst(6))) != nil,
              local.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
              == Self.folder.standardizedFileURL.resolvingSymlinksInPath(),
              let attributes = try? local.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              attributes.isRegularFile == true, attributes.isSymbolicLink == false else { return nil }
        self.local = local
    }

    public func discard() {
        try? FileManager.default.removeItem(at: local)
    }

    deinit {
        discard()
    }
}

@MainActor
public final class DataCopyController: ObservableObject {
    public enum Phase: Equatable {
        case idle, loading, loaded, failed
    }

    public typealias Transfer = @MainActor (URL) async throws -> CopyExportFile
    public let deps: MeDeps
    public let identity: MeIdentity
    public let page: UUID
    @Published public private(set) var phase = Phase.idle
    @Published public private(set) var rows: [PersonalCopy] = []
    @Published public private(set) var busy: String?
    @Published public private(set) var message: String?
    @Published public private(set) var document: CopyExportFile?
    private let transfer: Transfer
    private let isVisible: @MainActor () -> Bool
    private let requests = MeRequests()
    private var work: Task<Void, Never>?
    private var ticket = UUID()
    private var left = false

    public init(
        deps: MeDeps, identity: MeIdentity, page: UUID,
        isVisible: @escaping @MainActor () -> Bool, transfer: @escaping Transfer
    ) {
        self.deps = deps
        self.identity = identity
        self.page = page
        self.isVisible = isVisible
        self.transfer = transfer
    }

    public var gate: RetryAfterGate {
        deps.gates.copies
    }

    private var active: Bool {
        !left && identity.member && identity.request != nil && isVisible() && deps.env.isCurrent(identity)
            && deps.env.availableRoutes().contains(PersonalCopy.route)
    }

    public func load() {
        guard active, phase != .loading, busy == nil, document == nil else { return }
        guard !gate.active else {
            phase = .failed
            message = MeCodes.rateKey
            return
        }
        phase = .loading
        message = nil
        let attempt = UUID()
        ticket = attempt
        let probe = gate.probe()
        requests.send(deps.api, ApiCall(operationId: PersonalCopy.list), probe: probe,
                      expected: identity.request) { [weak self] result in
            guard let self, ticket == attempt else { return }
            guard active else { pause(); return }
            guard case let .success(data, _, _) = result,
                  let list = PersonalCopy.available(data, now: deps.env.displayNowMillis()) else {
                phase = .failed
                fail(result)
                return
            }
            rows = list
            phase = .loaded
        }
    }

    public func prune() {
        let now = deps.env.displayNowMillis()
        rows.removeAll { $0.expiresAt <= now }
    }

    public func download(_ row: PersonalCopy) {
        guard active, phase == .loaded, rows.contains(row), busy == nil, document == nil, !gate.active else { return }
        guard row.expiresAt > deps.env.displayNowMillis() else { unavailable(row); return }
        let attempt = UUID()
        ticket = attempt
        busy = row.id
        message = nil
        let request = CopyDownloadRequest(api: deps.api)
        requests.send(request, row.downloadCall(), probe: gate.probe(),
                      expected: identity.request) { [weak self] result in
            guard let self, ticket == attempt else { return }
            guard active else { pause(); return }
            let date = request.responseDate
            let now = date ?? deps.env.displayNowMillis()
            guard row.expiresAt > now else { unavailable(row); return }
            if case .failure(30701, _, _, _, _, _) = result {
                unavailable(row)
                return
            }
            guard case let .success(data, _, _) = result,
                  let url = row.signedLocation(data, now: now, httpDate: date != nil) else {
                fail(result)
                return
            }
            startTransfer(url, row: row, attempt: attempt)
        }
    }

    private func startTransfer(_ url: URL, row: PersonalCopy, attempt: UUID) {
        work = Task { @MainActor [weak self, transfer] in
            guard !Task.isCancelled, self?.ticket == attempt, self?.active == true else {
                if self?.ticket == attempt {
                    self?.pause()
                }
                return
            }
            let file = try? await transfer(url)
            guard let self, ticket == attempt, !Task.isCancelled else {
                file?.discard()
                return
            }
            work = nil
            busy = nil
            guard active else { file?.discard(); return }
            guard row.expiresAt > deps.env.displayNowMillis() else {
                file?.discard()
                unavailable(row)
                return
            }
            guard let file else { message = "data_copy.failed"; return }
            document = file
        }
    }

    private func unavailable(_ row: PersonalCopy) {
        busy = nil
        rows.removeAll { $0.id == row.id }
        message = "data_copy.unavailable"
    }

    private func fail(_ result: ApiResult) {
        busy = nil
        if case let .failure(42901, _, _, _, effect, _) = result {
            gate.start(effect.disableMillis ?? MeCodes.defaultRetryMillis)
            message = MeCodes.rateKey
        } else {
            message = "data_copy.failed"
        }
    }

    public func dismiss(_ id: UUID) {
        guard document?.id == id else { return }
        document?.discard()
        document = nil
    }

    public func pause() {
        ticket = UUID()
        requests.cancelAll()
        work?.cancel()
        work = nil
        busy = nil
        if phase == .loading {
            phase = .idle
        }
    }

    public func leave() {
        left = true
        pause()
        if let document {
            dismiss(document.id)
        }
        rows = []
        message = nil
        phase = .idle
    }
}
