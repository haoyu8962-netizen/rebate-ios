import DesignSystem
import MeCore
import SwiftUI
import UIKit

/// 真实昵称与邀请关系同排。没有邀请码时整行隐藏；大字模式让头像单独占一行。
extension MeTabBody {
    func identityCard(_ me: MeProfile, _ view: MeViewModel, _ actions: MeTabActions) -> some View {
        let layout = identityType.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: CouliSpacing.s2))
            : AnyLayout(HStackLayout(spacing: CouliSpacing.s3))
        return layout {
            MeAvatar()
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                    MeText(me.nickname, style: .title, weight: .couliSemibold, probe: "me.nickname")
                        .foregroundColor(CouliColor.textPrimary)
                        .accessibilityIdentifier("me.nickname")
                    if let key = view.inviterTextKey {
                        MeText(texts.text(key), style: .caption, probe: "me.invite.inviter")
                            .foregroundColor(CouliColor.brandEmphasis)
                            .padding(.horizontal, CouliSpacing.s2)
                            .padding(.vertical, CouliSpacing.s1)
                            .background(CouliColor.brandSubtle, in: RoundedRectangle(cornerRadius: CouliSpacing.s2))
                            .accessibilityIdentifier("me.inviter")
                    }
                }
                inviteRow(view, actions)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, CouliSpacing.s1)
        .meProbe("me.identity", role: "card")
        .background(MeSectionTops.reader("me.section.identity"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("me.identity")
    }

    @ViewBuilder
    private func inviteRow(_ view: MeViewModel, _ actions: MeTabActions) -> some View {
        if let code = view.inviteCode {
            let label = texts.text("me.invite_code")
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s1, verticalSpacing: CouliSpacing.s1) {
                // 标签不单读：码一项读「我的邀请码 K7M3QX」
                MeText(label, style: .caption, probe: "me.invite.label")
                    .foregroundColor(CouliColor.textSecondary)
                    .accessibilityRepresentation { EmptyView() }
                HStack(spacing: CouliSpacing.s1) {
                    MeInviteCodeText(code: code)
                        .accessibilityLabel(Text(verbatim: label + " " + code))
                        .accessibilityIdentifier("me.inviteCode")
                    MeIconButton(.copy, base: CouliComponentMetric.iconInline,
                                 label: texts.text("me.copy") + label, margin: 2, probe: "me.invite.copy",
                                 action: actions.copyInvite)
                        .foregroundColor(CouliColor.textLink)
                        .accessibilityIdentifier("me.copyInvite")
                        // 复制按钮的命中框高于文字，仍应在这张身份卡的最后、邀请码之后读。
                        .accessibilitySortPriority(-1)
                }
            }
            .meProbe("me.invite.row", role: "row")
        }
    }
}

/// 邀请码：主文字 600、字距 1、等宽数字；不可断的一段（不省略、不换行）。
struct MeInviteCodeText: View {
    let code: String
    @ScaledMetric(relativeTo: .caption) private var size = CouliTextStyle.caption.baseSize

    var body: some View {
        Text(verbatim: code)
            .font(Font.system(size: size, weight: .couliSemibold).monospacedDigit())
            .tracking(1)
            .lineLimit(1)
            .fixedSize()
            .foregroundColor(CouliColor.textPrimary)
            .couliLineBox(.caption)
            .couliTextProbe("me.invite.code", role: "text", text: code, fontSize: size,
                            baseFontSize: CouliTextStyle.caption.baseSize)
    }
}
