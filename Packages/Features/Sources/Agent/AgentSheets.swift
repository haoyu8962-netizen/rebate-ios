import AgentCore
import DesignSystem
import SwiftUI

struct AgentConsentSheet: View {
    @ObservedObject var chat: AgentChatController
    let actions: AgentActions
    @State private var checked = false
    // 说明、勾选框和两个决定在常规屏尽量同时可见，短屏与放大字号可滚动阅读。
    @State private var detent: PresentationDetent = .large

    var body: some View {
        let copy = actions.consent
        ScrollView {
            VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                if let title = copy["title"], let notice = copy["notice"], let check = copy["check"],
                   let agree = copy["agree"], let decline = copy["decline"] {
                    Text(verbatim: title).couliFont(.title, weight: .couliSemibold).accessibilityAddTraits(.isHeader)
                    Text(verbatim: notice).fixedSize(horizontal: false, vertical: true)
                    CouliCheckbox(check, isOn: $checked).accessibilityIdentifier("agent.consent.checked")
                    CouliButton(agree, isEnabled: checked, fillsWidth: true) {
                        guard checked else { return }
                        Task { await chat.answerConsent(true) }
                    }
                    .accessibilityIdentifier("agent.consent.accept")
                    CouliButton(decline, kind: .secondary, fillsWidth: true) { Task { await chat.answerConsent(false) }
                    }
                } else {
                    // 正式文案未发版时，只允许退出，不能据草稿登记同意。
                    Text(verbatim: actions.text("agent.unavailable_hint"))
                    CouliButton(actions.text("agent.report.close")) { chat.dismissConsent() }
                }
            }
            .padding(CouliSpacing.s5)
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
    }
}

struct AgentReportSheet: View {
    @ObservedObject var chat: AgentChatController
    let actions: AgentActions
    let message: String
    @State private var selected: String?
    @State private var detail = ""
    @State private var working = false
    @Environment(\.dismiss) private var dismiss

    private var text: (String) -> String {
        actions.text
    }

    private var reason: String {
        [selected ?? "", detail.trimmingCharacters(in: .whitespacesAndNewlines)]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                Text(verbatim: text("agent.report.title")).couliFont(.title, weight: .couliSemibold)
                Text(verbatim: text("agent.report.subtitle"))
                ForEach(["misleading", "illegal", "vulgar", "infringe", "other"], id: \.self) { key in
                    let title = text("agent.report.reason." + key)
                    Button { selected = title } label: {
                        HStack(spacing: CouliSpacing.s2) {
                            CouliCheckGlyph(checked: selected == title)
                            Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(minHeight: CouliHitTarget.minimum)
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(selected == title ? .isSelected : [])
                }
                CouliTextField(text("agent.report.supplement"), text: $detail, kind: .note)
                    .accessibilityIdentifier("agent.report.supplement")
                if reason.unicodeScalars.count > 200 {
                    Text(verbatim: text("agent.report.too_long"))
                }
                if let problem = chat.problem {
                    Text(verbatim: text(problem))
                }
                CouliButton(text("agent.report.submit"), isLoading: working,
                            isEnabled: selected != nil && reason.unicodeScalars.count <= 200 && !working,
                            fillsWidth: true) {
                    let submitted = reason
                    working = true
                    Task {
                        await chat.report(message: message, reason: submitted)
                        working = false
                        if chat.reported.contains(message) {
                            dismiss()
                        }
                    }
                }
                CouliButton(text("agent.report.close"), kind: .secondary, fillsWidth: true) { dismiss() }
            }
            .padding(CouliSpacing.s5)
        }
    }
}

/// 标题右上的说明：AI 生成标识、推广说明与备案信息。
struct AgentInfoSheet: View {
    let filing: String
    let texts: (String) -> String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            Text(verbatim: texts("agent.name"))
                .couliFont(.title, weight: .couliSemibold)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                    ForEach(
                        [texts("agent.welcome"), texts("ai_label"), texts("agent.disclaimer.commission"), filing]
                            .filter { !$0.isEmpty },
                        id: \.self
                    ) { line in
                        Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .couliFont(.body)
            }
            CouliButton(texts("agent.report.close"), kind: .secondary, fillsWidth: true) { dismiss() }
        }
        .padding(CouliSpacing.s5)
        .background(CouliColor.backgroundSurface)
        .accessibilityAction(.escape) { dismiss() }
    }
}
