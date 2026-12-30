import CouliNetwork
import Foundation
import Router

extension HomeController {
    func loadSection(_ id: String) {
        guard lifetime.valid, let section = page?.sections.first(where: { $0.id == id }),
              section.active(at: deps.clock()), !loadingSections.contains(id) else { return }
        guard section.source == "api" || deps.port != nil else { return }
        let render = state.render
        let pageKey = page?.key ?? "home"
        if deps.gate.active {
            pendingSections.insert(id)
            gateChanged(true)
            return
        }
        pendingSections.remove(id)
        loadingSections.insert(id)
        let cursor = continuationCursors[id] ?? feeds[id]?.ticket.cursor
        if section.type == "feed_infinite" {
            feeds[id] = HomeFeedUi(ticket: HomeFeedTicket(render: render, sectionId: id, cursor: cursor), loading: true)
        }
        rebuild()
        let probe = probe()
        let call = call(probe)
        tasks.begin()
        Task { [self] in
            let result: ApiResult = if section.source == "api" {
                await deps.articles.send(
                    ApiCall(operationId: "listArticles", query: "category=notice", forceUpdateByCaller: true),
                    isValid: { [lifetime] in lifetime.valid },
                    sendAllowed: probe.allowed,
                    expected: identity.request
                )
            } else if let port = deps.port {
                await port.listSectionItems(pageKey: pageKey, sectionId: id, cursor: cursor, call: call)
            } else {
                .localReject(reason: LocalRejectReason.invalidCall)
            }
            defer { tasks.end() }
            afterIdentity(slot: "section.\(render.generation).\(id)") { [weak self] in
                self?.settleSection(result, section: section, render: render, cursor: cursor, probe: probe)
            }
        }
    }

    func settleSection(
        _ result: ApiResult,
        section: HomeSection,
        render: HomeRenderTicket,
        cursor: String?,
        probe: SendProbe
    ) {
        let id = section.id
        var continueSection = false
        guard lifetime.valid else { return }
        // 同会话旧渲染的 42901 也限制后续发送；失效控制器在上一道已拒绝。
        effects(result)
        guard accepts(render) else { return }
        loadingSections.remove(id)
        guard section.active(at: deps.clock()) else {
            rebuild()
            return
        }
        if case let .success(data?, _, _) = result,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let items = json["items"] as? [Any] {
            state.sectionErrors.removeValue(forKey: id)
            if section.source == "api" {
                apiNotices[id] = items.compactMap { ($0 as? [String: Any])?["notice"] }.compactMap(HomeJson.notice)
            } else {
                if !items.isEmpty {
                    presentation.suppliedProducts.insert(id)
                }
                let mapped = items.compactMap(Self.productItem)
                sectionItems[id] = (cursor == nil ? [] : sectionItems[id, default: []]) + mapped
                let next = HomeValue.text(json["next_cursor"])
                if section.type == "feed_infinite" {
                    feeds[id] = HomeFeedUi(ticket: HomeFeedTicket(render: render, sectionId: id, cursor: next),
                                           exhausted: next == nil || next == cursor)
                }
                // D4：只在这张卡还没有任何商品时续取，最多 3 次；已有商品后商品池不再翻页（D6），信息流等触底。
                if !hasVisibleProduct(id), let next, next != cursor,
                   continuationCounts[id, default: 0] < Self.maxEmptyContinuations {
                    continuationCounts[id, default: 0] += 1
                    continuationCursors[id] = next
                    continueSection = true
                } else {
                    continuationCursors[id] = nil
                }
            }
        } else {
            failSection(section, result: result, render: render, cursor: cursor, localGate: probe.gated(result))
        }
        rebuild()
        if continueSection {
            loadSection(id)
        } else {
            reportPresentedPage()
        }
    }

