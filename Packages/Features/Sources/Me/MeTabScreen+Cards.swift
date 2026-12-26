import DesignSystem
import MeCore
import SwiftUI

/// 「我的」页的宫格（设计稿 Me、MeEarningsEntry、MeGuest）：每组一张白卡，上 16 / 左右下 8、标题 17/600 左缩进 8、标题到格子 4。
extension MeTabBody {
    func grid(_ view: MeViewModel, _ actions: MeTabActions) -> some View {
        let groups = [MeView.groupOrders, "favorites", MeView.groupPromo, MeView.groupMore]
        return ForEach(groups, id: \.self) { group in
            let cells = MeSections.cells(view, group: group)
            let items = gridItems(cells)
            if group == "favorites", let cell = cells.first, let item = items.first {
                Button { actions.tap(cell) } label: {
                    HStack(spacing: CouliSpacing.s3) {
                        CouliIconView(.heart, size: CouliComponentMetric.iconMedium)
                            .foregroundColor(CouliColor.brandEmphasis)
                            .frame(width: 36, height: 36)
                            .background(CouliColor.brandSubtle, in: Circle())
                        Text(verbatim: item.title).couliFont(.body, weight: .couliSemibold)
                        Spacer(minLength: 0)
                        CouliIconView(.chevron, size: CouliComponentMetric.iconSmall)
                    }
                    .foregroundColor(CouliColor.textPrimary)
                    .couliCard(padding: CouliSpacing.s3)
                }
                .buttonStyle(CouliPlainButtonStyle())
                .accessibilityIdentifier(item.accessibilityIdentifier ?? "me.favorites")
                .id("me.section.favorites")
                .background(MeSectionTops.reader("me.section.favorites"))
            } else if !items.isEmpty {
                let grid = EntryGrid(
                    title: texts.text("me.group.\(group)"), items: items,
                    columns: min(4, items.count), eager: true,
                    contentInsets: EdgeInsets(top: CouliSpacing.s4, leading: CouliSpacing.s2,
                                              bottom: CouliSpacing.s2, trailing: CouliSpacing.s2),
                    titleInset: CouliSpacing.s2, titleSpacing: CouliSpacing.s1,
                    probeID: "me.grid.\(group)", cellProbePrefix: "me.cell"
                ) { item in
                    if let cell = cells.first(where: { $0.item == item.id }) {
                        actions.tap(cell)
                    }
                }
                Group {
                    if group == MeView.groupMore, let moreServices {
                        moreServices(AnyView(grid), moreReload)
                    } else {
                        grid
                    }
                }
                .id("me.section.\(group)")
                .background(MeSectionTops.reader("me.section.\(group)"))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("me.grid.\(group)")
            }
        }
    }

    private func gridItems(_ cells: [GridCell]) -> [EntryGridItem] {
        cells.compactMap { cell -> EntryGridItem? in
            guard let key = MeDraftTexts.gridKey(cell.item) else { return nil }
            return EntryGridItem(id: cell.item, title: texts.text(key), icon: Self.icon(key),
                                 accessibilityIdentifier: MeDraftTexts.gridIdentifier(cell.item))
        }
    }

    static func icon(_ key: String) -> CouliIcon {
        let icons: [String: CouliIcon] = [
            "me.grid.orders": .orders, "me.grid.wallet": .wallet, "me.grid.ledger": .ledger,
            "me.grid.withdraw_records": .wallet, "me.grid.share": .share, "me.grid.auth": .link,
            "me.grid.invite": .gift, "me.grid.backfill": .invite, "me.grid.favorites": .heart,
            "me.grid.earnings": .trend, "me.grid.help": .help, "me.grid.cs": .headset,
        ]
        return icons[key] ?? .settings
    }
}

/// 仅重排已通过权限过滤的条目。没有余额卡时，钱包留在订单组，避免资料错误时丢失可用入口。
enum MeSections {
    static func cells(_ view: MeViewModel, group: String) -> [GridCell] {
        var cells = view.grid.filter { cell in
            if cell.route == "Settings" {
                return false
            }
            if cell.route == MeView.wallet, view.withdrawableFen != nil {
                return false
            }
            if cell.route == "Favorites" {
                return group == "favorites"
            }
            return cell.group == group
        }
        if group == MeView.groupOrders,
           let withdrawal = cells.firstIndex(where: { $0.route == "WithdrawRecords" }),
           let ledger = cells.firstIndex(where: { $0.route == "Ledger" }), withdrawal > ledger {
            cells.swapAt(withdrawal, ledger)
        }
        return cells
    }
}
