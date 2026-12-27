import DesignSystem
import SwiftUI
import UIKit

/// 系统输入框负责组合输入、清除和取消。只在手动提交时检查是否还有未上屏候选。
@MainActor
final class SearchComposition {
    weak var field: UITextField?

    /// UIKit 结束系统搜索会话时会自行清空输入框。收起时立即同步一次，并在这一轮转场完成时复核。
    func restore(_ keyword: String, while isCurrent: @escaping @MainActor () -> Bool) {
        guard let field else { return }
        let sync: @MainActor () -> Void = { [weak self, weak field] in
            guard let field, self?.field === field, isCurrent(), !field.isFirstResponder,
                  field.text?.isEmpty == true else { return }
            field.text = keyword
        }
        DispatchQueue.main.async { [weak field] in
            sync()
            var responder: UIResponder? = field
            while let current = responder {
                if let transition = (current as? UIViewController)?.transitionCoordinator {
                    transition.animate(alongsideTransition: nil) { _ in sync() }
                    break
                }
                responder = current.next
            }
        }
    }

    var isComposing: Bool {
        field?.markedTextRange != nil
    }
}

extension SearchView {
    var searchInput: some ViewModifier {
        SearchInputBar(
            page: page,
            presented: $presentingSearch,
            completion: searchCompletion,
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
    let completion: Int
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
                editing = false
            }
            .onChange(of: editing) { active in
                // 提交或选取建议后结束键盘编辑，结果页继续保留已提交的词。
                if !active {
                    composition.field?.resignFirstResponder()
                }
            }
            .onChange(of: presented) { active in
                if !active {
                    restoreKeyword()
                }
            }
    }

    /// 系统退出搜索时会在更新绑定后再清空屏幕上的文字。只同步刚才结束编辑的输入框，不能覆盖下一次编辑。
    private func restoreKeyword() {
        guard onScreen, !page.recognizing else { return }
        editing = false
        let accepted = page.controller.snapshot.keyword
        guard !accepted.isEmpty else { return }
        if page.input != accepted {
            page.input = accepted
        }
        let revision = page.fieldRevision
        composition.restore(accepted) {
            onScreen && !presented && !editing && !page.recognizing &&
                page.fieldRevision == revision && page.input == accepted
        }
    }

    @ViewBuilder private func navigation(_ content: Content) -> some View {
        if unavailable {
            content
        } else if #available(iOS 17.1, *) {
            search(content.background(activity))
                .searchPresentationToolbarBehavior(.avoidHidingContent)
        } else if #available(iOS 17.0, *) {
            search(content.background(activity))
        } else {
            content.background(activity)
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
    private func search(_ content: some View) -> some View {
        content
            .searchable(text: query, isPresented: $presented, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(verbatim: prompt))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
    }

    private var activity: some View {
        SearchActivity(active: $presented, completion: completion)
            .background(SearchFieldPresentation())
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
    @Environment(\.dismissSearch) var dismissSearch
    @Binding var active: Bool
    let completion: Int

    var body: some View {
        Color.clear
            .onChange(of: searching) { active = $0 }
            .onChange(of: completion) { _ in
                if searching {
                    dismissSearch()
                }
            }
    }
}

/// 恢复搜索页或携带关键词打开时尚未开始编辑。只设置这一页导航项上的系统搜索栏，避免误清空已有的搜索结果。
private struct SearchFieldPresentation: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> Observer {
        let observer = Observer()
        observer.view.isUserInteractionEnabled = false
        observer.view.backgroundColor = .clear
        return observer
    }

    func updateUIViewController(_ controller: Observer, context _: Context) {
        controller.updateClearButton()
    }

    final class Observer: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            updateClearButton()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            updateClearButton()
        }

        func updateClearButton() {
            guard viewIfLoaded?.window != nil,
                  let top = navigationController?.topViewController, view.isDescendant(of: top.view),
                  let field = top.navigationItem.searchController?.searchBar.searchTextField,
                  field.clearButtonMode != .whileEditing else { return }
            field.clearButtonMode = .whileEditing
        }
    }
}
