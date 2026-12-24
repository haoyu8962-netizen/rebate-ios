import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
let card = Color.clear.onTapGesture { open() } // 拦
let row = Color.clear.onTapGesture(perform: open) // 拦
let gesture = Color.clear.gesture(TapGesture().onEnded { open() }) // 拦
