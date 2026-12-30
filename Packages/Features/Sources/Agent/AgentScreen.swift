import AgentCore
import DesignSystem
import Generated
import SwiftUI
import UIKit

@MainActor
public struct AgentScreen: View {
    @ObservedObject var chat: AgentChatController
    let actions: AgentActions
    @State private var report: ChatMessage?
    @State private var showInfo = false
    @State var follow: Bool
    @State private var lastBeforeSend: String?
    @FocusState var editing: Bool
    @Environment(\.dynamicTypeSize) var typeSize

    public init(chat: AgentChatController, actions: AgentActions) {
        self.chat = chat
        self.actions = actions
        _follow = State(initialValue: chat.readingOffset == nil)
    }

    var text: (String) -> String {
        actions.text
    }

    public var body: some View {
        GeometryReader { frame in
            // 紧凑屏首次布局就采用较小间距，切回标签时避免整列消息变高。
            let compact = frame.size.width <= 375 && frame.size.height < 700 && !typeSize.isAccessibilitySize
            panel(compactMessages: compact)
        }
        .background(CouliColor.backgroundCanvas)
        .tint(CouliColor.brandPrimary)
        .task { await chat.open() }
        .onChange(of: chat.sending) { active in
            // 不逐个 delta 打断读屏，也不在回看历史时跳转焦点。
            if active {
                lastBeforeSend = chat.messages.last?.id
            } else if follow, UIAccessibility.isVoiceOverRunning, let reply = chat.messages.last,
                      reply.id != lastBeforeSend, !reply.fromUser, !reply.stopped, !reply.text.isEmpty {
                UIAccessibility.post(notification: .announcement, argument: reply.text)
            }
        }
        .task(id: chat.quotaReset) {
            guard let date = chat.quotaReset else { return }
            while date.timeIntervalSinceNow > 0 {
                let seconds = max(0, min(date.timeIntervalSinceNow, 86_400))
                do {
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                } catch { return }
            }
            chat.refreshQuota()
        }
        .sheet(isPresented: Binding(get: { chat.needsConsent }, set: { presented in
            if !presented {
                chat.dismissConsent()
            }
        })) {
            AgentConsentSheet(chat: chat, actions: actions)
                .accessibilityAction(.escape) { chat.dismissConsent() }
        }
        .sheet(item: $report) { message in
            AgentReportSheet(chat: chat, actions: actions, message: message.id)
        }
        .sheet(isPresented: $showInfo) {
            AgentInfoSheet(filing: chat.availability.filing, texts: text)
                .presentationDetents([.medium, .large])
        }
    }

