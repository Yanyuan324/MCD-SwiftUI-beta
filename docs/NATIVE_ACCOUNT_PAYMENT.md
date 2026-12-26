# 官方账号与付款接入状态

更新时间：2026-12-27（Asia/Shanghai）。

## 1.0.5 最终产品决定

用户明确决定：既然真机已验证 App 内支付宝无法独立完成支付，**对外付款恢复原样，只跳转麦当劳官方 App；官方账号原生登录保留**。版本号在 1.1.4 之后特意设为 **1.0.5**，接手者不要误以为版本倒退或旧包。

- `PayWebView.swift` 已恢复为最初上游版本：只有二维码、保存相册、复制链接和「打开麦当劳 App 付款」，没有麦钱包或支付宝按钮。
- `ContentView.swift` 的下单后与订单详情「去支付」恢复原行为：先 `openMcdCashier` 跳官方 App；打不开才落到二维码付款页。
- 登录 UI 的标题/文案已改成「麦当劳官方账号」「官方账号登录」，不再宣传 App 内支付。
- `McdPayKit` 的支付协议、支付桥内部代码和 AlipaySDK 依赖暂时保留为休眠研究实现，当前 UI 不调用支付入口，不作为交付可用功能。后续可审计删除以缩小包体，但删除需重新 CI。

## 目标与范围

为麦当当 iOS App 增加可选的麦当劳官方账号原生登录和 App 内付款能力，同时保留原有 MCP 点餐、二维码和官方 App 跳转。不要破坏原有 MCP Token 登录与下单流程。

## 代码结构

- `LocalPackages/McdPayKit/Sources/McdPayKit/McdSigning.swift`：v4 HMAC 请求签名、钱包消费 SHA-256 签名、支付宝 APP 支付 `orderInfo` 编码。
- `McdLogin.swift`：官方短信验证码请求、AES-128-ECB/PKCS#7 登录字段加密、一次性 OTP 提交、已有会员校验。失败不自动重试；遇到官方风控/密码验证时停止并回官方 App。
- `McdSessionRefresher.swift`：`POST /bff/passport/login/session/refresh`，单次轮换并校验 `sid`、`refreshToken`、会员身份、长度及换行。
- `McdKeychain.swift`：本机 Keychain 存储，优先 `SecItemUpdate`，不存在时才 `SecItemAdd`。
- `McdNativePayClient.swift`：只允许固定官方接口与固定钱包域名。支持余额、从订单详情解析缺失的 `payId`、钱包消费、支付宝/微信预下单、持久化支付日志、只读对账。
- `McDApp/McdNativePayBridge.swift`：`@MainActor` 状态桥。首次激活、Keychain 载入、短信登录、刷新、余额、钱包、支付宝 SDK 回调、超时/未知结果保护。
- `McDApp/McdNativeAccountView.swift`：设置中的「官方账号与支付」页面：激活、手机号、验证码、验证登录、余额。
- `McDApp/McdAlipayBridge.swift`：休眠的官方 AlipaySDK 15.8.42 薄桥接，保留 `targetWindow` 与 `yanyuanmcd` 回跳修复；1.0.5 付款页无入口调用。
- `McDApp/PayWebView.swift`：1.0.5 已恢复上游原版，只提供官方 App 跳转和二维码回退。
- `McDApp/ContentView.swift`：1.0.5 恢复创建订单/去支付优先自动跳官方 App、失败才回退二维码的原逻辑。
- `.github/workflows/build.yml`、`paykit-tests.yml`：macOS 真机 SDK 构建后对主 App 与内嵌 Alipay framework 做 ad-hoc 签名并严格校验；功能分支上传重签用 IPA。

## 凭据与 Keychain

不得把任何真实值写进源码、提交、Issue、Release 或日志。Keychain service 默认 `com.yanyuan.mcd.nativepay`，账号：

- `signing-material` → `McdSigningMaterial`：HMAC key id/secret、钱包 app id/version/sign key。
- `official-session` → `McdOfficialSession`：sid、deviceToken、meddyId、routingId/tid/riskDeviceId、ct/v/language、refreshToken。
- `login-key` → `McdLoginKeyMaterial`：32 位 hex 的 16 字节 AES 登录字段密钥。
- `login-device` → `McdLoginDeviceContext`：本人官方安装的 deviceToken/riskDeviceId 及版本语言。

个人构建可以在 `McDApp/McdBootstrap.json` 放 AES-GCM 密封数据：12 字节 nonce + 密文 + 16 字节 tag 的 Base64；密钥是规范化（大写、只留字母数字）激活码的 SHA-256。明文只包含上述静态登录/支付参数和当前会话，成功解封后写 Keychain，不落盘、不打印。带密文的个人分支不得合并回 main；即使只有密文也不要公开激活码。

## 真机已验证

测试设备：iPhone，iOS 27.3.1；通过 iCTRL 操作及读取界面。测试期间不记录真实令牌、密钥或 OTP。

