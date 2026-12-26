import ClientCore
import CouliNetwork
import Foundation
import Generated

extension HomeController {
    func display(_ page: HomePage, source: HomeSource, cold: Bool) {
        self.page = page
        candidate = nil
        popupReady = false
        state.popup = nil
        sectionItems = [:]
        apiNotices = [:]
        feeds = [:]
        pendingSections = []
        loadingSections = []
        continuationCounts = [:]
        continuationCursors = [:]
        failedImages = []
        noticeTimer?.cancel()
        state.render = HomeRenderTicket(controller: id, generation: state.render.generation + 1)
        state.source = source
        state.pageVersion = page.version
        state.loadFailed = nil
        state.sectionErrors = [:]
        state.dropped = page.dropped
        if !preview, identity.level != .basic {
            for drop in page.dropped where deps.dedupe.shouldSend(
                pageVersion: page.version,
                sectionId: drop.id,
                reason: drop.reason
            ) {
                // 诊断字段（03 §4.7）：schema_version 取卡片自带 version，正是缺它而失败时填 unknown；首页是原生页，没有桥与 H5
                deps.track(TrackerEvents.sduiCardError(
                    page: "Home", type: drop.type, version: drop.version, pageVersion: page.version,
                    reason: drop.reason,
                    schemaVersion: drop.version.map(String.init) ?? EventDiagnostics.unknown,
                    bridgeVersion: EventDiagnostics.unknown, configVersion: deps.configVersion(),
                    h5Release: EventDiagnostics.unknown
                ))
            }
        }
        rebuild()
        for section in page.sections {
            if section
                .source == "api" || (["product_pool", "union_material"].contains(section.source) && deps.port != nil) {
                loadSection(section.id)
            }
        }
        if cold, !coldStartShown, identity.level != .basic,
           let popup = page.sections.first(where: { $0.type == "popup" }) {
            preparePopup(popup)
        }
    }

    func rebuild() {
        guard lifetime.valid, let page else { return }
        let closed = memoryClosed.union(preview || identity.level == .basic ? [] : deps.prefs.closedKeys())
        let now = deps.clock()
        var transitions = page.sections.compactMap { $0.nextExpiry(at: now) }
        updatePopupSchedule(now: now, transitions: &transitions)
        var sections: [HomeSectionUi] = []
        for section in page.sections where section.type != "popup" && section.active(at: now) {
            var output = HomeSectionUi(id: section.id, type: section.type, title: section.title)
            output.columns = section.columns
            output.heightRatio = section.ratio
            output.autoplayMillis = section
                .autoplay
            output.more = section.more.map { tap($0, section: section.id, slot: 0) }
            output.autoplay = section.autoplay > 0 && deps.signals.visible && !deps.signals.screenReader
            if section.type == "notice_bar" {
                let notices = section.source == "api" ? apiNotices[section.id, default: []] : section.notices
                for notice in notices {
                    if notice.start > now {
                        transitions.append(notice.start)
                    }
                    if let end = notice.end, end > now {
                        transitions.append(end)
                    }
                }
                output.items = notices.enumerated().compactMap { index, notice in
                    guard notice.visible(section: section.id, closed: closed, now: now) else { return nil }
                    return noticeUi(notice, section: section, slot: index + 1)
                }
            } else {
                let items = section.source == "static" ? section.items : sectionItems[section.id, default: []]
                // 文字徽标到期（expire_at）与公告起止同一个 now、同一个计时：到点重建，只隐藏徽标、保留条目
                output.items = visibleItems(items, section: section, now: now, transitions: &transitions)
            }
            output.feed = feeds[section.id]
            if !output.items.isEmpty || output.feed?.failure != nil || output.feed?
                .loading == true {
                sections.append(output)
            }
        }
        // 信息流置底；普通卡保持服务端相对顺序，商品顺序完全不改。
        state.sections = sections.filter { $0.type != "feed_infinite" } + sections.filter { $0.type == "feed_infinite" }
        noticeTimer?.cancel()
        if let next = transitions.min() {
            let render = state.render
            noticeTimer = deps.timers.after(next - now) { [weak self] in
                guard let self, accepts(render) else { return }
                rebuild()
            }
        }
    }

    private func visibleItems(_ items: [HomeItem], section: HomeSection, now: Int64,
                              transitions: inout [Int64]) -> [HomeItemUi] {
        items.enumerated().compactMap { index, item in
            guard item.schedule.contains(now) else { return nil }
            if let expiry = item.schedule.end {
                transitions.append(expiry)
            }
            if let expiry = item.badge?.pendingExpiry(after: now) {
                transitions.append(expiry)
            }
            return itemUi(item, section: section, slot: index + 1, now: now)
        }
    }

