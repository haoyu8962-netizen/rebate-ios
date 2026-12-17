import AgentCore
import DesignSystem
import Generated
import SwiftUI
import UIKit

public struct AgentActions {
    public var text: (String) -> String
    public var search: (String?) -> Void
    public var quota: (String) -> Void
    public var open: (ChatProduct) -> Void
    public var buy: (ChatProduct) -> Void
    public var prepare: (ChatProduct, ProductCardData) -> ProductCardData
    public var consent: [String: String]
    public var paste: AnyView?
    public var pasteResult: AnyView?

    public init(
        text: @escaping (String) -> String, search: @escaping (String?) -> Void, quota: @escaping (String) -> Void,
        open: @escaping (ChatProduct) -> Void,
        buy: @escaping (ChatProduct) -> Void,
        prepare: @escaping (ChatProduct, ProductCardData) -> ProductCardData,
        consent: [String: String], paste: AnyView? = nil, pasteResult: AnyView? = nil
    ) {
        self.text = text
        self.search = search
        self.quota = quota
        self.open = open
        self.buy = buy
        self.prepare = prepare
        self.consent = consent
        self.paste = paste
        self.pasteResult = pasteResult
    }
}

@MainActor
public struct AgentScreen: View {
    @ObservedObject var chat: AgentChatController
    let actions: AgentActions
    @State private var report: ChatMessage?
    @State private var follow = true
    @State private var lastBeforeSend: String?
    @FocusState private var editing: Bool

    public init(chat: AgentChatController, actions: AgentActions) {
        self.chat = chat
        self.actions = actions
    }