    private func failSection(_ section: HomeSection, result: ApiResult, render: HomeRenderTicket,
                             cursor: String?, localGate: Bool) {
        let id = section.id
        let error = failure(result)
        state.sectionErrors[id] = error
        if section.type == "feed_infinite" {
            feeds[id] = HomeFeedUi(ticket: HomeFeedTicket(render: render, sectionId: id, cursor: cursor),
                                   failure: localGate ? nil : error)
            if localGate {
                pendingSections.insert(id)
            }
        } else if localGate || error.code == 42901 {
            pendingSections.insert(id)
        }
    }

    /// D4 空页续取的上限（D10-607）。
    static let maxEmptyContinuations = 3

    private func hasVisibleProduct(_ id: String) -> Bool {
        sectionItems[id, default: []].contains { $0.product?.projecting(deps.productFields) != nil }
    }

    /// 刚收起末件商品时没有可触底的视图。只为仍在前台、确有后页的流补一次，沿用 D4 上限。
    func fillEmptyFeed() {
        guard deps.signals.visible, lifetime.valid, !preview, deps.identityCheck() == .current else { return }
        for (id, feed) in feeds where !feed.exhausted && !feed.loading && feed.failure == nil {
            guard !loadingSections.contains(id), !pendingSections.contains(id),
                  let cursor = feed.ticket.cursor, !sectionItems[id, default: []].isEmpty,
                  !state.sections.contains(where: { $0.id == id }),
                  continuationCounts[id, default: 0] < Self.maxEmptyContinuations else { continue }
            continuationCounts[id, default: 0] += 1
            continuationCursors[id] = cursor
            loadSection(id)
        }
    }

    static func productItem(_ raw: Any) -> HomeItem? {
        guard let json = raw as? [String: Any], let key = HomeValue.text(json["product_key"]),
              let platform = HomeValue.text(json["platform"]), ["taobao", "jd", "pdd"].contains(platform),
              let title = HomeValue.text(json["title"]), let fields = JSONValue.object(from: json) else { return nil }
        var params: [String: JSONValue] = ["platform": .string(platform), "product_key": .string(key)]
        if let ref = json["item_ref"] as? String {
            params["item_ref"] = .string(ref)
        }
        // 金额保留 JSON 整数分；展示交给 DesignSystem 的 ProductCardMapper，不按返利额筛选。
        return HomeItem(title: title, image: HomeValue.https(json["image"]), adLabel: json["ad_label"] as? String,
                        action: RouteTarget(route: "ProductDetail", params: params), product: HomeProductUi(
                            productKey: key,
                            fields: fields
                        ))
    }

    public func loadMore(_ ticket: HomeFeedTicket) {
        guard accepts(ticket.render), let feed = feeds[ticket.sectionId], feed.ticket == ticket,
              !feed.loading, !feed.exhausted, feed.failure == nil else { return }
        loadSection(ticket.sectionId)
    }

    public func retryFeed(_ ticket: HomeFeedTicket) {
        guard accepts(ticket.render), let feed = feeds[ticket.sectionId], feed.ticket == ticket,
              !feed.loading, feed.failure != nil, !deps.gate.active else { return }
        loadSection(ticket.sectionId)
    }

    func gateChanged(_ blocked: Bool) {
        guard lifetime.valid else { return }
        state.refreshDisabled = blocked && deps.gate.active
        gateTimer?.cancel()
        if state.refreshDisabled {
            gateTimer = deps.timers.after(max(1, deps.gate.remainingMillis)) { [weak self] in
                guard let self else { return }
                gateChanged(deps.gate.active)
            }
        }
        let enabled = !state.refreshDisabled
        state.loadFailed?.retryEnabled = enabled
        for id in Array(feeds.keys) {
            feeds[id]?.failure?.retryEnabled = enabled
        }
        for id in Array(state.sectionErrors.keys) {
            state.sectionErrors[id]?.retryEnabled = enabled
        }
        rebuild()
        if enabled {
            let pending = pendingSections
            pendingSections = []
            for id in pending {
                loadSection(id)
            }
        }
    }
}
