import DesignSystem
import SwiftUI
import UIKit

/// iOS 16 的多行 TextField 不能绑定选区。沿用系统 UITextView 的输入法、撤销、粘贴菜单和辅助功能。
@MainActor
final class LookupEditorFocus: ObservableObject {
    @Published private(set) var request = 0
    // CouliSheet 用 ViewThatFits 测量两份内容，最后更新的可能是离屏测量副本。
    // 仅弱引用，不因测量或切换展示方式而延长输入内容的生命周期。
    private let editors = NSHashTable<UITextView>.weakObjects()

    func register(_ view: UITextView) {
        editors.add(view)
    }

    private var displayedEditor: UITextView? {
        let visible = editors.allObjects.filter { view in
            guard view.window != nil, !view.bounds.isEmpty, view.isEditable else { return false }
            var node: UIView? = view
            while let current = node {
                guard !current.isHidden, current.alpha > 0 else { return false }
                node = current.superview
            }
            return true
        }
        if let active = visible.first(where: \.isFirstResponder) {
            return active
        }
        return visible.first { view in
            guard let window = view.window else { return false }
            let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            let hit = window.hitTest(view.convert(center, to: window), with: nil)
            return hit === view || hit?.isDescendant(of: view) == true
        } ?? visible.first
    }

    func focus(_ source: LookupSource? = nil) {
        guard let view = displayedEditor else { return }
        if !view.isFirstResponder {
            guard view.becomeFirstResponder() else { return }
        }
        // 新一条无可靠命中范围时，不能把上次选中的另一件商品留给下一次输入覆盖。
        if let source, Range(source.range, in: view.text) != nil {
            view.selectedRange = source.range
        } else {
            view.selectedRange = NSRange(location: view.text.utf16.count, length: 0)
        }
        view.scrollRangeToVisible(view.selectedRange)
        request += 1
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .layoutChanged, argument: view)
        }
    }

    func dismiss() {
        for editor in editors.allObjects where editor.isFirstResponder {
            editor.resignFirstResponder()
        }
    }
}

struct LookupTextEditor: UIViewRepresentable {
    @ObservedObject var draft: RebateLookup
    let focus: LookupEditorFocus
    let hint: String
    let isEnabled: Bool
    @ScaledMetric(relativeTo: .body) private var fontSize = CouliTextStyle.body.baseSize

    init(draft: RebateLookup, focus: LookupEditorFocus, hint: String, isEnabled: Bool) {
        self.draft = draft
        self.focus = focus
        self.hint = hint
        self.isEnabled = isEnabled
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        weak var draft: RebateLookup?

        func textViewDidChange(_ textView: UITextView) {
            guard textView.isEditable else { return }
            draft?.edit(textView.text)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.accessibilityIdentifier = "lookup.input"
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.textColor = UIColor(CouliColor.textPrimary)
        view.tintColor = UIColor(CouliColor.textLink)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        focus.register(view)
        context.coordinator.draft = draft
        view.accessibilityLabel = hint
        if view.isEditable != isEnabled {
            view.isEditable = isEnabled
        }
        if view.font?.pointSize != fontSize {
            view.font = .systemFont(ofSize: fontSize)
        }
        // 输入法组合时原生选区由系统持有。普通重绘不重置 text 或光标。
        if view.markedTextRange == nil, !view.text.utf16.elementsEqual(draft.input.utf16) {
            view.text = draft.input
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context _: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let font = uiView.font else { return nil }
        let natural = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let line = ceil(font.lineHeight)
        return CGSize(width: width, height: min(line * 5, max(line * 2, natural.height)))
    }

    static func dismantleUIView(_ uiView: UITextView, coordinator _: Coordinator) {
        uiView.delegate = nil
        uiView.resignFirstResponder()
        uiView.text = nil
        uiView.undoManager?.removeAllActions(withTarget: uiView)
    }
}
