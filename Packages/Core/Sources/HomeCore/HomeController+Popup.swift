import Foundation

public extension HomeController {
    internal func preparePopup(_ section: HomeSection) {
        guard section.active(at: deps.clock()), let popup = section.popup else { return }
        candidate = section
        popupPicture = nil
        rebuild()
        guard candidate != nil else { return }
        if !preview, identity.level != .basic, let animation = popup.animation,
           let provider = deps.images as? any HomePopupAnimationPreparing {
            provider.prepareAnimation(animation)
        }
        let render = state.render
        tasks.begin()
        Task { [self] in
            let loaded = await deps.images.loadPopup(popup.image)
            defer { tasks.end() }
            afterIdentity(slot: "popup.\(render.generation)") { [weak self] in
                guard let self, accepts(render), candidate?.id == section.id else { return }
                popupPicture = loaded
                reconsiderPopup()
            }
        }
    }

    /// 候选图可能正在加载、被其他弹层挡住，或界面已展示。到期统一撤掉，迟到的下载回调不能重新打开。
    internal func updatePopupSchedule(now: Int64, transitions: inout [Int64]) {
        guard let section = candidate, let popup = section.popup else { return }
        guard section.active(at: now), preview || popup.inWindow(now) else {
            state.popup = nil
            candidate = nil
            popupPicture = nil
            return
        }
        if !preview {
            let midnight = now - ((now + 28_800_000) % 86_400_000)
            transitions.append(midnight + Int64(popup.endMinute) * 60_000)
        }
    }

    internal func reconsiderPopup() {
        guard lifetime.valid, deps.identityCheck() == .current else { state.popup = nil
            return
        }
        let blocked = !deps.signals.visible || !deps.signals.blockers().isEmpty
        if blocked {
            state.popup = nil
            return
        }
        guard state.popup == nil, !coldStartShown, let popupPicture, identity.level != .basic,
              let section = candidate, section.active(at: deps.clock()), let popup = section.popup else { return }
        guard preview || (popup.inWindow(deps.clock()) && deps.prefs.shownToday(
            sectionId: section.id,
            nowMs: deps.clock()
        ) < popup.dailyMax) else { return }
        state.popup = HomePopupUi(
            ticket: HomePopupTicket(render: state.render, instance: UUID()),
            sectionId: section.id,
            fallback: popupPicture,
            clickable: popup.action != nil,
            adLabel: popup.adLabel, alt: popup.alt, animation: popup.animation
        )
    }

    func popupShown(_ ticket: HomePopupTicket) {
        guard accepts(ticket.render), state.popup?.ticket == ticket, !coldStartShown,
              deps.signals.visible, deps.signals.blockers().isEmpty, let section = candidate else { return }
        guard deps.identityCheck() == .current, section.active(at: deps.clock()),
              preview || section.popup?.inWindow(deps.clock()) == true else { return }
        coldStartShown = true
        popupPicture = nil
        if !preview, identity.level != .basic {
            _ = deps.prefs.recordShown(sectionId: section.id, nowMs: deps.clock(), ticket: prefsTicket)
        }
    }

    func closePopup(_ ticket: HomePopupTicket) {
        guard accepts(ticket.render), state.popup?.ticket == ticket else { return }
        state.popup = nil
        candidate = nil
        popupPicture = nil
    }

    func tapPopup(_ ticket: HomePopupTicket) {
        guard accepts(ticket.render), state.popup?.ticket == ticket, let section = candidate,
              section.active(at: deps.clock()), preview || section.popup?.inWindow(deps.clock()) == true,
              let action = section.popup?.action else { return }
        let tap = tap(action, section: section.id, slot: 1)
        closePopup(ticket)
        open(tap)
    }
}
