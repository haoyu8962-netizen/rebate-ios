# APP-15 原生收银台

首版没有登记可售业务。Couli 主程序不依赖收银台，路由表、JSBridge、Agent、钱包均没有收款入口。两套本地 Swift 包由 Couli 测试方案运行，夹具只使用测试订单。当前没有接入真实支付 SDK，也没有发生扣款。

## 组件边界

* CashierCore 通过现有 ApiClient 调用 createPayOrder、payOrderReturned、getPayOrder、cancelPayOrder。业务标题、报价和有效期来自可信的原生业务页。下单体只含 biz_type、biz_ref、pay_channel。价格按整数分核对，报价不一致时返回原业务页重新确认。
* CashierHost 由原生宿主实现。可售端名单、登记业务和渠道开关分别判断。仅完整会话可进入，页面、账号、同意或版本状态改变时更新 owner 并通知控制器。SDK 切出应用时保留这张页面的归属。离开收银台时 close，不代用户关单。
* CashierSDK 由微信 OpenSDK 或支付宝官方 SDK 适配器实现。当前只提供测试替身。按 BR-PAY-09，在商户、真机安装检测、回跳和端上可售范围确认前不开渠道。服务端返回的调起参数只用于本次调用，不打印、不缓存。回调不接收用户身份、金额、订单号或付款成功标记。
* SDK 返回后对当前订单发送一次无请求体的 returned，再读服务端状态。只有本人订单匹配且服务端返回 PAID 才能展示付款成功。关单、换渠道、重试和取消均须显式操作。局部查询失败时可重新查询，结果未明时不能再次调起。
* CashierScreen 通过 CashierCopy 读取字典。测试稿在 CashierTests/CashierDraftCopy.swift。接口仅返回 pay_order_id，页面按“支付单编号”展示。复制动作由宿主走统一剪贴板写入，联系客服复用现有客服入口。

## 验证

先用 XcodeGen 生成工程。选择 iPhone 模拟器并运行 Couli 方案里的 CashierCoreTests 和 CashierTests。核心用例包括跨号回调、超时与重放、关单期间资金到账、拒绝错误业务和金额、SDK 重复返回、切后台及调起参数脱敏。视图用例保留浅色、深色大字和支付结果截图。

真实业务接入需要配套服务端报价、可售业务登记、业务履约、正式文案和官方 SDK，按 AC-S2-82 用非生产商户核对全链路。测试中的一分钱报价仅供验收，不代表上线商品。
