import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
let low = Color.clear.shadow(radius: 4) // 拦
let soft = Color.clear.shadow(color: .black, radius: CouliSpacing.s2, x: 0, y: 2) // 拦
let typed = Color.clear.shadow(radius: CGFloat(4)) // 拦
let toggled = Color.clear.shadow(radius: active ? 4 : 6) // 拦
let offset = Color.clear.shadow(radius: .zero, y: enabled ? 0 : 6) // 拦
