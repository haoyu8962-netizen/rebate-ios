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
                    Text(verbatim: texts.text("invite.post_login.title")).couliFont(.title, weight: .couliBold)
                        .foregroundColor(CouliColor.textPrimary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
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
                    Text(verbatim: texts.text("invite.notice_inviter")).couliFont(.footnote)
                        .foregroundColor(CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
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
                CouliButton(texts.text("invite.post_login.skip"), kind: .text, isEnabled: !busy) {
                    _ = me.close(page: destination.id)
                }
            }
            .couliCard(padding: CouliSpacing.s4)
            .frame(maxWidth: 600)
            .padding(CouliSpacing.s4)
            .frame(maxWidth: .infinity)
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
        .navigationTitle(texts.text("hub.backfill"))
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(me.inviteBindGate.$blocked) { blocked = $0 }
        .onAppear {
            guard owner == nil else { return }
            owner = me.currentIdentity
            guard eligible else { return }
            if let code = me.consumeInvitePrefill(destination.id) {
                edit(code)
            } else if destination.params["source"]?.stringValue == "login" {
                edit(login.pendingInvite.peek() ?? "")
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
        guard !busy, let owner, let request = owner.request, let code,
              me.sceneActive, eligible, !me.inviteBindGate.active,
              let data = try? JSONEncoder().encode(["invite_code": code]),
              let body = String(data: data, encoding: .utf8) else { return }
        revision = UUID()
        busy = true
        message = ""
        let call = ApiCall(operationId: "bindInviter", body: body, idempotencyKey: key)
        Task { @MainActor in
            defer { busy = false }
            guard me.sceneActive, eligible else { return }
            let result = await me.client.send(
                call,
                isValid: { true },
                sendAllowed: me.inviteBindGate.sendAllowed,
                expected: request
            )
            guard me.isCurrent(owner) else { return }
            switch result {
            case .success:
                me.ensurePromotionStatus(force: true)
                if login.pendingInvite.peek() == code {
                    login.pendingInvite.remove()
                }
                if me.close(page: destination.id) {
                    login.toast = CouliToastMessage(texts.text("invite.bound_toast"))
                }
            case let .failure(error, _, _, _, effect, _):
                if error == 42901 {
                    me.inviteBindGate.start(effect.disableMillis ?? 5000)
                }
                if [30402, 30404, 30409].contains(error) {
                    me.ensurePromotionStatus(force: true)
                }
                let reason = texts.text("error.\(error)")
                message = reason.isEmpty ? texts.text("login.network_retry") : reason
            default: message = texts.text("login.network_retry")
            }
        }
    }
}