    var text: (String) -> String {
        actions.text
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            if chat.unavailable {
                unavailable
            } else {
                if !chat.availability.filing.isEmpty {
                    footnote(chat.availability.filing)
                        .padding(.horizontal, CouliSpacing.s4)
                        .accessibilityIdentifier("agent.filing")
                }
                timeline
                composer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .sheet(isPresented: Binding(get: { chat.needsConsent }, set: { _ in })) {
            AgentConsentSheet(chat: chat, actions: actions)
                .interactiveDismissDisabled()
                .accessibilityAction(.escape) { Task { await chat.answerConsent(false) } }
        }
        .sheet(item: $report) { message in
            AgentReportSheet(chat: chat, actions: actions, message: message.id)
        }
    }

    private var header: some View {
        HStack {
            Text(verbatim: text("agent.name"))
                .couliFont(.title, weight: .couliSemibold)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if !chat.unavailable {
                Button(text("agent.new_chat")) {
                    chat.newConversation()
                    follow = true
                }
                .disabled(chat.busy || chat.needsConsent)
                .accessibilityIdentifier("agent.new")
            }
        }
        .padding(CouliSpacing.s4)
        .background(CouliColor.backgroundSurface)
    }

    private var unavailable: some View {
        VStack(spacing: CouliSpacing.s4) {
            Text(verbatim: text("agent.unavailable_hint"))
            CouliButton(text("agent.search"), fillsWidth: false) { actions.search(nil) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("agent.unavailable")
    }

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: CouliSpacing.s4) {
                    if chat.earlier != nil {
                        Button(text("agent.history.earlier")) {
                            follow = false
                            Task { await chat.refresh(older: true) }
                        }.disabled(chat.busy)
                    }
                    if chat.messages.isEmpty, !chat.busy {
                        welcome
                    }
                    ForEach(chat.messages) { message in
                        AgentMessageRow(chat: chat, actions: actions, message: message) { report = message }
                    }
                    if chat.busy {
                        HStack {
                            ProgressView()
                            footnote(chat.toolStatus ?? text("agent.streaming_hint"))
                        }
                    }
                    actions.pasteResult
                    if let problem = chat.problem {
                        Text(verbatim: text(problem))
                        if !chat.requireNewConversation, chat.quotaReset == nil {
                            Button(text("agent.refresh")) { Task { await chat.refresh() } }.disabled(chat.busy)
                        }
                    }
                    if chat.offerSearch {
                        if chat.searchTerm != nil {
                            footnote(text("agent.search_hint"))
                        }
                        Button(text("agent.search")) { actions.search(chat.searchTerm) }
                    }
                    if let action = chat.quotaAction {
                        Button(text(action)) { actions.quota(action) }
                    }
                    if !chat.busy, !chat.expired, chat.quotaReset == nil, !chat.waitingForReply {
                        suggestions(chat.suggestions)
                    }
                    Color.clear.frame(height: CouliSpacing.s1).id("end")
                        .onAppear { follow = true }
                }
                .padding(CouliSpacing.s4)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(DragGesture().onChanged { gesture in
                if gesture.translation.height > 0 {
                    follow = false
                }
            })
            .overlay(alignment: .bottomTrailing) {
                if !follow {
                    Button(text("agent.back_to_bottom")) {
                        follow = true
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                    .buttonStyle(.borderedProminent).padding(CouliSpacing.s2)
                }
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

    private func footnote(_ value: String) -> some View {
        Text(verbatim: value)
            .couliFont(.caption)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            Image(systemName: CouliIcon.chat.rawValue)
                .font(.largeTitle).foregroundColor(CouliColor.brandPrimary).accessibilityHidden(true)
            Text(verbatim: text("agent.welcome")).couliFont(.title, weight: .couliSemibold)
            if !chat.availability.examples.isEmpty {
                footnote(text("agent.examples_title"))
                ForEach(Array(chat.availability.examples.enumerated()), id: \.offset) { _, example in
                    Button(example) { chat.draft = example; editing = true }
                        .buttonStyle(.bordered)
                }
            }
        }
        .accessibilityIdentifier("agent.welcome")
    }

    private func suggestions(_ items: [ChatSuggestion]) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, option in
            Button(option.title) { send(option.message) }.buttonStyle(.bordered)
        }
    }

    private func send(_ value: String) {
        editing = false
        follow = true
        Task { await chat.submit(value) }
    }
}

extension AgentScreen {
    // 用户主动粘贴走商品解析，额度用完仍可使用。查订单是一次手动发送，受 AI 配额限制。
    private var shortcuts: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: CouliSpacing.s3) {
                actions.paste
                Button(text("agent.chip.orders")) { send(text("agent.chip.orders")) }
                    .buttonStyle(.bordered)
                    .disabled(chat.quotaReset != nil || chat.waitingForReply)
                    .accessibilityIdentifier("agent.chip.orders")
            }
        }.disabled(chat.busy || chat.needsConsent)
    }

    @ViewBuilder private var composer: some View {
        if chat.quotaReset != nil {
            VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                shortcuts
                footnote(text("agent.quota.input_disabled"))
            }.padding(CouliSpacing.s3)
        } else if chat.expired || chat.requireNewConversation {
            CouliButton(text("agent.new_chat"), action: chat.newConversation).padding(CouliSpacing.s4)
        } else {
            VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                HStack {
                    if let context = chat.context {
                        Button { chat.clearContext() } label: {
                            Label(contextName(context), systemImage: "xmark.circle")
                        }
                        .disabled(chat.busy || chat.needsConsent)
                    } else {
                        shortcuts
                    }
                }
                HStack(alignment: .bottom, spacing: CouliSpacing.s2) {
                    TextField(text("agent.input_placeholder"), text: $chat.draft, axis: .vertical)
                        .lineLimit(1...5).focused($editing)
                        .autocorrectionDisabled().disabled(chat.busy)
                        .padding(CouliSpacing.s3)
                        .background(CouliColor.backgroundMuted, in: RoundedRectangle(cornerRadius: CouliRadius.button))
                        .accessibilityIdentifier("agent.input")
                    if chat.sending {
                        CouliButton(text("agent.stop"), kind: .secondary, isEnabled: chat.canStop, fillsWidth: false) {
                            Task { await chat.stop() }
                        }.accessibilityIdentifier("agent.stop")
                    } else {
                        CouliButton(text("agent.send"), isEnabled: !chat.busy && !chat.waitingForReply &&
                            !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, fillsWidth: false) {
                                send(chat.draft)
                            }.accessibilityIdentifier("agent.send")
                    }
                }
            }
            .frame(maxWidth: 680)
            .padding(CouliSpacing.s3)
            .frame(maxWidth: .infinity)
            .background(CouliColor.backgroundSurface)
        }
    }

    private func contextName(_ context: AgentContext) -> String {
        switch context {
        case .order: text("agent.context.order")
        case .product: text("agent.context.product")
        }
    }
}
