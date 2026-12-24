import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
struct FadeStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1) // 拦
    }
}

// 下一行拦
let wrapped = CouliColor.textInverse.opacity(
    configuration.isPressed ? 0.5 : 1
)
let helper = Color.clear.opacity(alpha(for: [state(configuration.isPressed)])) // 拦
