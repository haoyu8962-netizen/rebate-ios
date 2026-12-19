#if DEBUG
import DesignSystem
import SwiftUI

/// 仅限组件目录的本机预览，独立于 Router、会话与存储。切换演示账号时丢弃选择及待确认操作。
struct DiscoveryCatalogView: View {
    enum Page: String, CaseIterable {
        case categories = "全部分类"
        case lists = "主题清单"
        case history = "浏览足迹"
        case saved = "我的收藏"
    }

    @State private var page: Page
    @State private var shelf = SampleShelf()
    @State private var department = 0
    @State private var scenario = SampleCatalog.Scenario.regular

    init(index: Int = 0) {
        _page = State(initialValue: Page.allCases.indices.contains(index) ? Page.allCases[index] : .categories)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: CouliSpacing.s2) {
                        ForEach(Page.allCases, id: \.self) { next in
                            CouliButton(next.rawValue, kind: page == next ? .primary : .secondary, size: .compact) {
                                shelf.manage(false)
                                page = next
                            }
                            .accessibilityAddTraits(page == next ? .isSelected : [])
                        }
                    }
                }
                switch page {
                case .categories: CatalogCategories(index: $department)
                case .lists: CatalogThemes(scenario: $scenario)
                case .history, .saved: CatalogShelf(shelf: $shelf, history: page == .history)
                }
            }
            .frame(maxWidth: 600)
            .padding(CouliSpacing.s4)
            .frame(maxWidth: .infinity)
        }
        .background(CouliColor.backgroundCanvas)
        .navigationTitle("发现 · 本机样例")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("catalog.discovery")
    }
}

private struct CatalogCategories: View {
    @Binding var index: Int
    @Environment(\.dynamicTypeSize) private var size
    @State private var query = ""
    private var group: SampleGroup {
        SampleCatalog.departments[index]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            HStack {
                CouliIconView(.search)
                TextField("搜索样例商品", text: $query)
                    .autocorrectionDisabled()
                NavigationLink("搜索") { SampleResults(title: query, items: SampleCatalog.search(query)) }
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(CouliSpacing.s3)
            .background(CouliColor.backgroundSurface, in: Capsule())
            .tint(CouliColor.brandEmphasis)
            let layout = size
                .isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) :
                AnyLayout(HStackLayout(alignment: .top))
            layout {
                CouliFlowLayout(horizontalSpacing: CouliSpacing.s1, verticalSpacing: CouliSpacing.s1) {
                    ForEach(Array(SampleCatalog.departments.enumerated()), id: \.offset) { position, category in
                        CouliButton(category.id, kind: position == index ? .primary : .text, size: .compact) {
                            index = position
                        }
                        .accessibilityAddTraits(position == index ? .isSelected : [])
                    }
                }
                .frame(width: size.isAccessibilitySize ? nil : 106)
                VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                    Text(verbatim: group.id).couliFont(.title, weight: .couliBold).accessibilityAddTraits(.isHeader)
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: size.isAccessibilitySize ? 140 : 80))],
                        spacing: CouliSpacing.s3
                    ) {
                        ForEach(group.rows(SampleCatalog.products)) { item in
                            NavigationLink {
                                SampleResults(title: item.id, items: SampleCatalog.search(item.id))
                            } label: {
                                VStack {
                                    SampleVisual(item: item).frame(height: 70)
                                    Text(verbatim: item.id).couliFont(.footnote)
                                }
                            }
                            .buttonStyle(CouliPlainButtonStyle())
                        }
                    }
                    NavigationLink {
                        SampleResults(title: group.id, items: group.rows(SampleCatalog.products))
                    } label: {
                        HStack { Text(verbatim: "查看全部" + group.id); CouliIconView(.chevron) }
                            .frame(maxWidth: .infinity).couliHitTarget()
                    }
                    .tint(CouliColor.brandEmphasis)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct CatalogThemes: View {
    @Binding var scenario: SampleCatalog.Scenario
    var body: some View {
        SampleScenarioPicker(scenario: $scenario)
        ForEach(SampleCatalog.topics) { topic in
            NavigationLink {
                SampleCollection(topic: topic, scenario: $scenario)
            } label: {
                VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                    HStack {
                        Text(verbatim: topic.id).couliFont(.body, weight: .couliBold)
                        Spacer()
                        Text(verbatim: "\(topic.rows(scenario.catalog).count) 件").couliFont(.footnote)
                        CouliIconView(.chevron)
                    }
                    Text(verbatim: topic.description).couliFont(.footnote).foregroundColor(CouliColor.textSecondary)
                }
                .padding(CouliSpacing.s3)
                .background(topic.ceiling != nil ? CouliColor.brandSubtle : CouliColor.backgroundSurface,
                            in: RoundedRectangle(cornerRadius: CouliRadius.card))
            }
            .buttonStyle(CouliPlainButtonStyle())
        }
    }
}

