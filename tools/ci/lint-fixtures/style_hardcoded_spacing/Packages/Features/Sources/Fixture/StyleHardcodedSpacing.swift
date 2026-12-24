import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
let row = HStack(spacing: 6) { Color.clear } // 拦
let column = VStack(alignment: .leading, spacing: 10) { Color.clear } // 拦
let grid = Grid(horizontalSpacing: CouliSpacing.s2, verticalSpacing: 10) { Color.clear } // 拦
let nested = HStack(spacing: fits(min(size, 1)) ? CouliSpacing.s2 : 10) { Color.clear } // 拦
let typed = VStack(spacing: CGFloat(10)) { Color.clear } // 拦
// 下一行拦
let compound = HStack(spacing: wide &&
    enabled ? 10 : CouliSpacing.s2) { Color.clear }
// 下一行拦
let leading = VStack(spacing: wide
    && enabled ? 8 : 12) { Color.clear }
