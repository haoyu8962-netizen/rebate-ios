# 实现笔记

给后来改代码的人看的坑和排障结论，每条只写现象、原因、做法、没验证的。过程和测试数据在对应 PR，规则在规划仓库，都不在这里重复。条目作废就删掉。

本仓库公开：不写密钥、内部地址、个人路径和还没修的资金缺陷。

## 自写底部半屏

### 滑入时正文先到位、面板后到（2026-12-23，已修，iOS 17 起）

- **现象**：首页「查返利」打开时，正文第一帧就画在最终位置，标题和底板随后才滑上来。
- **原因**：两个条件同时成立才出现——正文放在 `ScrollingBody` 的 `ViewThatFits` 里，半屏又挂在导航栈外（`RootView`）。挂在页面内的半屏正常。这是逐项开关对比出来的；SwiftUI 内部为什么这样，没有官方说明。
- **做法**：`ModalOverlayModifier` 对底部半屏加 `movesAsOnePiece`（`geometryGroup()`）。新写的半屏走 `couliSheet` 就自带，不用另加。
- **守卫**：`AppTests/SheetMotionTests` 逐帧量面板上沿到正文上沿的距离。
- **没验证**：iOS 16 没有这个系统能力，维持原样，也没有环境确认它有没有这个问题。`transformEffect(.identity)` 能不能代替，只在 iOS 27.3 上看过有效，没有采用。

### 关闭时没有退出动画（未修）

- **现象**：`couliSheet`、`couliPanel` 关闭时瞬间消失，遮罩也不淡出；代码里写了 0.2 秒动画，实际没有播放。`couliDialog` 走同一段代码，应当一样，没单独测。
- **原因**：没查。改它会牵动全部弹层。
- **去向**：`DS-02-iOS-3` 把弹层换成系统容器时一并验收。换完后，本节两条都可以删。

## 本机跑测试

遇到下面几条先对照 `main` 再判断，不要为此更新基准或放宽断言。

| 用例 | 情况 |
| --- | --- |
| `HomeVisualAppSnapshotTests` 的 `testMainGuestDarkAndRankArtboards`、`testLargeTextAndBothLargeScreenIdentities` | iPhone 17 / iOS 26.5 上共 5 张首页图与基准不符，`main`（`8c3edaa`、`b120ab2`）上一样。2026-12-25 量了其中 3 张：不同的像素不到十万分之二，每个颜色分量最多差 1（满分 255），比对工具却报约 23% 不符，所以不是界面变了；工具为什么误报没查 |
| `FuIosPayout50301Tests` 的 `testWithdrawSubmit50301ShowsUnifiedErrorWithTrace6` | 全量跑时见过一次取到空值，单独连跑 10 遍没复现。看代码是等待条件有空子：等的是「错误编号变了」，再次提交时旧错误先被清空，也满足 |
| `PlatformIconResourceTests` 的 `testPlatformDirectoryContainsOnlyRegisteredOriginalsAndDocumentation` | 编译产物放在 `/private/tmp` 下会假失败（路径被写成 `/tmp`，截错位置），`main` 上一样；放别处就好 |