    func tap(_ target: RouteTarget, section: String, slot: Int) -> HomeTap {
        // 旧版包内及缓存活动可能还指向找回订单。只处理首页主动入口，不拦历史深链。
        HomeTap(render: state.render, sectionId: section, slot: slot, target: target.homeDestination)
    }

    func itemUi(_ item: HomeItem, section: HomeSection, slot: Int, now: Int64) -> HomeItemUi? {
        let imageTicket = item.image
            .map { _ in HomeImageTicket(render: state.render, sectionId: section.id, slot: slot) }
        let failed = imageTicket.map { failedImages.contains($0) } ?? false
        var output = HomeItemUi(id: String(slot), title: item.title, subtitle: item.subtitle, image: item.image,
                                spokenName: item.alt ?? item.title ?? deps.text("home.image.entry", [:]))
        if item.action?.route == "FindOrder" {
            output.title = text("home.order.help")
            output.subtitle = nil
            output.spokenName = text("home.order.help")
        }
        output.adLabel = HomeAdLabel.of(sectionLabel: section.adLabel, itemLabel: item.adLabel)
        output.badge = item.badge?.shownText(at: now)
        if let original = item.product {
            guard let product = original.projecting(deps.productFields) else { return nil }
            output.product = product
        }
        output.imageTicket = imageTicket
        output
            .imageFailed = failed
        if !failed || section.type != "banner" {
            output.tap = item.action.map { tap($0, section: section.id, slot: slot) }
        }
        return output
    }

    func noticeUi(_ notice: HomeNotice, section: HomeSection, slot: Int) -> HomeItemUi {
        let title = notice.target?.route == "FindOrder" ? text("home.order.help") : notice.text
        var output = HomeItemUi(
            id: HomeRowKey.make("item", [notice.id, String(slot)]),
            title: title,
            spokenName: title
        )
        output.adLabel = HomeAdLabel.of(sectionLabel: section.adLabel, itemLabel: notice.adLabel)
        output.tap = notice.target.map { tap($0, section: section.id, slot: slot) }
        if notice.closable {
            output.close = HomeNoticeClose(render: state.render, sectionId: section.id, itemId: notice.id,
                                           contentVersion: notice.version,
                                           persistence: !preview && identity.level != .basic, write: prefsTicket)
        }
        return output
    }

    public func open(_ tap: HomeTap) {
        guard deps.identityCheck() == .current, accepts(tap.render),
              let section = page?.sections.first(where: { $0.id == tap.sectionId }),
              section.canOpen(slot: tap.slot, now: deps.clock()) else { return }
        // SwiftUI 可能尚未移除上一帧。不能让已收起的商品在新状态下仍靠旧点击进入详情。
        if tap.target.route == "ProductDetail", sectionItems[tap.sectionId] != nil {
            guard state.sections.first(where: { $0.id == tap.sectionId })?.items.contains(where: {
                $0.product != nil && $0.tap == tap
            }) == true else { return }
        }
        let image = HomeImageTicket(render: tap.render, sectionId: tap.sectionId, slot: tap.slot)
        if section.type == "banner", failedImages.contains(image) {
            return
        }
        userInteracted = true
        deps.open(tap)
    }

    public func closeNotice(_ close: HomeNoticeClose) {
        guard close.render.controller == id else { return }
        let key = NoticeFilter.closeKey(
            sectionId: close.sectionId,
            itemId: close.itemId,
            contentVersion: close.contentVersion
        )
        // 设备级关闭记录允许身份作废后的原回调；撤回清理通过票据边界拒绝落盘。
        if close.persistence {
            _ = deps.prefs.recordClosed(key, ticket: close.write, at: deps.clock())
        }
        if accepts(close.render) {
            memoryClosed.insert(key)
            rebuild()
        }
    }

    public func imageLoaded(_ ticket: HomeImageTicket, ok: Bool) {
        afterIdentity(slot: "image.\(ticket.render.generation).\(ticket.sectionId).\(ticket.slot)") { [weak self] in
            guard let self, accepts(ticket.render) else { return }
            let changed = ok ? failedImages.remove(ticket) != nil : failedImages.insert(ticket).inserted
            if changed {
                rebuild()
            }
        }
    }

    public func refreshProducts(_ key: String?) {
        guard lifetime.valid, !preview, deps.identityCheck() == .current,
              sectionItems.values.contains(where: { group in
                  group.contains { $0.product != nil && (key == nil || $0.product?.productKey == key) }
              }) else { return }
        rebuild()
        fillEmptyFeed()
    }

    func signalsChanged() {
        guard lifetime.valid else { return }
        rebuild()
        fillEmptyFeed()
        reconsiderPopup()
    }
}