    private func panel(compactMessages: Bool) -> some View {
        VStack(spacing: 0) {
            header(compactMessages: compactMessages)
            if chat.unavailable {
                unavailable
            } else if chat.consentDeclined {
                declined
            } else {
                if !chat.availability.filing.isEmpty {
                    footnote(chat.availability.filing)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, CouliSpacing.s4)
                        .accessibilityIdentifier("agent.filing")
                }
                timeline(compactMessages: compactMessages)
                composer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(compactMessages: Bool) -> some View {
        HStack(spacing: CouliSpacing.s1) {
            Text(verbatim: text("agent.draft.title"))
                .couliFont(.heading, weight: .couliBold)
                .foregroundColor(CouliColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !chat.unavailable, !chat.consentDeclined {
                Button {
                    chat.newConversation()
                    follow = true
                } label: {
                    Image(systemName: "square.and.pencil").couliFont(.title).couliHitTarget()
                }
                .disabled(chat.busy || chat.needsConsent)
                .accessibilityLabel(Text(verbatim: text("agent.new_chat")))
                .accessibilityIdentifier("agent.new")
            }
            Button { showInfo = true } label: {
                CouliIconView(.info, size: CouliComponentMetric.iconMedium).couliHitTarget()
            }
            .accessibilityLabel(Text(verbatim: text("agent.draft.info")))
            .accessibilityIdentifier("agent.info")
        }
        .foregroundColor(CouliColor.textPrimary)
        .padding(.leading, CouliSpacing.s4)
        .padding(.trailing, CouliSpacing.s2)
        .padding(.vertical, compactMessages ? CouliSpacing.s1 : CouliSpacing.s2)
    }

    private var unavailable: some View {
        ScrollView {
            EmptyState(icon: .chat, title: text("agent.unavailable_hint"), actionTitle: text("agent.search"),
                       actionKind: .primary) { actions.search(nil) }
                .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("agent.unavailable")
    }

    private func timeline(compactMessages: Bool) -> some View {
        ScrollViewReader { proxy in
            AgentTimeline(chat: chat, proxy: proxy, label: text("agent.back_to_bottom"), follow: $follow) { position in
                AgentMessageStack(lazyLoading: chat.messages.count > 50, compact: compactMessages) {
                    history(position, compactMessages: compactMessages)
                }
                .padding(.horizontal, CouliSpacing.s4)
                .padding(.top, compactMessages ? CouliSpacing.s2 : CouliSpacing.s4)
                .padding(.bottom, CouliSpacing.s4)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .id(chat.readingGeneration)
            .onChange(of: chat.readingGeneration) { _ in follow = true }
            .onChange(of: chat.messages.last?.purchaseNotices.last?.id) { id in
                guard let notice = chat.messages.last?.purchaseNotices.last, id == notice.id else { return }
                proxy.scrollTo(notice.id, anchor: .bottom)
                CouliStatusAnnouncer.polite(text(notice.messageKey))
            }
            .onChange(of: chat.messages.count) { _ in
                if follow {
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
            .onChange(of: chat.messages.last?.cards.count) { _ in
                if follow {
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
            .onChange(of: chat.messages.last?.text) { _ in
                if follow {
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
            .onChange(of: chat.busy) { _ in
                if follow {
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder private func history(_ position: AgentTimelinePosition, compactMessages: Bool) -> some View {
        if chat.earlier != nil {
            Button(text("agent.history.earlier")) {
                follow = false
                Task { await chat.refresh(older: true) }
            }
            .couliFont(.footnote)
            .frame(maxWidth: .infinity)
            .frame(minHeight: CouliHitTarget.minimum)
            .disabled(chat.busy)
        }
        if chat.messages.isEmpty, !chat.busy {
            welcome
        }
        ForEach(chat.messages) { message in
            AgentMessageRow(chat: chat, actions: actions, message: message, compact: compactMessages) {
                report = message
            }
            .background(AgentReadingRow(position: position, message: message.id))
            .id(AgentReadingID(message: message.id))
            ForEach(message.purchaseNotices) { notice in
                AgentUnavailableProduct(chat: chat, actions: actions, notice: notice)
                    .id(notice.id)
            }
        }
        toolProgress
        actions.pasteResult
        states
        if !chat.busy, !chat.expired, chat.quotaReset == nil, !chat.waitingForReply {
            suggestions(chat.suggestions)
        }
        Color.clear.frame(height: CouliSpacing.s1).id("end")
    }

    @ViewBuilder private var toolProgress: some View {
        ForEach(Array(chat.deferredToolStatuses.enumerated()), id: \.offset) { _, status in
            progress(status, active: false)
        }
        if chat.busy, chat.toolStatus != nil || chat.deferredToolStatus == nil {
            progress(chat.toolStatus ?? text("agent.streaming_hint"), active: true)
        }
    }

    private func progress(_ title: String, active: Bool) -> some View {
        HStack(spacing: CouliSpacing.s2) {
            if active {
                ProgressView()
            }
            footnote(title)
        }
        .padding(CouliSpacing.s3)
        .background(CouliColor.backgroundSurface,
                    in: RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// 出错、改去搜索、次数用完：一张说明卡，按钮跟在说明后面。
}

extension AgentScreen {
    @ViewBuilder private var states: some View {
        let problem = chat.problem
        if problem != nil || chat.offerSearch || chat.quotaAction != nil {
            VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                if let problem {
                    HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s2) {
                        CouliIconView(.alert, size: CouliComponentMetric.iconSmall)
                            .foregroundColor(CouliColor.statusWarningText)
                        Text(verbatim: text(problem)).couliFont(.body).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
                if chat.offerSearch, chat.searchTerm != nil {
                    footnote(text("agent.search_hint"))
                }
                CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s2) {
                    if problem != nil, !chat.requireNewConversation, chat.quotaReset == nil {
                        CouliButton(text("agent.refresh"), kind: .secondary, size: .compact,
                                    isEnabled: !chat.busy) { Task { await chat.refresh() } }
                    }
                    if chat.offerSearch {
                        CouliButton(text("agent.search"), kind: .secondary, size: .compact, leadingIcon: .search) {
                            actions.search(chat.searchTerm)
                        }
                    }
                    if let action = chat.quotaAction {
                        CouliButton(text(action), size: .compact) { actions.quota(action) }
                    }
                }
            }
            .couliCard(padding: CouliSpacing.s3)
        }
    }

    func footnote(_ value: String) -> some View {
        Text(verbatim: value)
            .couliFont(.caption)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func suggestions(_ items: [ChatSuggestion]) -> some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, option in
                Button { send(option.message) } label: {
                    chipLabel(option.title, icon: nil, wraps: true)
                }
                .buttonStyle(AgentChipStyle())
            }
        }
    }

    func send(_ value: String) {
        editing = false
        follow = true
        Task { await chat.submit(value) }
    }
}