private struct SampleScenarioPicker: View {
    @Binding var scenario: SampleCatalog.Scenario
    var body: some View {
        Picker("样例报价", selection: $scenario) {
            ForEach(SampleCatalog.Scenario.allCases, id: \.self) { mode in
                Text(verbatim: mode.rawValue).tag(mode)
            }
        }
        .pickerStyle(.menu).tint(CouliColor.brandEmphasis)
    }
}

private struct SampleCollection: View {
    let topic: SampleGroup
    @Binding var scenario: SampleCatalog.Scenario
    @State private var onlyCoupons = false
    @State private var cheap = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let available = topic.rows(scenario.catalog)
        let visible = topic.rows(scenario.catalog, couponOnly: onlyCoupons, ascending: cheap)
        ScrollView {
            VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                SampleScenarioPicker(scenario: $scenario)
                Text(verbatim: topic.description).couliFont(.body)
                Text(verbatim: "\(onlyCoupons ? "有券" : "共") \(visible.count) 件").couliFont(.footnote)
                    .accessibilityIdentifier("catalog.collection.count")
                if available.isEmpty {
                    Text("这份清单暂时没有商品")
                    CouliButton("返回逛其他清单", kind: .secondary) { dismiss() }
                } else {
                    CouliFlowLayout(horizontalSpacing: CouliSpacing.s1, verticalSpacing: CouliSpacing.s2) {
                        CouliButton("清单顺序", kind: cheap ? .secondary : .primary, size: .compact) { cheap = false }
                        CouliButton("价格升序", kind: cheap ? .primary : .secondary, size: .compact) { cheap = true }
                        CouliButton("只看有券", kind: onlyCoupons ? .primary : .secondary, size: .compact) {
                            onlyCoupons.toggle()
                        }
                    }
                    if visible.isEmpty {
                        Text("这份清单暂时没有券")
                        CouliButton("查看全部 \(available.count) 件商品", kind: .secondary) { onlyCoupons = false }
                    } else {
                        SampleRows(items: visible)
                    }
                }
            }
            .padding(CouliSpacing.s4).frame(maxWidth: 600, alignment: .leading)
        }
        .background(CouliColor.backgroundCanvas)
        .navigationTitle(topic.id)
    }
}

private struct SampleResults: View {
    let title: String
    let items: [SampleQuote]
    var body: some View {
        ScrollView {
            if items.isEmpty {
                Text("没有匹配的样例商品").padding(CouliSpacing.s4)
            }
            SampleRows(items: items).padding(CouliSpacing.s4)
        }
        .background(CouliColor.backgroundCanvas)
        .navigationTitle(title)
    }
}

struct SampleVisual: View {
    let item: SampleQuote
    var body: some View {
        Image(systemName: item.symbol)
            .font(.title)
            .foregroundColor(CouliColor.brandEmphasis)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CouliColor.brandSubtle, in: RoundedRectangle(cornerRadius: CouliRadius.card))
            .accessibilityHidden(true)
    }
}

struct SampleRows: View {
    let items: [SampleQuote]
    @State private var detail: SampleQuote?
    private let texts = AppSearchTexts()

    var body: some View {
        LazyVStack(spacing: CouliSpacing.s3) {
            ForEach(items) { item in
                let data = ProductCardMapper.map(item.card, texts: texts.text).data
                let display = SearchCardPresentation(
                    data,
                    item: item.card,
                    grid: false,
                    texts: texts.text,
                    readOnly: true
                )
                ProductCard(data, onBuy: {}, onOpen: { detail = item }, spokenLabel: display.summary, search: display,
                            image: { SampleVisual(item: item) })
                    .contentShape(Rectangle())
                    .onTapGesture { detail = item }
            }
        }
        .sheet(item: $detail) { selection in
            if let product = items.first(where: { $0.id == selection.id && $0.valid }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                        SampleVisual(item: product).frame(height: 145)
                        Text(verbatim: product.title).couliFont(.title, weight: .couliBold)
                        Text(verbatim: (product.coupon > 0 ? "券后 " : "售价 ") + CouliFormat.money(fen: product.price))
                        Text(verbatim: "预估返 " + CouliFormat.money(fen: product.rebate))
                            .foregroundColor(CouliColor.brandEmphasis)
                        CouliButton("返回样例列表", kind: .secondary) { detail = nil }
                    }.padding(CouliSpacing.s4)
                }
                .presentationDetents([.medium, .large])
            }
        }
    }
}
#endif
