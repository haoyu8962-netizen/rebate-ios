import CouliNetwork
import DesignSystem
import SwiftUI

struct FavoritesBanner: View {
    let count: Int
    let enabled: Bool
    let clear: () -> Void

    var body: some View {
        HStack(spacing: CouliSpacing.s2) {
            Text(verbatim: DiscoveryTexts.text("favorites.unavailable.notice")
                .replacingOccurrences(of: "{count}", with: String(count)))
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("favorites.unavailable")
            Spacer(minLength: 0)
            CouliButton(DiscoveryTexts.text("favorites.no_rebate.clear"), kind: .text, size: .compact,
                        isEnabled: enabled, action: clear)
                .accessibilityIdentifier("favorites.clear")
        }
        .padding(.horizontal, CouliSpacing.s3)
        .background(RoundedRectangle(cornerRadius: CouliRadius.card).fill(CouliColor.backgroundSurface))
    }
}

struct FavoriteManagementBar: View {
    @Binding var selection: FavoriteSelection
    let rows: [DiscoveryFeed.Row]
    let disabled: Bool
    let ask: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: CouliSpacing.s3) {
                selectAll.fixedSize()
                Spacer(minLength: 0)
                delete.fixedSize()
            }
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                selectAll
                delete
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, CouliSpacing.s4)
        .padding(.vertical, CouliSpacing.s2)
        .background(CouliColor.backgroundSurface.ignoresSafeArea(edges: .bottom))
        .accessibilityElement(children: .contain)
    }

    private var selectAll: some View {
        Button {
            selection.toggleAll(rows)
        } label: {
            HStack(spacing: CouliSpacing.s2) {
                FavoriteTick(selected: selection.all(rows))
                Text(verbatim: DiscoveryTexts.text("favorites.select_all"))
                    .couliFont(.body)
                    .foregroundColor(CouliColor.textPrimary)
            }
            .couliHitTarget()
        }
        .accessibilityAddTraits(selection.all(rows) ? .isSelected : [])
        .accessibilityLabel(Text(verbatim: DiscoveryTexts.text("favorites.select_all")))
        .accessibilityIdentifier("favorites.all")
        .disabled(disabled || selection.busy || rows.isEmpty)
    }

    private var delete: some View {
        let title = DiscoveryTexts.text("favorites.delete_n")
            .replacingOccurrences(of: "{n}", with: String(selection.selected.count))
        return Button(role: .destructive, action: ask) {
            HStack(spacing: CouliSpacing.s2) {
                if selection.busy {
                    ProgressView()
                }
                Text(verbatim: title)
                    .couliFont(.body, weight: .couliSemibold)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundColor(selection.selected.isEmpty || disabled ? CouliColor.textSecondary : CouliColor
                .statusErrorText)
            .padding(.horizontal, CouliSpacing.s4)
            .frame(minHeight: CouliHitTarget.minimum)
            .background(Capsule().fill(CouliColor.backgroundMuted))
        }
        .disabled(disabled || selection.selected.isEmpty || selection.busy)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityIdentifier("favorites.delete")
    }
}

struct FavoriteTick: View {
    let selected: Bool

    var body: some View {
        Group {
            if selected {
                CouliIconView(.check, size: CouliSpacing.s6)
                    .foregroundColor(CouliColor.brandEmphasis)
            } else {
                Circle().strokeBorder(CouliColor.borderControl, lineWidth: CouliComponentMetric.controlBorderWidth)
                    .frame(width: CouliSpacing.s5, height: CouliSpacing.s5)
            }
        }
        .frame(width: CouliSpacing.s6)
        .accessibilityHidden(true)
    }
}

struct FavoritesEmpty: View {
    let goHome: () -> Void

    var body: some View {
        VStack(spacing: CouliSpacing.s3) {
            CouliIconView(.heart, size: CouliSpacing.s12)
            Text(verbatim: DiscoveryTexts.text("favorites.empty"))
                .couliFont(.title, weight: .couliSemibold).foregroundColor(CouliColor.textPrimary)
            Text(verbatim: DiscoveryTexts.text("favorites.empty_hint"))
                .couliFont(.footnote)
            CouliButton(DiscoveryTexts.text("favorites.go_home"), action: goHome)
                .accessibilityIdentifier("favorites.home")
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, CouliSpacing.s8)
    }
}
