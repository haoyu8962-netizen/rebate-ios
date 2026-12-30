import Clipboard
import DesignSystem
import Generated
import SwiftUI
import UIKit

/// 首页原生头部里的剪贴板部分（APP-11v G-V02：并入首页列表头部，与 SDUI 同一条纵向滚动，不再另建滚动容器、不再单独限宽）：
/// 提示条（商品 / 邀请）→ 本页粘贴结果 →调用方插入的平台栏、互动卡与会员入口。只在首页 Tab 根页显示；内容列宽由首页列表给。
struct HomeClipboardArea<Guest: View>: View {
    @ObservedObject var clipboard: AppClipboard
    @ViewBuilder let guest: Guest

    var body: some View {
        VStack(spacing: CouliSpacing.s3) {
            if let prompt = clipboard.prompt {
                ProductPromptBar(clipboard: clipboard, prompt: prompt)
            }
            if let result = clipboard.result, AppClipboard.isHomeOrigin(result.origin) {
                ClipboardResultView(clipboard: clipboard, result: result, style: .home)
            }
            guest
        }
    }
}

extension HomeClipboardArea where Guest == EmptyView {
    init(clipboard: AppClipboard) {
        self.init(clipboard: clipboard) { EmptyView() }
    }
}

/// 商品提示条（HomeClipboard）：「检测到商品链接，查返利？」+ 嵌在条内的系统粘贴控件（UIPasteControl，文字与读屏名由系统给）+ 独立【关闭】。
/// 出现时读屏播报一次。用户点了粘贴控件才拿到文本（brief §3 iOS）。
private struct ProductPromptBar: View {
    @ObservedObject var clipboard: AppClipboard
    let prompt: ClipboardPrompt

    var body: some View {
        PromptBarFrame(
            text: DefaultTexts.text("clipboard.prompt") ?? "",
            closeLabel: ClipboardDraftTexts.text("clipboard.prompt.close"),
            closeId: "clipboard.prompt.close",
            onClose: { clipboard.closePrompt(prompt.id) },
            action: {
                SystemPasteControl(
                    style: .plain,
                    isEnabled: clipboard.promptPasteEnabled,
                    identifier: "clipboard.prompt.paste"
                ) {
                    clipboard.beginPromptPaste(prompt.id)
                }
                .fixedSize()
            }
        )
        .accessibilityIdentifier("clipboard.prompt")
        .onAppear { UIAccessibility.post(
            notification: .announcement,
            argument: DefaultTexts.text("clipboard.prompt")
        ) }
    }
}

/// 平台搜索关闭时，保留一个系统粘贴入口。手动点击后才读取并在「查返利」半屏核对。
struct SearchPasteEntry: View {
    @ObservedObject var clipboard: AppClipboard
    let begin: @MainActor () -> PasteDelivery?

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            Text(verbatim: ClipboardDraftTexts.text("clipboard.paste_entry.hint"))
                .couliFont(.caption)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("clipboard.searchPaste.hint")
            SystemPasteControl(
                style: .tinted, isEnabled: clipboard.pasteEnabled, identifier: "clipboard.searchPaste",
                accessibilityHint: ClipboardDraftTexts.text("clipboard.paste_entry"), onBegin: begin
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(CouliSpacing.s3)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous)
                .fill(CouliColor.backgroundSurface)
        )
        .accessibilityElement(children: .contain)
    }
}

/// 搜索页的粘贴结果（只显示本页发起的）。
struct SearchPasteResult: View {
    @ObservedObject var clipboard: AppClipboard
    let origin: String

    var body: some View {
        if let result = clipboard.result, result.origin == origin {
            ClipboardResultView(clipboard: clipboard, result: result, style: .search)
        }
    }
}

/// 结果的显示：轻提示、30132（ShareHubInvalid 的提示样式 +【用商品名搜索】）、邀请确认（首页按邀请提示条 HomeClipboardInvite 的样式）、
/// 多卡弹层（没有专稿，按搜索卡样式，compare-ios.md 写明）。按钮回调绑定渲染时的结果编号（共性第 18、26 条）。
struct ClipboardResultView: View {
    enum Style {
        case home
        case search
    }

    @ObservedObject var clipboard: AppClipboard
    let result: ClipboardResult
    let style: Style

    var body: some View {
        content
            // 读屏播报绑定结果编号（R3-02，共性第 33 条）：连续两次同类结果（如两次错误条）原先视图身份不变、onAppear 不再执行。
            // 这里视图身份绑定 result.id，每个新结果是新视图、出现时播报一次；普通重绘不触发，视图重新出现时由 announceResult 按编号去重。
            .onAppear {
                if let text = announcement {
                    clipboard.announceResult(result.id, text: text)
                }
            }
            .id(result.id)
    }

    /// 本结果出现时的播报文案；多卡弹层没有（弹层自身的出现由系统读屏处理）。
    private var announcement: String? {
        switch result.kind {
        case let .notice(text), let .unrecognized(text, _), let .networkFailed(text, _): text
        case let .inviteConfirm(code): InvitePromptBar.text(code)
        case .cardList: nil
        }
    }

