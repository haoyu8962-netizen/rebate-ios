import AgentCore
import DesignSystem
import SwiftUI
import UIKit

/// UIKit 生命周期来自时间线自己的窗口。切出标签前仍能测量，切回时等窗口有真实高度再恢复。
struct AgentScrollMarker: UIViewControllerRepresentable {
    let position: AgentTimelinePosition
    let chat: AgentChatController
    let generation: UUID
    let proxy: ScrollViewProxy
    let follow: Binding<Bool>

    func makeUIViewController(context _: Context) -> Marker {
        let result = Marker()
        result.view.backgroundColor = .clear
        result.position = position
        if chat.readingOffset != nil {
            result.initialFollow = follow
        }
        position.attach(result, chat: chat, generation: generation, proxy: proxy)
        return result
    }

    func updateUIViewController(_: Marker, context _: Context) {}

    final class Marker: UIViewController {
        var position: AgentTimelinePosition?
        var initialFollow: Binding<Bool>?
        private(set) var visible = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            visible = true
            position?.schedule()
        }

        override func viewWillDisappear(_ animated: Bool) {
            position?.leave()
            visible = false
            super.viewWillDisappear(animated)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            position?.schedule()
        }
    }
}

struct AgentReadingID: Hashable {
    let message: ChatMessage.ID
}

struct AgentReadingRow: UIViewRepresentable {
    let position: AgentTimelinePosition
    let message: ChatMessage.ID

    func makeUIView(context _: Context) -> Row {
        let view = Row()
        view.isUserInteractionEnabled = false
        view.message = message
        position.rows.add(view)
        return view
    }

    func updateUIView(_ view: Row, context _: Context) {
        view.message = message
    }

    final class Row: UIView {
        var message: ChatMessage.ID?
    }
}

/// 控制器只保存消息 ID、相对屏幕的高度与滚动距离。行视图及会话只由本页弱引用。
@MainActor
final class AgentTimelinePosition {
    fileprivate let rows = NSHashTable<AgentReadingRow.Row>.weakObjects()
    private weak var marker: AgentScrollMarker.Marker?
    private weak var owner: AgentChatController?
    private var token: UUID?
    private var proxy: ScrollViewProxy?
    private var alignment: CADisplayLink?
    private var scheduled = false
    private var mounted = false
    private var returning = false

    private var scroll: UIScrollView? {
        var next = marker?.viewIfLoaded?.superview
        while let parent = next {
            if let scroll = parent as? UIScrollView {
                return scroll
            }
            next = parent.superview
        }
        return nil
    }

    var interacting: Bool {
        guard let scroll else { return false }
        return scroll.isDragging || scroll.isTracking || scroll.isDecelerating
    }

    var entireHistoryVisible: Bool {
        // 加载旧页或等待受理帧时，部分内容会暂时隐藏。已受理的流式回复仍按实际高度判断。
        guard let owner, !owner.busy || owner.canStop else { return false }
        guard mounted, marker?.visible == true, !interacting, let scroll, scroll.window != nil,
              scroll.contentSize.height > 0 else { return false }
        return scroll.contentSize.height <= scroll.bounds.inset(by: scroll.adjustedContentInset).height
    }

    func attach(_ marker: AgentScrollMarker.Marker, chat: AgentChatController, generation: UUID,
                proxy: ScrollViewProxy) {
        self.proxy = chat.readingAnchor == nil ? nil : proxy
        self.marker = marker
        owner = chat
        token = generation
        mounted = chat.messages.isEmpty
    }

    private func cancelAlignment() {
        marker?.initialFollow = nil
        alignment?.invalidate()
        alignment = nil
        proxy = nil
    }

    func save() {
        cancelAlignment()
        guard let chat = owner, let token, token == chat.readingGeneration, let last = chat.messages.last else {
            return
        }
        returning = false
        mounted = true
        guard let scroll else {
            chat.rememberReadingOffset(0, for: last.id, generation: token)
            return
        }
        let offset = max(0, scroll.contentOffset.y + scroll.adjustedContentInset.top)
        let first = rows.allObjects.compactMap { row -> (ChatMessage.ID, CGFloat)? in
            guard let id = row.message, row.isDescendant(of: scroll) else { return nil }
            let rect = row.convert(row.bounds, to: scroll)
            guard rect.intersects(scroll.bounds) else { return nil }
            return (id, rect.minY - scroll.bounds.minY)
        }.min { $0.1 < $1.1 }
        chat.rememberReadingOffset(offset, for: first?.0 ?? last.id, generation: token, relativeTop: first?.1)
    }

