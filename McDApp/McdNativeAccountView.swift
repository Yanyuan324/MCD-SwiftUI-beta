import SwiftUI

/// Official account screen: one-time activation for a personal build, direct
/// SMS login for an existing member, session verification, and renewal.
struct McdNativeAccountView: View {
    @ObservedObject var wallet: McdNativeWalletBridge
    @State private var activationCode = ""
    @State private var phone = ""
    @State private var smsCode = ""
    @State private var activationMessage: String?

    private var accountStateText: String {
        if wallet.configured {
            return "已登录，可在付款页直接使用 App 内支付"
        }
        if wallet.loginAvailable {
            return "登录组件已就绪，等待手机号验证"
        }
        if wallet.activationAvailable {
            return "尚未激活本机支付组件"
        }
        return "此安装包未包含官方账号组件"
    }

    var body: some View {
        Form {
            Section("麦当劳官方账号") {
                LabeledContent("状态", value: accountStateText)
                if let cents = wallet.walletBalanceCents {
                    LabeledContent("麦钱包余额", value: String(format: "¥%.2f", Double(cents) / 100.0))
                }
                if wallet.configured {
                    Button {
                        Task { await wallet.refreshWalletBalance() }
                    } label: {
                        HStack {
                            if wallet.isCheckingBalance { ProgressView() }
                            Text(wallet.isCheckingBalance ? "正在验证…" : "验证登录并刷新余额")
                        }
                    }
                    .disabled(wallet.isRefreshing || wallet.isCheckingBalance)
                }
                if let status = wallet.loginStatus {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }

            if wallet.activationAvailable && !wallet.loginAvailable {
                Section {
                    TextField("输入本机激活码", text: $activationCode)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Button {
                        Task {
                            let ok = await wallet.activateBootstrap(passphrase: activationCode)
                            activationMessage = wallet.provisioningMessage
                            if ok { activationCode = "" }
                        }
                    } label: {
                        Label("激活官方登录与支付组件", systemImage: "key.fill")
                    }
                    .disabled(activationCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let activationMessage {
                        Text(activationMessage).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("首次激活")
                } footer: {
                    Text("激活码只在本机用于解密内置的官方客户端参数，不会上传或写入磁盘。")
                }
            }

            if wallet.loginAvailable {
                Section("本人手机号登录") {
                    TextField("中国大陆 11 位手机号", text: $phone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                    Button {
                        Task {
                            if await wallet.requestNativeSMS(phone: phone) {
                                smsCode = ""
                            }
                        }
                    } label: {
                        HStack {
                            if wallet.isRequestingSMS { ProgressView() }
                            Text(wallet.isRequestingSMS ? "正在发送…" : "获取短信验证码")
                        }
                    }
                    .disabled(wallet.isRequestingSMS || wallet.isLoggingIn || phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if wallet.smsRequested {
                        TextField("短信验证码", text: $smsCode)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                        Button {
                            Task {
                                _ = await wallet.submitNativeSMS(phone: phone, code: smsCode)
                            }
                        } label: {
                            HStack {
                                if wallet.isLoggingIn { ProgressView() }
                                Text(wallet.isLoggingIn ? "正在登录…" : "登录官方账号")
                            }
                        }
                        .disabled(wallet.isLoggingIn || smsCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }

            Section("安全说明") {
                Text("登录会话与支付参数只保存在本机 Keychain。短信发送与登录不会自动重试；遇到密码、验证码或风控挑战时请按页面提示到官方 App 完成。支付宝付款结果以官方收银台核对为准。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("官方账号与支付")
        .navigationBarTitleDisplayMode(.inline)
        .task { await wallet.loadConfiguration() }
    }
}