    @ViewBuilder private var content: some View {
        switch result.kind {
        case let .notice(text):
            if let correction = result.correction {
                InlineResultCard(
                    icon: .info, text: text,
                    action: NoticeAction(title: correction.actionTitle,
                                         identifier: "clipboard.searchByName") {
                        clipboard.searchByName(result.id, prefill: correction.title)
                    },
                    enabled: !clipboard.blocked && !clipboard.busy
                )
                .accessibilityIdentifier("clipboard.notice")
            } else {
                ErrorNoticeRow(
                    text: text,
                    closeId: "clipboard.notice.close",
                    onClose: { clipboard.dismissResult(result.id) }
                )
                .accessibilityIdentifier("clipboard.notice")
            }
        case let .unrecognized(text, prefill):
            // ① 识别不了（HomeClipboardResults-v3）：白卡 + 信息图标 + 文案 + 描边次按钮【用商品名搜索】
            InlineResultCard(
                icon: .info, text: text,
                action: NoticeAction(title: ClipboardDraftTexts.text("clipboard.search_by_name"),
                                     identifier: "clipboard.searchByName") {
                    clipboard.searchByName(result.id, prefill: prefill)
                },
                enabled: !clipboard.blocked
            )
            .accessibilityIdentifier("clipboard.unrecognized")
        case let .networkFailed(text, _):
            // ⑤ 网络失败（HomeClipboardResults-v3）：白卡 + 警示图标 + 文案 + 描边次按钮【重试】
            InlineResultCard(
                icon: .alert, text: text,
                action: NoticeAction(title: ClipboardDraftTexts.text("clipboard.retry"),
                                     identifier: "clipboard.retry") {
                    clipboard.retryParse(result.id)
                },
                enabled: !clipboard.blocked && !clipboard.busy
            )
            .accessibilityIdentifier("clipboard.networkFailed")
        case let .inviteConfirm(code):
            InvitePromptBar(clipboard: clipboard, id: result.id, code: code)
        case .cardList:
            // 弹层盖在整页上（RootView 的 clipboardCardSheet）
            EmptyView()
        }
    }
}

/// 邀请提示条（HomeClipboardInvite-v3）：「检测到好友邀请码 {invite_code}，绑定为邀请人？」（问句不拆行）+【绑定】（读屏名「绑定邀请人」）+【关闭】。
/// 出现时的播报由 ClipboardResultView 按结果编号发出（R3-02）。
/// iOS 在这之前已经由用户点系统粘贴控件读到文本，这里的按钮只确认、不再读剪贴板。
private struct InvitePromptBar: View {
    @ObservedObject var clipboard: AppClipboard
    let id: Int64
    let code: String

    static func text(_ code: String) -> String {
        ClipboardDraftTexts.format("clipboard.invite_prompt", ["invite_code": code])
    }

    var body: some View {
        let text = Self.text(code)
        PromptBarFrame(
            text: text,
            closeLabel: ClipboardDraftTexts.text("clipboard.prompt.close"),
            closeId: "clipboard.invite.close",
            keepLastClause: true,
            onClose: { clipboard.dismissResult(id) },
            action: {
                Button { clipboard.confirmInvite(id) } label: {
                    // HomeClipboardInvite-v3：浅底胶囊【绑定】（brand.subtle 底、brand.emphasis 14/600，左右 16，命中 44）；
                    // 限流置灰时回 background.muted 底 + 次文字色
                    Text(verbatim: ClipboardDraftTexts.text("clipboard.invite_prompt.action"))
                        .couliFont(.footnote, weight: .couliSemibold)
                        .foregroundColor(clipboard.blocked ? CouliColor.textSecondary : CouliColor.brandEmphasis)
                        .padding(.horizontal, CouliSpacing.s4)
                        .frame(minHeight: CouliHitTarget.minimum)
                        .background(Capsule().fill(clipboard.blocked ? CouliColor.backgroundMuted
                                : CouliColor.brandSubtle))
                }
                .buttonStyle(.plain)
                .disabled(clipboard.blocked)
                .accessibilityLabel(Text(verbatim: ClipboardDraftTexts.text("clipboard.invite_prompt.action_label")))
                .accessibilityIdentifier("clipboard.invite.confirm")
            }
        )
        .accessibilityIdentifier("clipboard.invitePrompt")
    }
}

/// ShareHubInvalid 的提示样式：错误底色圆角 12，图标 + 文案 +（可选）动作按钮 + 关闭。
private struct ErrorNoticeRow: View {
    let text: String
    let closeId: String
    var action: NoticeAction?
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: CouliSpacing.s2) {
            CouliIconView(.alert, size: 18, relativeTo: .footnote)
                .foregroundColor(CouliColor.statusErrorText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                Text(verbatim: text)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let action {
                    Button(action: action.perform) {
                        Text(verbatim: action.title)
                            .couliFont(.footnote, weight: .couliSemibold)
                            .foregroundColor(CouliColor.textLink)
                            .frame(minHeight: CouliHitTarget.minimum, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(action.identifier)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onClose) {
                CouliIconView(.close, size: 16)
                    .foregroundColor(CouliColor.textSecondary)
                    .couliHitTarget()
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
            .accessibilityLabel(Text(verbatim: ClipboardDraftTexts.text("clipboard.notice.close")))
            .accessibilityIdentifier(closeId)
        }
        .padding(.leading, CouliSpacing.s3)
        .padding(.vertical, CouliSpacing.s2)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                .fill(CouliColor.token("status.error.background"))
        )
        .accessibilityElement(children: .contain)
    }
}
