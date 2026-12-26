import DesignSystem
import HomeCore
import Router
import SwiftUI

extension EnvironmentValues {
    /// 独立页面预览及组件测试没有网络宿主，照常使用原有内容。
    @Entry var placementHome: AppHome?
}

struct PlacementView: View {
    let destination: UUID
    let slot: PlacementSlot
    var reload = 0
    var fallback: AnyView?
    @Environment(\.placementHome) private var home

    var body: some View {
        if let home {
            PlacementHost(home: home, router: home.routing.router, config: home.config,
                          destination: destination, slot: slot, reload: reload, fallback: fallback)
        } else {
            fallback
        }
    }
}

private struct PlacementHost: View {
    @ObservedObject var home: AppHome
    @ObservedObject var router: Router
    @ObservedObject var config: AppConfig
    let destination: UUID
    let slot: PlacementSlot
    let reload: Int
    let fallback: AnyView?
    @Environment(\.scenePhase) private var phase
    @StateObject private var controller = PlacementController()

    private struct Visit: Equatable {
        let generation: UUID
        let destination: UUID
        let reload: Int
        let visible: Bool
    }

    var body: some View {
        let front = router.path.last ?? router.tabRoot
        let visit = Visit(generation: home.controller.id, destination: destination, reload: reload,
                          visible: phase == .active && front.id == destination && !front.readonly)
        VStack(spacing: 0) {
            if let page = controller.page, visit.visible, controller.belongs(to: visit.generation),
               !page.visible(at: controller.now).isEmpty {
                PlacementContent(home: home, controller: controller, page: page, now: controller.now)
                    .id(page.version)
            } else if let fallback {
                fallback
            } else {
                Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        .task(id: visit) {
            guard !Task.isCancelled else { return }
            if visit.visible {
                await controller.load(home: home, destination: destination, slot: slot)
            } else {
                controller.reset()
            }
        }
        .onChange(of: config.snapshotJson) { _ in controller.refresh(home) }
        .onReceive(home.productChanges) { _ in
            if controller.page?.kind == .products {
                controller.refresh(home)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            controller.refresh(home)
        }
        .onDisappear { controller.reset() }
    }
}

struct PlacementContent: View {
    let home: AppHome
    let controller: PlacementController
    let page: PlacementPage
    let now: Int64

    var items: [PlacementItem] {
        page.visible(at: now)
    }

    var body: some View {
        switch page.kind {
        case .services: services
        case .products: PlacementProducts(content: self)
        case .banner: PlacementBanner(content: self)
        }
    }

    func open(_ item: PlacementItem?) {
        controller.tap(item, in: page, home: home)
    }

    func visibility(_ item: PlacementItem) -> some View {
        PlacementVisibility {
            controller.exposure(item.id, in: page, home: home)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var services: some View {
        let entries = items.map { item in
            let title = item.title ?? ""
            return EntryGridItem(id: String(item.id), title: title, icon: .help,
                                 accessibilityIdentifier: "me.grid.remote.\(item.id)",
                                 spokenLabel: spoken(title, badge: item.badge(at: now)))
        }
        return EntryGrid(
            title: AppMeTexts().text("me.group.more"), items: entries, columns: 4, eager: true,
            contentInsets: EdgeInsets(top: CouliSpacing.s4, leading: CouliSpacing.s2,
                                      bottom: CouliSpacing.s2, trailing: CouliSpacing.s2),
            titleInset: CouliSpacing.s2, titleSpacing: CouliSpacing.s1,
            probeID: "me.grid.more", cellProbePrefix: "me.remote.cell", iconContent: { entry in
                guard let item = items.first(where: { String($0.id) == entry.id }) else { return AnyView(EmptyView()) }
                return AnyView(PlacementIcon(item: item)
                    .overlay(alignment: .topTrailing) { mark(item.badge(at: now)) }
                    .background(visibility(item)))
            }, onSelect: { entry in
                if let item = items.first(where: { String($0.id) == entry.id }) {
                    open(item)
                }
            }
        )
    }

    private func spoken(_ title: String, badge: PlacementItem.Badge?) -> String {
        switch badge {
        case .dot: title + PriceTerms.spokenPause + home.controller.text("placement.new")
        case let .text(text): title + PriceTerms.spokenPause + text
        case nil: title
        }
    }

    @ViewBuilder
    func mark(_ badge: PlacementItem.Badge?) -> some View {
        switch badge {
        case .dot:
            Circle().fill(CouliColor.statusErrorText)
                .frame(width: CouliSpacing.s2, height: CouliSpacing.s2)
                .offset(x: CouliSpacing.s1, y: -CouliSpacing.s1)
        case let .text(text):
            Text(verbatim: text).couliFont(.caption, weight: .couliSemibold)
                .fixedSize().foregroundColor(CouliColor.textInverse)
                .padding(.horizontal, CouliSpacing.s1)
                .background(CouliColor.statusErrorText, in: Capsule())
                .offset(x: CouliSpacing.s4, y: -CouliSpacing.s2)
        case nil: EmptyView()
        }
    }
}
