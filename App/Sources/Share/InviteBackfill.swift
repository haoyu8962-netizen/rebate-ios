import Clipboard
import CouliNetwork
import DesignSystem
import Foundation
import Login
import MeCore
import Router
import SwiftUI

enum InviteBinding {
    /// 仅展示服务端明确允许且截止时间仍有效的补填入口。
    static func eligible(_ raw: [String: Any]?, now: Int64) -> Bool {
        guard raw?["inviter_bound"] as? Bool == false, raw?["phone_bound"] as? Bool == true,
              let rule = raw?["invite_backfill"] as? [String: Any], rule["eligible"] as? Bool == true,
              let deadline = rule["deadline_at"] as? String, let end = MeTime.instant(deadline) else { return false }
        return now < end
    }
}

struct InviteBackfillRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var me: AppMe
    @EnvironmentObject private var login: AppLogin
    @State private var owner: MeIdentity?
    @State private var input = ""
    @State private var busy = false
    @State private var message = ""
    @State private var revision = UUID()
    @State private var key = UUID().uuidString.lowercased()
    @State private var blocked = false
    private let texts = AppShareTexts()
    private var code: String? {
        let field = InviteField.decide(input, context: [:])
        return field.valid == true && !field.normalized.isEmpty ? field.normalized : nil
    }

    /// 不凭外部传来的 source 参数读游客邀请码。只有真实的新号步骤可以使用登录来源文案。
    private var registration: RegistrationInvite? {
        guard let step = me.registrationInvite, step.page == destination.id, step.owner == owner,
              me.isCurrent(step.owner) else { return nil }
        return step
    }

    private var eligible: Bool {
        guard let owner, !destination.readonly, owner.member, me.isCurrent(owner), me.sessionScope() == "full",
              me.router.path.last?.id == destination.id else { return false }
        return me.availableRoutes().contains("InviteBackfill")
    }

    var body: some View {
        ScrollView {
            // 稿 invitation：白卡居中，图标 → 标题 → 输入框 → 通栏确认 → 取消。
            VStack(alignment: .center, spacing: CouliSpacing.s4) {
                if eligible {
                    CouliIconView(.gift, size: 28)
                        .foregroundColor(CouliColor.brandEmphasis)
                        .frame(width: CouliSpacing.s12 + CouliSpacing.s2, height: CouliSpacing.s12 + CouliSpacing.s2)
                        .background(CouliColor.brandSubtle,
                                    in: RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous))
                        .accessibilityHidden(true)
                    Text(verbatim: texts.text(registration == nil ? "hub.backfill" : "invite.post_login.title"))
                        .couliFont(.title, weight: .couliBold)
                        .foregroundColor(CouliColor.textPrimary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if let failure = registration?.message {
                        Text(verbatim: failure).couliFont(.body)
                            .foregroundColor(CouliColor.brandEmphasis)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("invite.backfill.failure")
                    }
                    HStack {
                        TextField(texts.text("invite.backfill.placeholder"), text: Binding(get: { input }, set: edit))
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("invite.backfill.input")
                            .disabled(busy)
                        SystemPasteControl(
                            style: .plain,
                            isEnabled: !busy,
                            identifier: "invite.backfill.paste",
                            onBegin: beginPaste
                        )
                        .fixedSize()
                    }
                    .padding(CouliSpacing.s3)
                    .background(CouliColor.backgroundCanvas, in: RoundedRectangle(cornerRadius: CouliRadius.card))
                    if registration != nil {
                        // BR-INV-07 默认 168 小时，实际开放仍由 getMe 的 eligible 与 deadline_at 决定。
                        Text(verbatim: texts.format("invite.post_login.optional_hint", ["backfill_days": "7"]))
                            .couliFont(.footnote)
                            .foregroundColor(CouliColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("invite.backfill.optional")
                    }
                    if !message.isEmpty || (!input.isEmpty && code == nil) {
                        Text(verbatim: message.isEmpty ? texts.text("error.30401") : message).couliFont(.footnote)
                            .foregroundColor(CouliColor.brandEmphasis)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    CouliButton(
                        texts.text("hub.bind"),
                        isLoading: busy,
                        isEnabled: code != nil && !blocked && !busy,
                        fillsWidth: true,
                        action: submit
                    )
                    .accessibilityIdentifier("invite.backfill.submit")
                } else {
                    Text(verbatim: texts.text("hub.ineligible")).couliFont(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if registration != nil {
                    CouliButton(texts.text("invite.post_login.skip"), kind: .text, isEnabled: !busy) {
                        _ = me.close(page: destination.id)
                    }
                    .accessibilityIdentifier("invite.backfill.skip")
                }
            }
            .couliCard(padding: CouliSpacing.s4)
            .frame(maxWidth: 600)
            .padding(CouliSpacing.s4)
            .frame(maxWidth: .infinity)
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
        .navigationTitle(texts.text(registration == nil ? "hub.backfill" : "invite.post_login.title"))
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(me.inviteBindGate.$blocked) { blocked = $0 }
        .onAppear {
            guard owner == nil else { return }
            owner = me.currentIdentity
            guard eligible else { return }
            if let code = me.consumeInvitePrefill(destination.id) {
                edit(code)
            }
        }
    }

    private func edit(_ value: String) {
        guard !busy else { return }
        if InviteField.normalize(input) != InviteField.normalize(value) {
            key = UUID().uuidString.lowercased()
        }
        revision = UUID()
        input = String(value.prefix(InviteField.maxWireLength))
        message = ""
    }

    private func beginPaste() -> PasteDelivery? {
        guard !busy, eligible, me.sceneActive else { return nil }
        revision = UUID()
        let before = revision
        return { text in
            guard !busy, eligible, me.sceneActive, before == revision else { return }
            if let text, let extracted = InviteCodeExtractor.extract(text) {
                edit(extracted)
            } else {
                message = texts.text("invite.paste_not_found")
            }
        }
    }

    private func submit() {
        guard !busy, let owner, let code, me.sceneActive, eligible, !me.inviteBindGate.active else { return }
        revision = UUID()
        busy = true
        message = ""
        Task { @MainActor in
            defer { busy = false }
            guard me.sceneActive, eligible else { return }
            let result = await me.bindInviter(code, key: key, owner: owner)
            guard me.isCurrent(owner), me.router.path.last?.id == destination.id else { return }
            switch result {
            case .bound:
                if me.close(page: destination.id) {
                    login.toast = CouliToastMessage(texts.text("invite.bound_toast"))
                }
            case let .failure(reason): message = reason
            case .discarded: break
            }
        }
    }
}
