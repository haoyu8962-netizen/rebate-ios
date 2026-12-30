import ClientCore
import CouliNetwork
import Foundation
import Generated
import HomeCore
import Router
import WalletCore

@MainActor
final class PlacementController: ObservableObject {
    @Published private(set) var page: PlacementPage?
    @Published private(set) var now: Int64 = 0
    private var source: PlacementPage?
    private var loadID = UUID()
    private var owner: UUID?
    private var current: (() -> Bool)?
    private var timer: HomeTimerHandle?
    private var lifetime: RequestFlag?
    private var exposed = Set<Int>()
    private let dedupe: CardErrorDedupeBox

    init(dedupe: CardErrorDedupeBox = .shared) {
        self.dedupe = dedupe
    }

    func load(home: AppHome, destination: UUID, slot: PlacementSlot) async {
        let identity = home.controller.identity
        let generation = home.controller.id
        let stamp = begin(generation: generation)
        current = { [weak home] in
            guard let home else { return false }
            return Self.canRead(home, generation: generation, destination: destination, slot: slot)
        }
        guard current?() == true, let expected = identity.request, let port = home.port else {
            reset()
            return
        }
        let cache = slot == .me ? identity.lkgScope?.placement(slot) : nil
        if let cache, let data = home.storage.lkg.read(cache), source == nil {
            publish(PlacementPage.decode(data, slot: slot, version: home.appVersion, now: home.clock()), home)
        } else {
            refresh(home)
        }
        guard !home.gate.active, !Task.isCancelled else { return }
        let flag = RequestFlag()
        lifetime = flag
        let probe = home.gate.probe(extra: { flag.isValid && !Task.isCancelled })
        let call = HomeCall(anonymous: false, owner: expected, sendAllowed: probe.allowed)
        await withTaskCancellationHandler {
            await fetch(home, slot, stamp, port, call)
        } onCancel: {
            flag.invalidate()
        }
    }

    private static func canRead(_ home: AppHome, generation: UUID, destination: UUID, slot: PlacementSlot) -> Bool {
        guard home.controller.id == generation, home.sceneActive, home.environment.gate == .settled,
              !home.environment.switching, home.privacy.state.decision == .consented,
              !home.routing.mustShowForceUpdate else { return false }
        let identity = home.controller.identity
        let snapshot = home.identity.snapshot()
        guard identity.known, identity.level != .basic, snapshot.readable, snapshot.known,
              snapshot.request == identity.request, identity.env == home.environment.current.id else { return false }
        let router = home.routing.router
        let front = router.path.last ?? router.tabRoot
        return front.id == destination && front.route == slot.page && !front.readonly
    }

    private func fetch(_ home: AppHome, _ slot: PlacementSlot, _ stamp: UUID, _ port: HomeContractPort,
                       _ call: HomeCall) async {
        let cache = slot == .me ? home.controller.identity.lkgScope?.placement(slot) : nil
        let write = home.storage.lkg.ticket()
        let result = await port.getPage(pageKey: slot.rawValue, call: call)
        guard let data = accept(result, home, stamp, slot), !Task.isCancelled else { return }
        guard var decoded = PlacementPage.decode(data, slot: slot, version: home.appVersion, now: home.clock()) else {
            if let cache {
                try? home.storage.lkg.clearScope(cache)
            }
            publish(nil, home)
            return
        }
        if decoded.kind == .products {
            let response = await port.listSectionItems(
                pageKey: slot.rawValue,
                sectionId: slot.id,
                cursor: nil,
                call: call
            )
            guard let products = accept(response, home, stamp, slot), !Task.isCancelled else { return }
            guard let updated = decoded.withProducts(products, now: home.clock()) else {
                publish(nil, home)
                return
            }
            decoded = updated
        }
        if let cache {
            home.storage.lkg.write(cache, data, ticket: write)
        }
        publish(decoded, home)
    }

    private func begin(generation: UUID) -> UUID {
        lifetime?.invalidate()
        if generation != owner {
            reset()
            owner = generation
        }
        loadID = UUID()
        return loadID
    }

