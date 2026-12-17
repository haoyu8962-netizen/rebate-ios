#if DEBUG
import DesignSystem
import SwiftUI

struct CatalogShelf: View {
    @Binding var shelf: SampleShelf
    let history: Bool
    private var items: [SampleQuote] {
        SampleGroup("", history ? shelf.history : shelf.favorites).rows(SampleCatalog.products)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            Picker("切换样例账号", selection: Binding(get: { shelf.account }, set: { shelf.use($0) })) {
                ForEach(SampleShelf.Account.allCases, id: \.self) { value in Text(verbatim: value.rawValue).tag(value) }
            }.pickerStyle(.segmented)
            if history {
                if items.isEmpty {
                    Text("还没有浏览记录").couliFont(.body)
                } else {
                    HStack {
                        Text("本次浏览").couliFont(.body, weight: .couliBold)
                        Spacer()
                        CouliButton("清除", kind: .text, size: .compact) { shelf.ask(.clearHistory) }
                    }
                    SampleRows(items: items)
                }
            } else if items.isEmpty {
                Text("还没有收藏的商品").couliFont(.body)
            } else {
                saved
            }
        }
        .alert(item: Binding(get: { shelf.pending }, set: { _ in })) { pending in
            let clear = pending.change == .clearHistory
            let count: Int = if case let .remove(keys) = pending.change {
                keys.count
            } else {
                0
            }
            return Alert(title: Text(verbatim: clear ? "清除本次浏览记录？" : "确认移除 \(count) 件收藏？"),
                         message: Text(verbatim: clear ? "已收藏的商品仍在收藏夹里。" : "不会清除浏览足迹。"),
                         primaryButton: .destructive(Text(verbatim: clear ? "确认清除" : "确认移除")) { shelf.confirm(pending)
                         },
                         secondaryButton: .cancel(Text("取消")) { shelf.cancel() })
        }
    }

    @ViewBuilder private var saved: some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s1, verticalSpacing: CouliSpacing.s1) {
            Text(verbatim: "已收藏商品 · \(items.count)").couliFont(.body, weight: .couliBold)
            if !shelf.invalid.isEmpty {
                CouliButton("清理失效", kind: .text, size: .compact) { shelf.ask(.remove(shelf.invalid)) }
            }
            CouliButton(shelf.editing ? "完成" : "管理", kind: .text, size: .compact) { shelf.manage(!shelf.editing) }
        }
        if shelf.editing {
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                CouliButton(shelf.selected.count == items.count ? "取消全选" : "全选", kind: .secondary, size: .compact) {
                    shelf.selectAll()
                }
                CouliButton("移除所选（\(shelf.selected.count)）", size: .compact, isEnabled: !shelf.selected.isEmpty) {
                    shelf.ask(.remove(shelf.selected))
                }
            }
        }
        ForEach(items) { product in
            if shelf.editing || shelf.invalid.contains(product.id) {
                editable(product)
            } else {
                SampleRows(items: [product])
            }
        }
    }

    private func editable(_ item: SampleQuote) -> some View {
        let invalid = shelf.invalid.contains(item.id)
        let selected = shelf.selected.contains(item.id)
        return Button {
            if shelf.editing {
                shelf.toggle(item.id)
            } else {
                shelf.ask(.remove([item.id]))
            }
        } label: {
            HStack {
                SampleVisual(item: item).frame(width: 68, height: 68)
                VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                    Text(verbatim: item.title).couliFont(.body)
                    Text(verbatim: invalid ? "商品已失效" : CouliFormat.money(fen: item.price)).couliFont(.footnote)
                }
                Spacer()
                if shelf.editing {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(CouliColor.brandEmphasis)
                } else {
                    Text("移除失效商品").couliFont(.footnote).foregroundColor(CouliColor.brandEmphasis)
                }
            }
            .padding(CouliSpacing.s3)
            .background(CouliColor.backgroundSurface, in: RoundedRectangle(cornerRadius: CouliRadius.card))
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
