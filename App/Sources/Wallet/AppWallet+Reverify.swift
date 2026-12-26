import CouliNetwork
import DesignSystem
import Foundation
import Me
import MeCore
import Router
import SwiftUI
import WalletCore

@MainActor
final class AppReverifySession: ObservableObject {
    let gate = RetryAfterGate()
    @Published var controllers: [UUID: ReverifyController] = [:]

    func remove(_ id: UUID) {
        controllers.removeValue(forKey: id)?.leave()
    }

    func reset() {
        gate.reset()
        for item in controllers.values {
            item.leave()
        }
        controllers.removeAll()
    }
}

extension AppWallet {
    var offersReverification: Bool {
        guard let minimum = router.routes[Reverification.route]?.sinceIOS else { return false }
        let version = AppRouting.appVersion.split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        return AppMe.versionAtLeast(version, minimum)
    }

    func makeReverifyWatch(_ entry: WalletPageEntry) -> WalletReverifyWatch? {
        guard offersReverification else { return nil }
        return WalletReverifyWatch(entry.controller)
    }

    func canStartReverification(_ trigger: WalletReverifyWatch.Trigger, page: UUID) -> Bool {
        guard offersReverification, isVisible(page), router.path.last?.readonly == false,
              trigger.owner.account != nil, trigger.owner.request != nil, isCurrent(trigger.owner),
              pages[page]?.verification?.trigger == trigger else { return false }
        return trigger.manual || deletionScopeNow() == DeletionScope.full
    }

    func startReverification(_ trigger: WalletReverifyWatch.Trigger, page: UUID) {
        guard canStartReverification(trigger, page: page), !trigger.manual, let ownership = trigger.owner.request,
              let watch = pages[page]?.verification else { return }
        let decision = router.open(RouteRequest(route: Reverification.route, from: .inApp))
        guard decision.kind == .open, let destination = router.path.last,
              destination.route == Reverification.route, !destination.readonly else { return }
        let id = destination.id
        let context = ReverifyController.Context(
            owner: ownership,
            current: { [weak self] in
                guard let self, isCurrent(trigger.owner), router.path.last?.id == id else { return false }
                return deletionScopeNow() == DeletionScope.full && offersReverification
            },
            passed: { [weak self, weak watch] in
                guard let self, router.path.last?.id == id else { return }
                watch?.completed(trigger)
                router.close(destination)
            },
            contact: { [weak self] in self?.contactService(from: Reverification.route) }
        )
        let session = reverification
        session.controllers[id] = ReverifyController(
            api: client, context: context, gate: session.gate, authorization: AppReverifyAuthorization()
        )
        lifetimes.register(destination) { [weak session] in session?.remove(id) }
    }
}

struct AppReverifyRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var wallet: AppWallet

    var body: some View {
        ReverifyContent(session: wallet.reverification, page: destination.id) {
            wallet.router.close(destination)
        }
    }
}

private struct ReverifyContent: View {
    @ObservedObject var session: AppReverifySession
    let page: UUID
    let back: @MainActor () -> Void

    var body: some View {
        if let controller = session.controllers[page] {
            ReverifyScreen(controller: controller, texts: AppMeTexts())
        } else {
            // 没有由来源页登记的本次挑战，或账号已切换。不能仅靠路由名称启动身份核实。
            Color.clear.task { back() }
        }
    }
}

extension WalletPageEntry {
    @ViewBuilder
    func presented(on page: UUID) -> some View {
        if let verification {
            WalletReverifyOrigin(watch: verification, page: page, entry: self)
        } else {
            screen()
        }
    }
}

/// 规则返回 10010 时由用户点击。提交返回 10010 时仅在原页面仍在前台才直接打开。
struct WalletReverifyOrigin: View {
    @ObservedObject var watch: WalletReverifyWatch
    let page: UUID
    let entry: WalletPageEntry
    @EnvironmentObject private var wallet: AppWallet
    @State private var manual: ReverifyController?
    @State private var contactAfterDismiss: WalletReverifyWatch.Trigger?

    var body: some View {
        entry.screen()
            .environment(
                \.resolvedNotice,
                watch.resolvedID.map { ResolvedNotice(key: Reverification.errorKey, id: $0) }
            )
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let trigger = watch.trigger {
                    CouliButton(AppMeTexts().text("reverify.title"), kind: .secondary, fillsWidth: true) {
                        open(trigger)
                    }
                    .accessibilityIdentifier("reverify.open")
                    .padding(CouliSpacing.s3)
                    .background(CouliColor.backgroundSurface)
                }
            }
            .onChange(of: watch.trigger) { value in
                guard let value else { dismiss(); return }
                if value.noticeID != nil {
                    open(value)
                }
            }
            .sheet(isPresented: Binding(get: { manual != nil }, set: {
                if !$0 {
                    dismiss()
                }
            }),
            onDismiss: resumeContact) {
                if let manual {
                    NavigationStack {
                        ReverifyScreen(controller: manual, texts: AppMeTexts())
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button(AppMeTexts().text("wallet.back")) { dismiss() }
                                }
                            }
                    }
                }
            }
    }

    private func open(_ trigger: WalletReverifyWatch.Trigger) {
        guard wallet.canStartReverification(trigger, page: page), let request = trigger.owner.request else { return }
        guard trigger.manual else { wallet.startReverification(trigger, page: page); return }
        // 封禁、强更或受限会话只能看人工说明，不能请求自助接口，也不修改强更白名单。
        let context = ReverifyController.Context(
            owner: request, current: { [weak wallet] in wallet?.canStartReverification(trigger, page: page) == true },
            passed: {}, contact: {
                contactAfterDismiss = trigger
                dismiss()
            }
        )
        manual = ReverifyController(api: wallet.client, context: context, gate: wallet.reverification.gate,
                                    authorization: nil, manualOnly: true)
    }

    private func dismiss() {
        manual?.leave()
        manual = nil
    }

    private func resumeContact() {
        defer { contactAfterDismiss = nil }
        guard let trigger = contactAfterDismiss, wallet.canStartReverification(trigger, page: page) else { return }
        wallet.contactService()
    }
}
