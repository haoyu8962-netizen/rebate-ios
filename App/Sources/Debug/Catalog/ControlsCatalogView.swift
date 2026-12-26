#if DEBUG
import DesignSystem
import SwiftUI

/// DS-02-iOS-2。目录只用本地状态，离开页面销毁，不连接搜索、授权或设置服务。
struct ControlsCatalogView: View {
    @State private var appearance: Int
    @State private var coupon = false
    @State private var range = true
    @State private var checked = false
    @State private var notices = true
    @State private var query = ""
    @State private var note = ""
    @State private var code = ""
    @FocusState private var editingCode: Bool

    init(section: Int = 0) {
        _appearance = State(initialValue: (0...2).contains(section) ? section : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("外观与字号", selection: $appearance) {
                Text("浅色").tag(0)
                Text("深色").tag(1)
                Text("200%").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(CouliSpacing.s4)
            .accessibilityIdentifier("controls.appearance")
            ScrollView {
                VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                    group("筛选") {
                        CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s2) {
                            FilterChip(title: "只看有券", isOn: $coupon)
                                .accessibilityIdentifier("controls.coupon")
                            FilterChip(title: range ? "10 至 50 元" : "价格区间", selected: range, showsChevron: true) {
                                range.toggle()
                            }
                            .accessibilityIdentifier("controls.range")
                        }
                    }
                    group("勾选与开关") {
                        CouliCheckbox("我已阅读示例说明", isOn: $checked)
                            .accessibilityIdentifier("controls.check")
                        CouliSwitch(isOn: $notices) { Text("接收提醒") }
                            .accessibilityIdentifier("controls.switch")
                        CouliCheckbox("不可更改的示例", isOn: .constant(true))
                            .disabled(true)
                            .accessibilityIdentifier("controls.disabled")
                    }
                    group("文本输入") {
                        CouliTextField("商品关键词", text: $query)
                            .accessibilityIdentifier("controls.query")
                        CouliTextField("补充说明", text: $note, kind: .note)
                            .accessibilityIdentifier("controls.note")
                    }
                    group("验证码示例") {
                        VerificationCodeField("验证码", text: Binding(get: { code }, set: {
                            code = String($0.filter { $0.isASCII && $0.isNumber }.prefix(6))
                        }), focused: $editingCode)
                            .accessibilityIdentifier("controls.code")
                            .couliNumericKeyboardDone("完成", active: editingCode) { editingCode = false }
                    }
                }
                .padding(.horizontal, CouliSpacing.s4)
                .padding(.bottom, CouliSpacing.s5)
            }
            .scrollDismissesKeyboard(.interactively)
            .dynamicTypeSize(appearance == 2 ? .accessibility3 : .large)
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
        .navigationTitle("基础交互")
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(appearance == 1 ? .dark : .light)
        .environment(\.colorScheme, appearance == 1 ? .dark : .light)
    }

    private func group(_ title: String, @ViewBuilder body: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            Text(verbatim: title)
                .couliFont(.title, weight: .couliSemibold)
                .accessibilityAddTraits(.isHeader)
            body()
        }
        .padding(CouliSpacing.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CouliColor.backgroundSurface, in: RoundedRectangle(cornerRadius: CouliRadius.card))
    }
}
#endif
