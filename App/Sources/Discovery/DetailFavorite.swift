import CouliNetwork
import DesignSystem
import Foundation
import Privacy
import ProductSearch
import Router
import SwiftUI

/// 一次待登录的收藏只属于原商品页。在原页面仍在、身份确认且没有绑定暂缓时才消费。
@MainActor
final class DetailFavorite: ObservableObject {
    private static let action = "favorite_product"
    private enum PendingStep { case consent, login }
    @Published private(set) var busy = false
    let target: FavoriteTarget
    let updates: FavoriteUpdates
    let privacy: PrivacyController
    let router: Router
    private let origin: UUID
    private let beganInBasicMode: Bool
    private let canWrite: @MainActor () -> Bool
    private let client: ApiClient
    private let readable: @MainActor () -> Bool
    private let notify: (String) -> Void
    private let initialOwner: RequestOwnership?
    private let initialRevision: UInt64
    private var step: PendingStep?
    private var left = false
    private var task: Task<Void, Never>?
    private struct Attempt {
        let owner: RequestOwnership
        let save: Bool
        let key: String
    }

    private var retry: Attempt?

    init(target: FavoriteTarget, origin: UUID, client: ApiClient, privacy: PrivacyController, router: Router,
         updates: FavoriteUpdates, readable: @escaping @MainActor () -> Bool,
         canWrite: @escaping @MainActor () -> Bool, notify: @escaping (String) -> Void) {
        self.target = target
        self.origin = origin
        beganInBasicMode = privacy.state.decision == .basicMode
        self.canWrite = canWrite
        self.client = client
        self.privacy = privacy
        self.router = router
        self.updates = updates
        self.readable = readable
        self.notify = notify
        initialRevision = updates.revision
        initialOwner = privacy.state.decision == .consented && readable()
            ? client.currentOwnership(credentialsReadable: true) : nil
    }

    static func available(_ router: Router) -> Bool {
        guard let since = router.routes[DiscoveryFeed.favorites]?.sinceIOS else { return false }
        let plain = AppRouting.appVersion.split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        return AppMe.versionAtLeast(plain, since)
    }

    /// F-PROD-12：基本模式的详情也标为只读。点击收藏只能先补同意，其他只读来源不提供入口。
    static func canOffer(on destination: RouteDestination, basic: Bool) -> Bool {
        destination.route == AppSearchRoutes.productDetail && (!destination.readonly || basic)
    }

    private var onTop: Bool {
        guard !left, let page = router.path.last, page.id == origin else { return false }
        return Self.canOffer(on: page, basic: beganInBasicMode) && Self.available(router)
    }

    private var snapshot: IdentitySnapshot? {
        guard privacy.state.decision == .consented, readable() else { return nil }
        let state = client.identitySnapshot(credentialsReadable: true)
        return state.known ? state : nil
    }

    private var loggedInOwner: RequestOwnership? {
        guard let state = snapshot, state.member, state.account != nil,
              client.isolatedSessionScope == "full" else { return nil }
        return state.request
    }

