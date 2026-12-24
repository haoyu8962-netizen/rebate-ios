import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
let flag = Bundle.main.object(forInfoDictionaryKey: "UIDesignRequiresCompatibility") // 拦
