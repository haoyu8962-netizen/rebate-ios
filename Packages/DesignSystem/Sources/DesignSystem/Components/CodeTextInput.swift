import SwiftUI
import UIKit

/// 保留原生替换范围。只看编辑后的字符串无法区分「全选后粘贴七位」与「已有一位再填充完整六位」。
struct CodeTextInput: UIViewRepresentable {
    let code: Binding<String>
    let focused: Binding<Bool>
    let label: String
    let identifier: String
    let doneTitle: String
    let hint: String
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> CodeEditor {
        let input = CodeEditor()
        input.keyboardType = .numberPad
        input.textContentType = .oneTimeCode
        input.textColor = .clear
        input.tintColor = .clear
        input.autocorrectionType = .no
        input.spellCheckingType = .no
        input.delegate = context.coordinator
        input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        input.addTarget(context.coordinator, action: #selector(Coordinator.edited), for: .editingChanged)
        let done = UIBarButtonItem(title: doneTitle, style: .done, target: input,
                                   action: #selector(UIResponder.resignFirstResponder))
        done.accessibilityIdentifier = String(identifier.split(separator: ".").first ?? "") + ".keyboardDone"
        let bar = UIToolbar()
        bar.items = [UIBarButtonItem.flexibleSpace(), done]
        bar.sizeToFit()
        input.inputAccessoryView = bar
        return input
    }

    func updateUIView(_ input: CodeEditor, context: Context) {
        context.coordinator.parent = self
        if input.text != code.wrappedValue {
            input.text = code.wrappedValue
        }
        input.accessibilityIdentifier = identifier
        input.accessibilityLabel = label
        input.accessibilityHint = hint.isEmpty ? nil : hint
        input.updateInteraction(enabled: enabled, focused: focused.wrappedValue)
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: CodeTextInput
        init(_ parent: CodeTextInput) {
            self.parent = parent
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn _: NSRange,
                       replacementString string: String) -> Bool {
            guard parent.enabled else { return false }
            let digits = string.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace && $0 != "-" }
            guard digits.count == 6, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return true }
            // 一整条短信码覆盖已有的部分输入，单独按键、删除以及选区编辑仍由 UIKit 处理。
            textField.text = digits
            edited(textField)
            return false
        }

        @objc func edited(_ input: UITextField) {
            guard parent.enabled else { return }
            parent.code.wrappedValue = input.text ?? ""
            let value = parent.code.wrappedValue
            if input.text != value {
                input.text = value
            }
        }

        func textFieldDidBeginEditing(_: UITextField) {
            if !parent.focused.wrappedValue {
                parent.focused.wrappedValue = true
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            // 校验中禁用输入、退栈拆除原生控件时，UIKit 可能在 updateUIView 内同步结束编辑。
            // 等本轮视图更新完成，只回写当前页面上仍失焦的输入框，避免和错误后的重新聚焦互相覆盖。
            guard parent.enabled else { return }
            DispatchQueue.main.async { [weak self, weak textField] in
                guard let self, let textField, textField.window != nil,
                      !textField.isFirstResponder, parent.enabled, parent.focused.wrappedValue else { return }
                parent.focused.wrappedValue = false
            }
        }
    }
}

/// 压栈时可能先收到焦点请求，稍后才挂到窗口。只在当前页面仍请求输入时打开键盘。
final class CodeEditor: UITextField {
    /// 系统填充可直接经 UIKeyInput 写入，不一定先调用 UITextFieldDelegate。
    override func insertText(_ text: String) {
        let digits = text.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace && $0 != "-" }
        if hasText, digits.count == 6, digits.utf8.allSatisfy({ (48...57).contains($0) }) {
            selectedTextRange = textRange(from: beginningOfDocument, to: endOfDocument)
        }
        super.insertText(text)
    }

    private var wantsKeyboard = false
    private var allowsInput = true

    func updateInteraction(enabled: Bool, focused: Bool) {
        let wantsInput = focused && enabled
        guard allowsInput != enabled || wantsKeyboard != wantsInput else { return }
        allowsInput = enabled
        wantsKeyboard = wantsInput
        syncKeyboard()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncKeyboard()
    }

    private func syncKeyboard() {
        guard window != nil, allowsInput != isEnabled || wantsKeyboard != isFirstResponder else { return }
        // 禁用正在编辑的 UITextField 会同步调用 resignFirstResponder 并查询宿主的焦点树。
        // 两步一起放到下一轮主线程，避开 SwiftUI 的更新事务。期间 delegate 已拒绝编辑。
        DispatchQueue.main.async { [weak self] in
            guard let self, window != nil else { return }
            if allowsInput != isEnabled {
                isEnabled = allowsInput
            }
            guard wantsKeyboard != isFirstResponder else { return }
            if wantsKeyboard, isEnabled {
                becomeFirstResponder()
            } else {
                resignFirstResponder()
            }
        }
    }
}