    private func accept(_ response: ApiResult, _ home: AppHome, _ stamp: UUID, _ slot: PlacementSlot) -> Data? {
        guard !Task.isCancelled, loadID == stamp, current?() == true else { return nil }
        switch response {
        case let .success(data?, _, _):
            return data
        case let .failure(code, _, _, _, effect, _):
            if code == 42901 {
                home.gate.start(effect.disableMillis ?? 5000)
            }
            if code == 10405 {
                home.update.onServerForced()
            }
            if code == 30701 {
                clearCachedPage(slot, home: home)
            }
        case .success(nil, _, _):
            clearCachedPage(slot, home: home)
        default: break
        }
        // LKG 只在请求过程中垫首屏，明确空页或本次请求失败都退回内置格子。
        publish(nil, home)
        return nil
    }

    private func clearCachedPage(_ slot: PlacementSlot, home: AppHome) {
        guard slot == .me, let key = home.controller.identity.lkgScope?.placement(slot) else { return }
        try? home.storage.lkg.clearScope(key)
    }

    func belongs(to generation: UUID) -> Bool {
        owner == generation && current?() == true
    }

    func reset() {
        lifetime?.invalidate()
        lifetime = nil
        timer?.cancel()
        timer = nil
        loadID = UUID()
        current = nil
        owner = nil
        source = nil
        page = nil
        exposed = []
    }

    private func publish(_ decoded: PlacementPage?, _ home: AppHome) {
        if source?.version != decoded?.version {
            exposed = []
        }
        source = decoded
        refresh(home)
    }

    func refresh(_ home: AppHome) {
        timer?.cancel()
        guard current?() == true else { return }
        now = home.clock()
        guard let source, source.active(at: now) else {
            page = nil
            return
        }
        let valid = source.projectingProducts(home.productFields).allowing { Self.request($0, home: home) != nil }
        page = valid
        for reason in valid.problems where dedupe.shouldSend(
            pageVersion: valid.version, sectionId: valid.slot.id, reason: reason
        ) {
            home.track(TrackerEvents.sduiCardError(
                page: valid.slot.page, type: valid.kind.rawValue, version: 1, pageVersion: valid.version,
                reason: reason, schemaVersion: "1", bridgeVersion: EventDiagnostics.unknown,
                configVersion: AppHome.configVersion(home.config), h5Release: EventDiagnostics.unknown
            ))
        }
        guard let next = valid.nextChange(after: now) else { return }
        timer = home.timers.after(min(next - now, 86400000)) { [weak self, weak home] in
            guard let home else { return }
            self?.refresh(home)
        }
    }

    func tap(_ item: PlacementItem?, in shown: PlacementPage, home: AppHome) {
        guard current?() == true, let page, page.active(at: home.clock()), page.version == shown.version,
              let target = (item == nil ? shown.more : item?.target),
              let request = Self.request(target, home: home) else { return }
        if let item {
            if let fields = item.product?.fields, home.productFields(fields) == nil {
                return
            }
            guard page.visible(at: home.clock()).contains(where: { $0.id == item.id && $0.target == target })
            else { return }
        } else if page.more != target {
            return
        }
        home.track(TrackerEvents.click(page: page.slot.page, spm: spm(page.slot, item?.id)))
        home.routing.router.open(request)
    }

    func exposure(_ index: Int, in shown: PlacementPage, home: AppHome) {
        guard current?() == true, let page, page.version == shown.version,
              page.visible(at: home.clock()).contains(where: { $0.id == index }),
              exposed.insert(index).inserted else { return }
        home.track(TrackerEvents.exposure(page: page.slot.page, spm: spm(page.slot, index)))
    }

    private func spm(_ slot: PlacementSlot, _ index: Int?) -> String {
        [slot.rawValue, slot.id, index.map(String.init) ?? "more"].joined(separator: ".")
    }

    /// home-schema.json 的 core_route 不属于可配置区域。ExternalPage 只允许在首页既有卡片等单独许可的位置。
    private static let fixed: Set<String> = [
        "OrderList", "OrderDetail", "FindOrder", "Wallet", "Earnings", "Ledger", "Withdraw", "WithdrawRecords",
        "PayoutAccount", "RealName", "Reverify", "ShareHub", "InviteShare", "Settings", "PrivacyCenter",
        "DeleteAccount", "DataCopy", "AuthManage", "Agreement", "LaborAgreement",
    ]

    static func request(_ target: RouteTarget, home: AppHome) -> RouteRequest? {
        guard !fixed.contains(target.route) else { return nil }
        return ConfiguredTarget.request(
            ["route": target.route, "params": (target.params ?? [:]).mapValues(\.anyValue)],
            routes: home.routing.router.routes, version: home.appVersion, targets: home.routing.allowedTargets
        )
    }
}