    func leave() {
        cancelAlignment()
        guard mounted, !returning, owner?.readingOffset != nil else { return }
        save()
    }

    func returnToEnd() {
        cancelAlignment()
        guard let chat = owner, let token, token == chat.readingGeneration, let message = chat.messages.last else {
            return
        }
        // 先折叠已结束的进度行，再按折叠后的高度定位。只响应本次明确的回底操作。
        chat.rememberReadingOffset(nil, for: message.id, generation: token)
        returning = true
        schedule()
    }

    func schedule() {
        guard !mounted || returning, !scheduled, marker?.visible == true,
              let scroll, scroll.window != nil, scroll.bounds.height > 0, scroll.contentSize.height > 0 else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.restoreInWindow()
        }
    }

    private func restoreInWindow() {
        scheduled = false
        guard !mounted || returning, marker?.visible == true, let chat = owner,
              token == chat.readingGeneration, let scroll, scroll.window != nil else { return }
        mounted = true
        returning = false
        let initialFollow = marker?.initialFollow
        marker?.initialFollow = nil
        guard !interacting else { return }
        // 新窗口首帧已能显示整段对话时，没有后续的高度增长事件来恢复跟随。
        if let initialFollow, chat.readingOffset != nil, entireHistoryVisible {
            proxy = nil
            initialFollow.wrappedValue = true
            return
        }
        let top = -scroll.adjustedContentInset.top
        let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        let preferred = chat.readingOffset.map { top + $0 } ?? (bottom - CouliSpacing.s4)
        guard let anchor = chat.readingAnchor, let proxy else {
            move(scroll, to: preferred)
            return
        }
        self.proxy = nil
        if let row = mountedRow(anchor.message, in: scroll) {
            move(scroll, to: row.convert(row.bounds, to: scroll).minY - anchor.relativeTop)
        } else {
            // 内容重排后旧距离可能指向别的消息。先让惰性列表创建要读的那一行。
            proxy.scrollTo(AgentReadingID(message: anchor.message), anchor: .center)
        }
        let observer = Placement(observer: self)
        let link = CADisplayLink(target: observer, selector: #selector(Placement.tick(_:)))
        alignment = link
        link.add(to: .main, forMode: .common)
    }

    private func mountedRow(_ message: ChatMessage.ID, in scroll: UIScrollView) -> AgentReadingRow.Row? {
        rows.allObjects.first { $0.message == message && $0.bounds.height > 0 && $0.isDescendant(of: scroll) }
    }

    // 惰性列表可能在下一次屏幕刷新时才完成跳转及估高修正。只在本次挂载短暂校准，触碰立即结束。
    private final class Placement {
        weak var observer: AgentTimelinePosition?
        private var remaining = 6

        init(observer: AgentTimelinePosition) {
            self.observer = observer
        }

        @MainActor @objc func tick(_ link: CADisplayLink) {
            remaining -= 1
            guard let observer, observer.alignment === link else {
                link.invalidate()
                return
            }
            if observer.align() || remaining <= 0 {
                observer.cancelAlignment()
            }
        }
    }

    private func align() -> Bool {
        guard marker?.visible == true, let chat = owner, token == chat.readingGeneration,
              let anchor = chat.readingAnchor, let scroll, scroll.window != nil, !interacting else { return true }
        guard let row = mountedRow(anchor.message, in: scroll) else { return false }
        let target = row.convert(row.bounds, to: scroll).minY - anchor.relativeTop
        guard abs(target - scroll.contentOffset.y) > 0.5 else { return true }
        move(scroll, to: target)
        return false
    }

    private func move(_ scroll: UIScrollView, to preferred: CGFloat) {
        let top = -scroll.adjustedContentInset.top
        let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        let target = max(top, min(preferred, bottom))
        if abs(target - scroll.contentOffset.y) > 0.5 {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
        }
    }
}
