import DesignSystem
import SwiftUI
import UIKit

/// 系统输入框负责组合输入、清除和取消。只在手动提交时检查是否还有未上屏候选。
@MainActor
final class SearchComposition {
    weak var field: UITextField?
    var isComposing: Bool {
        field?.markedTextRange != nil
    }
}

extension SearchView {
    var searchInput: some ViewModifier {
        SearchInputBar(
            page: page,
            presented: $presentingSearch,
            editing: $fieldFocused,
            prompt: currentWords?.defaultWord ?? texts
                .text(page.basicMode ? "basic.search.placeholder" : SearchKeys.placeholder),
            composition: composition,
            unavailable: snapshot.phase == .unavailable,
            submit: submit
        )
    }
}

private struct SearchInputBar: ViewModifier {
    @ObservedObject var page: SearchPageConfig
    @Binding var presented: Bool
    @Binding var editing: Bool
    let prompt: String
    let composition: SearchComposition
    let unavailable: Bool
    let submit: () -> Void
    @State private var onScreen = false

    func body(content: Content) -> some View {
        navigation(content)
            .disabled(page.recognizing)
            .couliInlineTitle(page.texts.text(SearchKeys.submit))
            .onSubmit(of: .search, submit)
            .onAppear { onScreen = true }
            .onDisappear {
                onScreen = false
                composition.field = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                guard onScreen, !unavailable, let field = note.object as? UISearchTextField,
                      field.isFirstResponder else { return }
                // 结果页保留已提交的词，点回输入框再用系统清除键，避免失焦后把结果与空输入并列。
                field.clearButtonMode = .whileEditing
                composition.field = field
                editing = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidEndEditingNotification)) { note in
                guard let field = note.object as? UISearchTextField, composition.field === field else { return }
                composition.field = nil
                editing = false
            }
            .onChange(of: editing) { active in
                // 提交只收起键盘。直接退出系统搜索会把当前词一起清掉。
                if !active {
                    composition.field?.resignFirstResponder()
                }
            }
            .onChange(of: presented) { active in
                guard onScreen, !active, !page.recognizing else { return }
                editing = false
                let accepted = page.controller.snapshot.keyword
                if !accepted.isEmpty, page.input != accepted {
                    page.input = accepted
                }
            }
    }

    @ViewBuilder private func navigation(_ content: Content) -> some View {
        if unavailable {
            content
        } else if #available(iOS 17.1, *) {
            search(content)
                .searchPresentationToolbarBehavior(.avoidHidingContent)
        } else if #available(iOS 17.0, *) {
            search(content)
        } else {
            content.background(SearchActivity(active: $presented))
                .searchable(
                    text: query,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(verbatim: prompt)
                )
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
    }

    @available(iOS 17.0, *)
    private func search(_ content: Content) -> some View {
        content
            .searchable(text: query, isPresented: $presented, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(verbatim: prompt))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
    }

    private var query: Binding<String> {
        Binding(get: { page.input }, set: { value in
            guard !page.recognizing, page.input != value else { return }
            page.input = value
        })
    }
}

private struct SearchActivity: View {
    @Environment(\.isSearching) var searching
    @Binding var active: Bool

    var body: some View {
        Color.clear
            .onChange(of: searching) { active = $0 }
    }
}
