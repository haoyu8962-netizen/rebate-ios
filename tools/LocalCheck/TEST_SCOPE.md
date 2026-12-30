# APP-14 本机样例验收

独立工程的主模块为 LocalCheck。依据规划 05 APP-14、09 §5.2 的 X-01 与 X-02、03 §4.5 和 10 AC-S1-42、87。本轮只在本机检查预设数据的交接、分类、跳转记录与回跳解析。使用原生列表和按钮，不接真实平台、授权、上传或下单。正式客户端不注册本工具的入口。

## 测试接口

- 主线程上的 LabRunner.run(_ page: LabPage) async -> [LabRecord] 返回一整页记录。任务已取消时返回空数组。每条记录有稳定且全局唯一的 id、page、group、passed 和 details，最后一项为 [String: String]。LabRecord 支持 Codable、Equatable 和 Sendable。
- LabRunner.destination(_ url: URL) -> LabPage? 只接受逐字匹配的 couli-local-sample://demo/{share|paste|jump|callback}。仅导航，不执行样例或接管正式回调。
- 主线程上的 LabShare.providers(for id: String) -> [NSItemProvider] 为已知样例生成附件，未知 id 返回空数组。LabShare.receive(_ providers: [NSItemProvider]) async -> LabRecord? 由宿主和 LocalEcho 共用。只收带 com.couli.localchecks.fixture 标记、结构完整且载荷与预设逐一匹配的附件。其他输入返回 nil，不保存或回显。
- 主线程上的 LabStore.init(directory: URL) 从指定沙盒目录恢复 records。replace(_ records: [LabRecord]) throws 只按传入的完整页替换，保留其他页，空批次、残缺页、重复 id 和非样例内容不能破坏上次结果。export() throws -> (json: URL, csv: URL) 仅写本地目录。JSON 为 [LabRecord]，CSV 的五列依次为 id、page、group、passed、details，最后一列是可还原的 JSON 字典。clear() throws 只删除本工具的记录和导出物。
- 首页标识为 home.share、home.paste、home.jump、home.callback、home.run、home.cancel、home.complete、home.summary。单页用 page.run、result.<id> 和 details.<id>。汇总页用 results.export、results.saved、results.clear、cancel.clear、confirm.clear 和 results.empty。UI 验收通过滚动寻找控件，检查实际页面切换、单页与整批运行、导出、重启与清理，不依赖颜色、顺序或中文标题。

## 55 条预期记录

| 页面 | 样例和断言 |
| --- | --- |
| 分享 16 条 | share.<taobao、jd、pdd、douyin>.<text、url、image、mixed>，group 为平台。details 含 kind、uti 和对应的 text、url、width、height。混合载荷依次有 UTF-8 文字、网址、PNG，uti 用逗号分隔。对照各附件的实际字节或图片像素尺寸。 |
| 粘贴 25 条 | paste.<tb_short、tb_token、jd、pdd、invite>.<1 至 5>，group 为组名。前四组为商品，最后一组为邀请。details 保留合成 text、classification 及 probableWebURL、probableWebSearch、links 三项布尔观测。淘宝口令含带链接与不带链接两类，邀请包含落地页与只有关键词的样例。只在唯一命名、用后移除的临时专用板探测。不同系统可有不同命中结果。 |
| 跳转 5 条 | jump.<taobao、jd、pdd、auth、expired>，group 依次为 taobao、jd、pdd、pdd、jd。details 仅有 final 和 events。events 是有序的本地 link_jump 字段 JSON 数组。淘宝 SDK 初始化失败后尝试 scheme 成功，京东 universal_link 失败后 H5 成功，拼多多 scheme 失败。另验授权成功与方案过期均不产生购买事件。 |
| 回跳 9 条 | callback.<tb_valid、tb_error、tb_missing、tb_duplicate、tb_wrong_host、scheme、https、foreign、wechat>。前五条为 taobao，接着三条为 couli，最后一条为 wechat。details 仅保留 result，依次为 accepted、incomplete、rejected、rejected、rejected、accepted、accepted、rejected、simulated。不存授权参数、原文或地址。 |

跳转仅用本机替身执行。按锁定的 specs/events.json 与正式客户端 AppLinkJumpSink 的映射核对结果。启动请求被接受记 requested，失败记 failed 并区分 sdk_init_failed 与 step_failed。一个方案的步骤共用同一组 attempt_id 和 link_id。检查每条事件的字段、顺序、耗时和安装状态，不记录 URL、推广位或身份。最终状态依次为 opened、browser、failed、opened、failed。启动请求被接受不代表成交。

## 验收边界

单测使用测试进程的独立临时目录和合成 NSItemProvider。UI 操作只在专用测试模拟器进行。静态检查通过 python3 tools/LocalCheck/Tests/test_isolation.py 运行，补查工程声明和高风险系统调用。静态扫描无法证明运行时的全部行为。

真实平台分享面板是否列出扩展、手工粘贴与系统许可弹窗、parse_input 服务识别率、正式通用链接与微信身份、百川 SDK 授权、拼多多 SDK 对照、实际拉起和事件送达均需另验。本机记录不能作为这些结果的证据。
