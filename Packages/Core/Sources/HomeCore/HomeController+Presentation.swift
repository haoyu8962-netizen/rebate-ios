import ClientCore
import Foundation
import Generated

/// 每次实际换页独立记录。重新布局、动态字号、覆盖层切换与空页续取不能重复计数。
struct HomePresentation {
    var mounted = false
    var reported = false
    var reportedMissing: Set<String> = []
    var renderedSections: Set<String> = []
    var suppliedProducts: Set<String> = []
    var warming: [String: Task<Void, Never>] = [:]

    mutating func cancelImages() {
        for task in warming.values {
            task.cancel()
        }
        warming.removeAll()
    }
}

extension HomeController {
    /// 由真实页面出现和渲染票据变化驱动。后台拉取成功、仅写缓存都不算页面展示。
    public func presented(_ render: HomeRenderTicket) {
        guard accepts(render), page != nil else { return }
        presentation.mounted = true
        reportPresentedPage()
    }

    func reportPresentedPage() {
        guard presentation.mounted, lifetime.valid, !preview, identity.level != .basic,
              deps.signals.visible, deps.identityCheck() == .current, let page, page.key == "home" else { return }
        prefetchFirstScreen()
        if !presentation.reported {
            presentation.reported = true
            // 现行 page_view 无扩展字段。page_version 只传给契约声明了这个字段的 sdui_card_error。
            deps.track(TrackerEvents.pageView(page: "Home"))
        }
        guard page.published else { return }
        presentation.renderedSections.formUnion(state.sections.map(\.id))
        let visible = presentation.renderedSections
        let core: Set = ["banner", "icon_grid", "product_scroll", "activity_entry"]
        let now = deps.clock()
        var missing = page.dropped.filter { core.contains($0.type) && !$0.id.isEmpty && !visible.contains($0.id) }
        for section in page.sections where core.contains(section.type) && !visible.contains(section.id) {
            guard section.active(at: now), missingContent(section) else { continue }
            missing.append(HomeDrop(
                id: section.id,
                type: section.type,
                version: section.version,
                reason: "block_missing"
            ))
        }
        let unseen = missing.compactMap { item -> HomeDrop? in
            guard presentation.reportedMissing.insert(item.id).inserted else { return nil }
            return HomeDrop(id: item.id, type: item.type, version: item.version, reason: "block_missing")
        }
        reportErrors(unseen, version: page.version)
    }

    /// 只处理首屏附近已通过展示过滤的图片。限制候选卡数、单卡条数和全页数量，不预取整个物料流。
    private func prefetchFirstScreen() {
        guard let loader = deps.images as? any HomeImagePrefetching else { return }
        for section in state.sections.prefix(3) {
            let role: HomeImageRole = switch section.type {
            case "banner": .banner
            case "icon_grid": .icon
            default: .card
            }
            for item in section.items.prefix(role == .icon ? 4 : 2) {
                guard presentation.warming.count < 6 else { return }
                guard !item.imageFailed, let raw = HomeValue.https(item.image), presentation.warming[raw] == nil else {
                    continue
                }
                presentation.warming[raw] = Task {
                    guard !Task.isCancelled else { return }
                    await loader.prefetch(raw, role: role)
                }
            }
        }
    }

    /// 自然为空、活动过期、网络异常和正在按游标补齐都不是配置缺失。
    private func missingContent(_ section: HomeSection) -> Bool {
        if section.source == "static" {
            return section.declaredItems > 0 && section.items.isEmpty
        }
        let id = section.id
        return presentation.suppliedProducts.contains(id) && !loadingSections.contains(id) &&
            !pendingSections.contains(id) && continuationCursors[id] == nil && state.sectionErrors[id] == nil
    }

    func reportErrors(_ errors: [HomeDrop], version: Int) {
        guard !preview, identity.level != .basic else { return }
        for drop in errors where deps.dedupe.shouldSend(pageVersion: version, sectionId: drop.id, reason: drop.reason) {
            deps.track(TrackerEvents.sduiCardError(
                page: "Home", type: drop.type, version: drop.version, pageVersion: version, reason: drop.reason,
                schemaVersion: drop.version.map(String.init) ?? EventDiagnostics.unknown,
                bridgeVersion: EventDiagnostics.unknown, configVersion: deps.configVersion(),
                h5Release: EventDiagnostics.unknown
            ))
        }
    }
}