1. 官方脱壳 IPA 为 `com.mcdonalds.gma.cn` 7.0.480 / build 202612152023，`LC_ENCRYPTION_INFO_64.cryptid=0`。从中解析的参数能逐字节复现 7 条抓到的官方 v4 请求签名（包括登录、短信、下单、收银台、预下单）。
2. 本机只读钱包余额 GET 返回 HTTP 200 / `success=true`，会员一致；余额为 **¥0.00**。
3. 自动生成的 ad-hoc IPA 真机重签安装成功；设置显示「官方账号与支付」。
4. 输入一次性激活码后，页面显示「官方账号已登录并启用付款」、钱包余额 ¥0.00，并出现「本人手机号登录」。
5. 在真机点击获取短信验证码，官方短信真实到达（麦当劳验证码短信）。
6. 输入真实验证码提交一次，页面明确显示 **「登录成功，官方账号会话已保存到本机 Keychain」**。
7. 再点「验证登录并刷新余额」，页面显示 **「官方账号在线，麦钱包余额 ¥0.00」**，证明新登录会话可用。
8. 通过 App 创建了一笔真实 **未支付** 的 ¥11.90 订单；付款页正确显示「麦钱包余额支付（¥0.00）」和「App 内用支付宝付款」。
9. 点击支付宝后，官方预下单成功并获得有效 `orderInfo`，支付宝 App 被调起，但立即显示「交易中断：交易仅支持从外部商户应用发起，请确认来源可靠后，再重试。」没有进入密码/扣款页。App 支付日志保留该单尝试，不会再次自动预下单或扣款。
10. Python 使用旧会话调用 `POST /bff/passport/login/session/refresh` 返回 HTTP 200 / success，字段为 sid/refreshToken；Swift 解析/异常单测已通过。完整 App 内刷新尚待新会话到期或专门测试。

## 未完成 / 已知限制

- **1.0.5 不提供 App 内支付。** 下面有关 App 内支付宝/微信/麦钱包的描述是 1.0.5 之前的真机实验记录，保留供接手者理解为何撤下；不要把休眠代码重新暴露给用户而不重新验收。

- **没有完成任何真实扣款。** 钱包余额为 0，用户没有充值或确认实际支付。
- **App 内支付宝被商户绑定拦截。** 麦当劳的 app_id 只允许官方客户端发起；第三方 Bundle ID、签名、Scheme 不匹配。没有合法/稳定的绕过方法，不要再走伪造官方 Bundle、Hook 支付宝或改造风控的路线。
- **App 内微信同样不可行。** 官方预下单 appid 属于麦当劳，第三方不能注册/复用其微信开放平台身份；当前 App 不提供微信 App 内按钮。
- **原生麦钱包消费仅在真机验证到安全前置与零余额/重复尝试保护。** 正余额真实扣款、支付密码/风控挑战处理、支付宝/微信成功后的异步 webhook 都未端到端验收。
- **会员徽章、官方头像昵称没有接入 UI。** 当前积分来自 MCP `query-my-account`；头像昵称仍是 `@AppStorage("customAvatar")`/`@AppStorage("customNickname")`，只本地生效。官方 binary 中有 `/bff/journey/badge/bag/v2`、`/badge/detail`、`/member/user/portal/v3`、`/portal/info`、`/common/widget/UserWidget` 字符串，也出现 avatarUrl/nickname/badgeList 模型，但尚未抓取成功响应、确认 biz 业务码和字段并展示。
- **旧版本/候选包的差异。** 真机登录测试是在内置激活数据的个人候选构建上完成；后续提交增加了 targetWindow、回跳持久化、SMS 未知结果保留 OTP、刷新代际防覆盖、余额刷新单次保护、先展示 App 内付款页。应以最新 Release / 最新个人 IPA 为准重新做一次安装冒烟。
- **会话生命周期有限。** refreshToken 可能随真实登录轮换；当前设备 Keychain 中是新会话。旧本地验证 Bundle 的会话可能已失效，不要把它当成永久凭据。

## 接手排查建议

1. 先确认 CI：`Build IPA` 对 main 最新提交成功并更新 Release；`PayKit Tests` 对个人分支成功的 artifact 是外层 ZIP，需取出其中 `McDApp-unsigned.ipa` 才是 IPA。
2. Windows 资源管理器不能直接解压 `.ipa` 时，复制为 `.zip` 或使用 Python `zipfile`；`Expand-Archive` 在改后缀后已验证可解出 Payload。
3. 真机工具 iCTRL 可在 `http://192.168.5.4:8200` 提供能力；客户端脚本在工作区 `mcd-payment-re/ictrl/ictrl_rpc.py`，已配对令牌存在用户目录。iCTRL 只有手机 App 前台并打开服务时可用。模拟点击前让用户不要同时操作手机。
4. 检查 App 状态：设置 → 官方账号与支付。正常显示已登录、钱包余额和手机号登录。`iCTRL call page_source` 可直接读 UI；部分 SwiftUI 元素报找不到但坐标点击仍生效，输入 key events 可能报 dropped focus 但文本已完整进入，应先用 page_source 核实值再决定是否提交。
5. 支付测试必须小额且先取得用户明确同意才真正确认扣款。测试单未支付会约 15 分钟过期；App 的支付日志在 Application Support `McdNativePay/attempts.json`，任何已有外部尝试记录的订单都只读对账，不再次预下单。
6. 若继续做徽章/资料：优先只读 GET，使用登录后的 v4 会话，先抓官方 App 进入对应页面的真实请求以确认 HTTP 方法、biz_from/biz_scenario、query/body，再在 McdPayKit 加受限接口并更新 UI。不要将任意 URL 注入客户端。

## 验证命令

```bash
# 本地不能编译 iOS；交给 GitHub macOS runner
# 功能分支（触发 PayKit Tests）
git push origin <feature-branch>

# 包测试项目目录
swift test --package-path LocalPackages/McdPayKit

# App 工程
xcodegen generate
xcodebuild -project McDApp.xcodeproj -scheme McDApp -configuration Debug \
  -sdk iphoneos -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

本任务不使用真实支付密码；不要收集或写入 OTP、支付密码、完整手机号、session、HMAC secret 或激活码。
