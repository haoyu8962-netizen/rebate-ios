# SwiftLint 违反样例

每个子目录名 = 一条自定义规则；目录里的样例**必须**被该规则拦下（`tools/ci/verify.sh` 的
「lint 违反样例」一步逐个检查）。`allowed/` 里的样例必须**不**触发任何自定义规则（证明排除项生效）。
本目录在 `.swiftlint.yml` 与 `.swiftformat` 里被排除，不参与正常 lint。

`style_*` / `native_*`（LINT-STYLE-ios）的样例里，行尾标「拦」的每一行都必须报、其余行不得报，由
`tools/ci/check-swiftlint-baseline.py --self-test` 逐行核对；这两组规则的存量记在 `tools/ci/swiftlint-baseline.json`，只减不增。
