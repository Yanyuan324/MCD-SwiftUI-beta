# 麦当当（SwiftUI）

作者：衍远

由于官方app取消了支付的接口，暂时没找到解决方法，所以本app还是需要麦当劳app进行支付。

用麦当劳中国官方 MCP 服务（https://mcp.mcd.cn）点餐的 iOS 客户端，第一版：选门店、看菜单、购物车、算价、下单（支付链接跳 Safari），以及优惠券、积分、历史订单查看。

## 使用
1. 在 Actions 里下载 McDApp-unsigned-ipa，用自己的开发者证书签名安装。
2. 打开 App，在「设置」里粘贴自己的 MCP Token（在 https://open.mcd.cn/mcp 登录激活获取）。Token 只存在手机本地，不要分享给任何人。

## 编译
推到 main 后 GitHub Actions 自动用 XcodeGen + xcodebuild 编译未签名 IPA。

作者：衍远