    func saved(_ card: [String: Any]) -> Bool {
        guard let owner = loggedInOwner else { return false }
        let raw = card["favorited"] as? NSNumber
        let flag = raw.flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil }
        if let current = updates.saved(target, since: flag == nil ? 0 : initialRevision, expected: owner) {
            return current
        }
        return initialOwner == owner && flag == true
    }

    func toggle(_ card: [String: Any]) {
        guard onTop, !busy, target == FavoriteTarget(card: card), !updates.writeGate.active,
              card["availability"] as? String != "off_shelf" else { return }
        if privacy.state.decision == .basicMode {
            guard remember(.consent) else { return }
            privacy.requestFullFunction()
        } else if let owner = loggedInOwner {
            send(save: !saved(card), owner: owner)
        } else if snapshot?.member == false {
            askLogin()
        } else {
            notify("favorite.failed")
        }
    }

    private func remember(_ next: PendingStep) -> Bool {
        var params = target.fields
        params["origin"] = origin.uuidString
        guard router.registerAction(Self.action, params: params) else {
            notify("favorite.failed")
            return false
        }
        step = next
        return true
    }

    private func askLogin() {
        guard remember(.login) else { return }
        router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
        if router.path.last?.route != RoutePolicy.login {
            clear()
        }
    }

    private var matchingPending: Bool {
        guard let params = router.pendingAction(Self.action) else { return false }
        return params["origin"] as? String == origin.uuidString && FavoriteTarget(card: params) == target
    }

    func resume() {
        guard onTop, !busy, !router.pendingHeld, let step else { return }
        guard matchingPending else {
            self.step = nil
            return
        }
        guard privacy.state.decision == .consented else {
            if !privacy.state.mustPrompt {
                clear()
            }
            return
        }
        if let owner = loggedInOwner {
            clear()
            send(save: true, owner: owner)
        } else if step == .consent, snapshot?.member == false {
            askLogin()
        } else {
            clear()
        }
    }

    private func clear() {
        if matchingPending {
            router.clearAction(Self.action)
        }
        step = nil
    }

    func leave() {
        left = true
        task?.cancel()
        task = nil
        clear()
    }

    private func send(save: Bool, owner: RequestOwnership) {
        guard onTop, !busy, !updates.writeGate.active else { return }
        // 从基本模式进入时，必须等同意、登录和版本检查都通过，才可在原页提交。
        guard canWrite() else {
            notify("favorite.failed")
            return
        }
        updates.reset(ifDifferent: owner)
        let key = retry.flatMap { $0.owner == owner && $0.save == save ? $0.key : nil } ?? UUID().uuidString
            .lowercased()
        retry = Attempt(owner: owner, save: save, key: key)
        let call = target.call(save: save, idempotencyKey: key)
        busy = true
        task = Task { @MainActor [weak self, client, updates] in
            let result = await client.send(call, isValid: { !Task.isCancelled },
                                           sendAllowed: updates.writeGate.sendAllowed, expected: owner)
            guard let self, !left, !Task.isCancelled else { return }
            busy = false
            task = nil
            guard loggedInOwner == owner else { return }
            let key = settle(result, save: save, owner: owner)
            if onTop {
                notify(key)
            }
        }
    }

    private func settle(_ result: ApiResult, save: Bool, owner: RequestOwnership) -> String {
        switch result {
        case let .success(data, _, _) where !save || target.matches(data):
            retry = nil
            updates.record([target], saved: save, expected: owner)
            return save ? "favorite.added" : "favorite.removed"
        case let .failure(code, _, data, _, effect, _):
            if code == 42901 {
                updates.writeGate.start(effect.disableMillis ?? 5000)
            }
            if code == 20001, let data, let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               fields["reason"] as? String == "favorites_full" {
                retry = nil
                return "error.20001.favorites_full"
            }
            if code < 50000 {
                retry = nil
            }
            return effect.textKey ?? "favorite.failed"
        default:
            return "favorite.failed"
        }
    }
}

struct DetailFavoriteEntry: View {
    @ObservedObject var action: DetailFavorite
    let card: [String: Any]
    @ObservedObject var updates: FavoriteUpdates
    @ObservedObject var gate: RetryAfterGate
    @EnvironmentObject private var login: AppLogin
    @Environment(\.scenePhase) private var scene

    var body: some View {
        let saved = action.saved(card)
        let title = DiscoveryTexts.text(saved ? "favorite.added" : "favorite.add")
        Button {
            guard scene == .active else { return }
            action.toggle(card)
        } label: {
            VStack(spacing: CouliSpacing.s1) {
                if action.busy {
                    ProgressView().frame(width: CouliSpacing.s6, height: CouliSpacing.s6)
                } else {
                    CouliIconView(.heart, size: CouliSpacing.s6)
                        .symbolVariant(saved ? .fill : .none)
                        .foregroundColor(saved ? CouliColor.brandEmphasis : CouliColor.textPrimary)
                }
                Text(verbatim: title)
                    .couliFont(.caption)
                    .foregroundColor(saved ? CouliColor.brandEmphasis : CouliColor.textSecondary)
                    .fixedSize()
            }
            .frame(minWidth: CouliSpacing.s12, minHeight: CouliSpacing.s12)
            .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
        .disabled(action.busy || gate.blocked)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(saved ? .isSelected : [])
        .accessibilityIdentifier("product.favorite")
        .onAppear { resume() }
        .onChange(of: login.sessionVersion) { _ in resume() }
        .onChange(of: scene) { _ in resume() }
        .onReceive(action.router.pendingHoldReleased) { _ in resume() }
        .onReceive(action.privacy.$state) { _ in resume() }
        .onReceive(action.router.$path) { _ in resume() }
    }

    private func resume() {
        Task { @MainActor in
            if scene == .active {
                action.resume()
            }
        }
    }
}

extension DetailFavorite {
    func entry(_ card: [String: Any]) -> AnyView? {
        guard target == FavoriteTarget(card: card), card["availability"] as? String != "off_shelf" else { return nil }
        return AnyView(DetailFavoriteEntry(action: self, card: card, updates: updates, gate: updates.writeGate))
    }
}
