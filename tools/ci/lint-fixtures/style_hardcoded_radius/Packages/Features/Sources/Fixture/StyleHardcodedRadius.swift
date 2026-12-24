import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
let card = RoundedRectangle(cornerRadius: 10) // 拦
let clipped = Color.clear.cornerRadius(10) // 拦
let either = RoundedRectangle(cornerRadius: wide ? CouliRadius.card : 6) // 拦
let nested = RoundedRectangle(cornerRadius: fits(size) ? 6 : CouliRadius.card) // 拦
let typed = RoundedRectangle(cornerRadius: CGFloat(10)) // 拦
let assigned = Metric(cornerRadius: 10) // 拦
// 下一行拦
let continued = RoundedRectangle(cornerRadius: wide
    ? CouliRadius.card
    : 6)
// 下一行拦
let compound = RoundedRectangle(cornerRadius: wide &&
    enabled ? 10 : CouliRadius.card)
// 下一行拦
let leading = RoundedRectangle(cornerRadius: wide
    || enabled ? 8 : 12)
